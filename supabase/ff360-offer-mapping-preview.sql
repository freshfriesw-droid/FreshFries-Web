-- F5: private, non-sale mapping preview in existing menu sync state.
-- No creation or activation of operating offers, grants, customer publication or transaction.
DO $guard$
BEGIN
 IF md5(pg_get_functiondef('ff_private.ff360_menu_accept(jsonb)'::regprocedure))<>'5d52a38435d27aa584957a81f2787663'
 OR to_regprocedure('ff_private.ff360_offer_mapping_preview(jsonb,jsonb,timestamptz)') IS NOT NULL
 THEN RAISE EXCEPTION 'Unexpected offer mapping baseline';END IF;
END $guard$;
CREATE FUNCTION ff_private.ff360_offer_mapping_preview(p_offers jsonb,p_review jsonb,p_at timestamptz)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY INVOKER SET search_path TO ''
AS $preview$
DECLARE r jsonb; o jsonb; i jsonb; components jsonb; candidates jsonb:='[]'::jsonb; reasons text[];
 ids integer; item_id uuid; item_active boolean; meal_only boolean; has_linked boolean; seen text[];
BEGIN
 IF current_user<>'postgres' THEN RAISE EXCEPTION 'administrative mapping preview only' USING ERRCODE='42501';END IF;
 IF jsonb_typeof(p_review) IS DISTINCT FROM 'object' OR p_review->'schema_version' IS DISTINCT FROM '1'::jsonb OR jsonb_typeof(p_review->'rows') IS DISTINCT FROM 'array'
 OR jsonb_typeof(p_offers) IS DISTINCT FROM 'array' OR p_at IS NULL OR NOT isfinite(p_at)
 THEN RAISE EXCEPTION 'invalid mapping preview input' USING ERRCODE='22023';END IF;
 -- Only existing validated source reviews can produce candidate metadata.
 IF p_review->>'status'='review_required' AND jsonb_array_length(p_offers)<=100 THEN
  FOR r IN SELECT value FROM jsonb_array_elements(p_review->'rows') WHERE value->>'status'='requires_mapping' LOOP
   SELECT value INTO o FROM jsonb_array_elements(p_offers) WHERE value->>'id'=r->>'id' AND value->>'sku'=r->>'sku';
   IF NOT FOUND OR (SELECT count(*) FROM jsonb_array_elements(p_offers) WHERE value->>'id'=r->>'id')<>1 THEN RAISE EXCEPTION 'review/source identity mismatch' USING ERRCODE='22023';END IF;
   components:='[]'::jsonb;reasons:=ARRAY['activation_not_authorized']::text[];seen:=ARRAY[]::text[];
   -- Current public contract does not expose approved per-offer add-on rules.
   IF jsonb_typeof(o->'addonRules') IS DISTINCT FROM 'array' THEN reasons:=array_append(reasons,'addon_contract_missing');
   ELSE reasons:=array_append(reasons,'addon_contract_requires_review');END IF;
   FOR i IN SELECT value FROM jsonb_array_elements(o->'items') LOOP
    SELECT count(distinct m.luxe_item_id), (array_agg(DISTINCT m.luxe_item_id))[1],coalesce(bool_and(x.active AND c.active),false),coalesce(bool_and(m.requires_meal),false),coalesce(bool_or(m.requires_meal),false)
    INTO ids,item_id,item_active,meal_only,has_linked
    FROM ff_private.ff360_menu_sync_map m JOIN public.ff_menu_items x ON x.id=m.luxe_item_id JOIN public.ff_menu_categories c ON c.id=x.category_id WHERE m.sku=i->>'sku';
    IF ids<>1 OR item_id IS NULL THEN RAISE EXCEPTION 'reviewed component crosswalk changed' USING ERRCODE='22023';END IF;
    IF NOT item_active AND NOT ('component_unavailable'=ANY(reasons)) THEN reasons:=array_append(reasons,'component_unavailable');END IF;
    IF meal_only AND NOT ('component_requires_meal'=ANY(reasons)) THEN reasons:=array_append(reasons,'component_requires_meal');
    ELSIF has_linked AND NOT ('component_option_requires_review'=ANY(reasons)) THEN reasons:=array_append(reasons,'component_option_requires_review');END IF;
    IF (i->>'sku')=ANY(seen) AND NOT ('duplicate_component_sku'=ANY(reasons)) THEN reasons:=array_append(reasons,'duplicate_component_sku');END IF;
    seen:=array_append(seen,i->>'sku');
    components:=components||jsonb_build_array(jsonb_build_object('sku',i->>'sku','catalog_id',item_id,'qty',i->'qty','available',item_active,'requires_meal',meal_only,'has_linked_option',has_linked));
   END LOOP;
   candidates:=candidates||jsonb_build_array(jsonb_build_object('id',r->>'id','sku',r->>'sku','name',o->>'name','price',o->'price','starts_at',o->>'startsAt','ends_at',o->>'endsAt','image_path',o->>'imagePath','branch_codes',r->'branch_codes','components',components,'reasons',to_jsonb(reasons),'status','requires_review','activation_authorized',false));
  END LOOP;
 END IF;
 RETURN p_review||jsonb_build_object('mapping_preview',jsonb_build_object('schema_version',1,'mode','reference_mapping_only','activation_authorized',false,'source_at',p_at,'total',jsonb_array_length(candidates),'rows',candidates));
