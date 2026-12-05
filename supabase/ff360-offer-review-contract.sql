-- F5 private offer readiness diagnostics, integrated into existing synchronization.
-- No activation or pricing, transaction, external publication or access change.
DO $guard$
BEGIN
 IF md5(pg_get_functiondef('ff_private.ff360_menu_accept(jsonb)'::regprocedure))<>'f635ef4abd1f1efbc90fb4d5a8997b68'
 OR to_regprocedure('ff_private.ff360_offer_review(jsonb,timestamp with time zone)') IS NOT NULL
 OR EXISTS(SELECT 1 FROM information_schema.columns WHERE table_schema='ff_private' AND table_name='ff360_menu_sync_state' AND column_name='offer_review')
 THEN RAISE EXCEPTION 'Unexpected offer review migration baseline; reconcile before applying';END IF;
 IF (SELECT relrowsecurity AND relacl::text='{postgres=arwdDxtm/postgres}' FROM pg_class WHERE oid='ff_private.ff360_menu_sync_state'::regclass) IS DISTINCT FROM true THEN RAISE EXCEPTION 'Unexpected private sync state ACL';END IF;
END $guard$;
ALTER TABLE ff_private.ff360_menu_sync_state ADD COLUMN offer_review jsonb;
CREATE FUNCTION ff_private.ff360_offer_review(p_offers jsonb,p_at timestamptz)
RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY INVOKER SET search_path TO ''
AS $review$
DECLARE o jsonb; b jsonb; i jsonb; reasons text[]; codes text[]; rows jsonb:='[]'::jsonb;
 safe_id text; safe_sku text; v_code text; s timestamptz; e timestamptz; total integer;
 mapped integer; unmapped integer; partner integer; ready integer:=0; blocked integer:=0;
