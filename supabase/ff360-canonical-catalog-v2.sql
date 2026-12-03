-- Fresh Fries 360 / F4: applied development database source guard and reviewed crosswalk validation.
-- Does not create products, change approved prices, grant client permissions, or change the public menu.
-- Prerequisites: existing ff360_menu_sync_map, ff360_menu_sync_state and ff_menu tables.
BEGIN;
CREATE OR REPLACE FUNCTION ff_private.ff360_guard_canonical_catalog()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE admin_context boolean := session_user='postgres' AND current_setting('role',true) IN ('none','postgres') AND auth.uid() IS NULL;
BEGIN
 IF admin_context THEN
  IF TG_OP='DELETE' THEN RETURN OLD; END IF;
  RETURN NEW;
 END IF;
 IF TG_RELID='public.ff_menu_items'::regclass THEN
  IF EXISTS(SELECT 1 FROM ff_private.ff360_menu_sync_map m WHERE m.luxe_item_id=OLD.id) THEN
   IF TG_OP='DELETE' THEN RAISE EXCEPTION 'الصنف مرتبط بالمنيو المركزي؛ التعديل من المصدر المعتمد' USING ERRCODE='42501'; END IF;
   IF ROW(NEW.id,NEW.category_id,NEW.name,NEW.price,NEW.active,NEW.sort_order,NEW.extra)
      IS DISTINCT FROM ROW(OLD.id,OLD.category_id,OLD.name,OLD.price,OLD.active,OLD.sort_order,OLD.extra) THEN
    RAISE EXCEPTION 'الصنف مرتبط بالمنيو المركزي؛ التعديل من المصدر المعتمد' USING ERRCODE='42501';
   END IF;
  END IF;
 ELSIF TG_RELID='public.ff_menu_categories'::regclass THEN
  IF EXISTS(SELECT 1 FROM public.ff_menu_items i JOIN ff_private.ff360_menu_sync_map m ON m.luxe_item_id=i.id WHERE i.category_id=OLD.id) THEN
   IF TG_OP='DELETE' THEN RAISE EXCEPTION 'القسم مرتبط بالمنيو المركزي' USING ERRCODE='42501'; END IF;
   IF ROW(NEW.id,NEW.name,NEW.active,NEW.sort_order) IS DISTINCT FROM ROW(OLD.id,OLD.name,OLD.active,OLD.sort_order) THEN
    RAISE EXCEPTION 'القسم مرتبط بالمنيو المركزي' USING ERRCODE='42501';
   END IF;
  END IF;
 ELSE RAISE EXCEPTION 'Invalid catalog guard target' USING ERRCODE='42501';
 END IF;
 IF TG_OP='DELETE' THEN RETURN OLD; END IF;
 RETURN NEW;
END $function$
;
REVOKE ALL ON FUNCTION ff_private.ff360_guard_canonical_catalog() FROM PUBLIC,anon,authenticated,service_role;
CREATE OR REPLACE TRIGGER ff360_canonical_category_guard BEFORE DELETE OR UPDATE ON public.ff_menu_categories FOR EACH ROW EXECUTE FUNCTION ff_private.ff360_guard_canonical_catalog();
CREATE OR REPLACE TRIGGER ff360_canonical_item_guard BEFORE DELETE OR UPDATE ON public.ff_menu_items FOR EACH ROW EXECUTE FUNCTION ff_private.ff360_guard_canonical_catalog();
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
 or exists(select 1 from ff_private.ff360_menu_sync_map m join public.ff_menu_items i on i.id=m.luxe_item_id join public.ff_menu_categories c on c.id=i.category_id where not c.active)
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
 update ff_private.ff360_menu_sync_state set snapshot=s,snapshot_hash=h,source_at=stamp,checked_at=clock_timestamp(),last_status=case when jsonb_array_length(p->'offers')>0 then 'known_products_synced_offers_need_mapping' else 'known_products_synced' end,updated_items=changed,unmapped_offers=jsonb_array_length(p->'offers') where singleton;
 return changed;
end $function$
;
REVOKE ALL ON FUNCTION ff_private.ff360_menu_accept(jsonb) FROM PUBLIC,anon,authenticated,service_role;
COMMIT;