END $preview$;
REVOKE ALL ON FUNCTION ff_private.ff360_offer_mapping_preview(jsonb,jsonb,timestamptz) FROM PUBLIC,anon,authenticated,service_role;
CREATE OR REPLACE FUNCTION ff_private.ff360_menu_accept(p jsonb)
 RETURNS integer
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare s jsonb; opt jsonb; a record; stamp timestamptz; changed integer; h text;
begin
 if current_user <> 'postgres' then raise exception 'administrative sync only' using errcode='42501';end if;
 if jsonb_typeof(p) is distinct from 'object' or octet_length(p::text)>200000
 or p->>'version' is distinct from 'V14' or jsonb_typeof(p->'options') is distinct from 'object'
 or jsonb_typeof(p->'rules') is distinct from 'object' or jsonb_typeof(p->'addonSkus') is distinct from 'object'
 or jsonb_typeof(p->'offers') is distinct from 'array'
 or p->>'allergyStatus' is distinct from 'hidden' then raise exception 'catalog schema or privacy mismatch' using errcode='22023';end if;
 stamp:=(p->>'serverNow')::timestamptz;
 if stamp is null or stamp < clock_timestamp()-interval '15 minutes' or stamp>clock_timestamp()+interval '1 minute' then raise exception 'source time invalid' using errcode='22023';end if;
 perform 1 from ff_private.ff360_menu_sync_state where singleton for update;
 if exists(select 1 from ff_private.ff360_menu_sync_state where singleton and source_at>stamp) then raise exception 'stale source' using errcode='22023';end if;
 -- Retain the approved minimum baseline; permit reviewed expansions only when the source
 -- and operational crosswalk have exactly the same option set.
 if (select count(*) from ff_private.ff360_menu_sync_map) not between 30 and 500
 or (select count(distinct sku) from ff_private.ff360_menu_sync_map)<26
 or (select count(*) from jsonb_object_keys(p->'options'))<>(select count(*) from ff_private.ff360_menu_sync_map)
 or exists(select 1 from ff_private.ff360_menu_sync_map m where not (p->'options' ? m.option_id))
 or exists(select 1 from ff_private.ff360_menu_sync_map m group by m.sku having count(distinct m.luxe_item_id)<>1)
 then raise exception 'mapping coverage mismatch' using errcode='22023';end if;
 for a in select * from ff_private.ff360_menu_sync_map loop
  opt:=p->'options'->a.option_id;
  if jsonb_typeof(opt) is distinct from 'object' or opt->>'sku' is distinct from a.sku
  or jsonb_typeof(opt->'price') is distinct from 'number' or (opt->>'price')::numeric not between 0 and 100000000
  or (opt->>'price')::numeric<>round((opt->>'price')::numeric,2)
  or jsonb_typeof(opt->'available') is distinct from 'boolean'
  or jsonb_typeof(opt->'requiresMeal') is distinct from 'boolean' or (opt->>'requiresMeal')::boolean is distinct from a.requires_meal
  or opt->'linkAddonIds' is distinct from a.linked_addons
  or jsonb_typeof(opt->'name') is distinct from 'string' or length(opt->>'name') not between 1 and 200
  or coalesce(opt->>'allergy','')<>'' or coalesce(opt->>'components','')<>'' then
   raise exception 'unmapped or invalid option' using errcode='22023';
  end if;
 end loop;
 if exists(select 1 from ff_private.ff360_menu_sync_map m group by m.luxe_item_id having count(distinct m.sku)<>1 or count(distinct p->'options'->m.option_id->'price')<>1)
 or exists(select 1 from ff_private.ff360_menu_sync_map m left join public.ff_menu_items i on i.id=m.luxe_item_id left join public.ff_menu_categories c on c.id=i.category_id where c.active is distinct from true or split_part(m.sku,'-',2) not in ('MN','BG','SM','DR','ADD') or c.name is distinct from (CASE split_part(m.sku,'-',2) WHEN 'MN' THEN 'الوجبات الرئيسية' WHEN 'BG' THEN 'البرجر' WHEN 'SM' THEN 'السمبوسة' WHEN 'DR' THEN 'المشروبات' WHEN 'ADD' THEN 'الإضافات' END))
 or exists(select 1 from jsonb_each_text(p->'addonSkus') ax where not exists(select 1 from ff_private.ff360_menu_sync_map m where m.sku=ax.value))
 or exists(select 1 from jsonb_each(p->'rules') r where not exists(select 1 from ff_private.ff360_menu_sync_map m where m.option_id=r.key and not m.requires_meal) or jsonb_typeof(r.value)<>'array')
 then raise exception 'mapping, category or rule mismatch' using errcode='22023';end if;
 if exists(select 1 from jsonb_each(p->'rules') r cross join lateral jsonb_array_elements(r.value) v where jsonb_typeof(v) is distinct from 'object' or not (p->'addonSkus' ? coalesce(v->>'addonId','')) or jsonb_typeof(v->'maxPerUnit') is distinct from 'number' or (v->>'maxPerUnit')::numeric not between 0 and 99 or (v->>'maxPerUnit')::numeric<>trunc((v->>'maxPerUnit')::numeric))
 then raise exception 'invalid rule' using errcode='22023';end if;
 -- Every add-on identity must resolve to exactly one reviewed linked option and its SKU.
 if exists(
  select 1 from ff_private.ff360_menu_sync_map m cross join lateral jsonb_array_elements_text(m.linked_addons) la(id)
  where not m.requires_meal or p->'addonSkus'->>la.id is distinct from m.sku
 ) or exists(
  select 1 from jsonb_each_text(p->'addonSkus') AS ak
  where (select count(*) from ff_private.ff360_menu_sync_map m where m.sku=ak.value and
   ((m.requires_meal and m.linked_addons ? ak.key)
    or (not m.requires_meal and (ak.key,ak.value,m.option_id) in
       (('white_bread','FF-ADD-008','a13'),('brown_bread','FF-ADD-009','a14')))))<>1
 ) or exists(
  select 1 from ff_private.ff360_menu_sync_map m
  where m.requires_meal and jsonb_array_length(m.linked_addons)=0
 ) or exists(
  select 1 from jsonb_each(p->'rules') r cross join lateral jsonb_array_elements(r.value) AS ra
  group by r.key,ra->>'addonId' having count(*)>1
 ) then raise exception 'addon identity or duplicate rule mismatch' using errcode='22023';end if;
 if p->'onionOptions' is distinct from '["بصل عادي","بصل مكرمل"]'::jsonb then raise exception 'onion rules require review' using errcode='22023';end if;
 select jsonb_build_object('version','V14','options',jsonb_object_agg(m.option_id,jsonb_build_object('sku',m.sku,'price',p->'options'->m.option_id->'price','available',p->'options'->m.option_id->'available','name',p->'options'->m.option_id->'name','desc',p->'options'->m.option_id->'desc','badge',p->'options'->m.option_id->'badge','requiresMeal',m.requires_meal,'linkAddonIds',m.linked_addons)),'rules',p->'rules','addonSkus',p->'addonSkus','onionOptions',p->'onionOptions','unmapped_offer_count',jsonb_array_length(p->'offers')) into s from ff_private.ff360_menu_sync_map m;
 h:=encode(extensions.digest(s::text,'sha256'),'hex');
 with desired as (select m.luxe_item_id,min((p->'options'->m.option_id->>'price')::numeric) price,bool_or((p->'options'->m.option_id->>'available')::boolean) active from ff_private.ff360_menu_sync_map m group by m.luxe_item_id)
 update public.ff_menu_items i set price=d.price,active=d.active,updated_at=clock_timestamp() from desired d where i.id=d.luxe_item_id and (i.price is distinct from d.price or i.active is distinct from d.active);
 get diagnostics changed=row_count;
 update ff_private.ff360_menu_sync_state set snapshot=s,snapshot_hash=h,source_at=stamp,checked_at=clock_timestamp(),last_status=case when jsonb_array_length(p->'offers')>0 then 'known_products_synced_offers_need_mapping' else 'known_products_synced' end,updated_items=changed,unmapped_offers=jsonb_array_length(p->'offers'),offer_review=ff_private.ff360_offer_mapping_preview(p->'offers',ff_private.ff360_offer_review(p->'offers',stamp),stamp) where singleton;
 return changed;
end $function$;
-- Backfill only a known empty set; nonempty input requires fresh source synchronization.
UPDATE ff_private.ff360_menu_sync_state SET offer_review=ff_private.ff360_offer_mapping_preview('[]'::jsonb,offer_review,source_at)
WHERE singleton AND unmapped_offers=0 AND offer_review->>'status'='empty' AND source_at IS NOT NULL;
DO $verify$
BEGIN
 IF (SELECT proacl::text FROM pg_proc WHERE oid='ff_private.ff360_menu_accept(jsonb)'::regprocedure)<>'{postgres=X/postgres}'
 OR (SELECT proacl::text FROM pg_proc WHERE oid='ff_private.ff360_offer_mapping_preview(jsonb,jsonb,timestamptz)'::regprocedure)<>'{postgres=X/postgres}'
 THEN RAISE EXCEPTION 'ACL changed';END IF;
END $verify$;