BEGIN
 IF current_user<>'postgres' THEN RAISE EXCEPTION 'administrative offer review only' USING ERRCODE='42501';END IF;
 IF jsonb_typeof(p_offers) IS DISTINCT FROM 'array' OR p_at IS NULL OR NOT isfinite(p_at) THEN
  RETURN jsonb_build_object('schema_version',1,'status','invalid_source','total',0,'ready_for_mapping',0,'blocked',0,'rows','[]'::jsonb);
 END IF;
 total:=jsonb_array_length(p_offers);
 IF total>100 THEN RETURN jsonb_build_object('schema_version',1,'status','invalid_count','total',total,'ready_for_mapping',0,'blocked',total,'rows','[]'::jsonb);END IF;
 FOR o IN SELECT value FROM jsonb_array_elements(p_offers) LOOP
  reasons:=ARRAY[]::text[];codes:=ARRAY[]::text[];safe_id:=NULL;safe_sku:=NULL;
  s:=NULL;e:=NULL;mapped:=0;unmapped:=0;partner:=0;
  IF jsonb_typeof(o) IS DISTINCT FROM 'object' THEN
   reasons:=array_append(reasons,'invalid_shape');
  ELSE
   IF jsonb_typeof(o->'sku')='string' AND length(o->>'sku')<=40 AND o->>'sku' ~ '^FF-OFR-[0-9]{3,}$'
    AND jsonb_typeof(o->'id')='string' AND o->>'id'='ofr_'||(o->>'sku') THEN
    safe_sku:=o->>'sku';safe_id:=o->>'id';
    IF (SELECT count(*) FROM jsonb_array_elements(p_offers) x WHERE x->>'id'=safe_id)>1 THEN reasons:=array_append(reasons,'duplicate_identity');END IF;
   ELSE reasons:=array_append(reasons,'invalid_identity');END IF;
   IF jsonb_typeof(o->'name') IS DISTINCT FROM 'string' OR length(btrim(o->>'name')) NOT BETWEEN 1 AND 2000 THEN reasons:=array_append(reasons,'invalid_name');END IF;
   IF jsonb_typeof(o->'price') IS DISTINCT FROM 'number' THEN reasons:=array_append(reasons,'invalid_price');
   ELSIF (o->>'price')::numeric NOT BETWEEN 1 AND 9007199254740991 OR (o->>'price')::numeric<>trunc((o->>'price')::numeric) THEN reasons:=array_append(reasons,'invalid_price');END IF;
   IF jsonb_typeof(o->'startsAt')='string' AND jsonb_typeof(o->'endsAt')='string'
    AND o->>'startsAt' ~ '^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d+)?(Z|[+-]\d{2}:\d{2})$'
    AND o->>'endsAt' ~ '^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d+)?(Z|[+-]\d{2}:\d{2})$' THEN
    BEGIN s:=(o->>'startsAt')::timestamptz;e:=(o->>'endsAt')::timestamptz;
    EXCEPTION WHEN invalid_datetime_format OR datetime_field_overflow OR invalid_parameter_value THEN s:=NULL;e:=NULL;END;
   END IF;
   IF s IS NULL OR e IS NULL OR NOT isfinite(s) OR NOT isfinite(e) OR s>=e THEN reasons:=array_append(reasons,'invalid_window');
   ELSIF NOT (s<=p_at AND p_at<e) THEN reasons:=array_append(reasons,'outside_window');END IF;
   IF jsonb_typeof(o->'imagePath') IS DISTINCT FROM 'string' OR length(o->>'imagePath')>200 OR o->>'imagePath' !~* '^offers/[a-z0-9_-]+\.(jpg|jpeg|png|webp)$' THEN reasons:=array_append(reasons,'invalid_image');END IF;
   IF jsonb_typeof(o->'branches') IS DISTINCT FROM 'array' THEN reasons:=array_append(reasons,'invalid_branches');
   ELSIF jsonb_array_length(o->'branches') NOT BETWEEN 1 AND 3 THEN reasons:=array_append(reasons,'invalid_branches');
   ELSE
    FOR b IN SELECT value FROM jsonb_array_elements(o->'branches') LOOP
     v_code:=CASE b#>>'{}' WHEN 'شارع القاهرة' THEN 'cairo' WHEN 'سام مول' THEN 'sam_mall' WHEN 'شارع الخمسين' THEN 'khamseen' ELSE NULL END;
     IF jsonb_typeof(b) IS DISTINCT FROM 'string' OR v_code IS NULL OR NOT EXISTS(SELECT 1 FROM public.ff_branches br WHERE br.code=v_code AND br.active) OR v_code=ANY(codes) THEN
      IF NOT ('invalid_branches'=ANY(reasons)) THEN reasons:=array_append(reasons,'invalid_branches');END IF;
     ELSE codes:=array_append(codes,v_code);END IF;
    END LOOP;
   END IF;
   IF jsonb_typeof(o->'items') IS DISTINCT FROM 'array' THEN reasons:=array_append(reasons,'invalid_components');
   ELSIF jsonb_array_length(o->'items') NOT BETWEEN 1 AND 50 THEN reasons:=array_append(reasons,'invalid_components');
   ELSE
    FOR i IN SELECT value FROM jsonb_array_elements(o->'items') LOOP
     IF jsonb_typeof(i) IS DISTINCT FROM 'object' OR jsonb_typeof(i->'name') IS DISTINCT FROM 'string' OR length(btrim(i->>'name')) NOT BETWEEN 1 AND 2000 OR jsonb_typeof(i->'qty') IS DISTINCT FROM 'number' THEN
      IF NOT ('invalid_components'=ANY(reasons)) THEN reasons:=array_append(reasons,'invalid_components');END IF;
      CONTINUE;
     END IF;
     IF (i->>'qty')::numeric NOT BETWEEN 1 AND 999 OR (i->>'qty')::numeric<>trunc((i->>'qty')::numeric) THEN
      IF NOT ('invalid_components'=ANY(reasons)) THEN reasons:=array_append(reasons,'invalid_components');END IF;CONTINUE;
     END IF;
     IF jsonb_typeof(i->'sku')='string' AND EXISTS(SELECT 1 FROM ff_private.ff360_menu_sync_map m WHERE m.sku=i->>'sku') THEN mapped:=mapped+1;
     ELSIF coalesce(i->>'sku','')='' AND jsonb_typeof(i->'partner')='string' AND length(btrim(i->>'partner'))>0 THEN partner:=partner+1;
     ELSE unmapped:=unmapped+1;END IF;
    END LOOP;
    IF unmapped>0 THEN reasons:=array_append(reasons,'unmapped_component');END IF;
    IF partner>0 THEN reasons:=array_append(reasons,'partner_component_requires_review');END IF;
   END IF;
  END IF;
  IF cardinality(reasons)=0 THEN ready:=ready+1;ELSE blocked:=blocked+1;END IF;
  rows:=rows||jsonb_build_array(jsonb_build_object('id',safe_id,'sku',safe_sku,'status',CASE WHEN cardinality(reasons)=0 THEN 'requires_mapping' ELSE 'blocked' END,'reasons',to_jsonb(reasons),'branch_codes',to_jsonb(codes),'mapped_components',mapped,'unmapped_components',unmapped,'partner_components',partner));
 END LOOP;
 RETURN jsonb_build_object('schema_version',1,'status',CASE WHEN total=0 THEN 'empty' ELSE 'review_required' END,'total',total,'ready_for_mapping',ready,'blocked',blocked,'rows',rows);
END $review$;
REVOKE ALL ON FUNCTION ff_private.ff360_offer_review(jsonb,timestamptz) FROM PUBLIC,anon,authenticated,service_role;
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
 update ff_private.ff360_menu_sync_state set snapshot=s,snapshot_hash=h,source_at=stamp,checked_at=clock_timestamp(),last_status=case when jsonb_array_length(p->'offers')>0 then 'known_products_synced_offers_need_mapping' else 'known_products_synced' end,updated_items=changed,unmapped_offers=jsonb_array_length(p->'offers'),offer_review=ff_private.ff360_offer_review(p->'offers',stamp) where singleton;
 return changed;
end $function$;
-- Preserve an unknown nonempty prior offer set as NULL pending the next source read.
UPDATE ff_private.ff360_menu_sync_state SET offer_review=ff_private.ff360_offer_review('[]'::jsonb,source_at)
WHERE singleton AND unmapped_offers=0 AND source_at IS NOT NULL;
DO $verify$
BEGIN
 IF (SELECT proacl::text FROM pg_proc WHERE oid='ff_private.ff360_menu_accept(jsonb)'::regprocedure)<>'{postgres=X/postgres}'
 OR (SELECT proacl::text FROM pg_proc WHERE oid='ff_private.ff360_offer_review(jsonb,timestamptz)'::regprocedure)<>'{postgres=X/postgres}'
 OR NOT (SELECT relrowsecurity FROM pg_class WHERE oid='ff_private.ff360_menu_sync_state'::regclass)
 THEN RAISE EXCEPTION 'Offer review ACL regression';END IF;
END $verify$;
