-- F4: enforce the approved V14 SKU group/category correspondence in both health and ingestion.
-- No price, availability, category assignments, grants or historic transactions are changed.
BEGIN;
CREATE OR REPLACE FUNCTION ff_private.ff360_menu_consistency()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
 SET search_path TO ''
AS $function$
DECLARE s jsonb; h text; n bigint; skus bigint; invalid_options bigint; price_drift bigint; availability_drift bigint; category_drift bigint; legacy_active bigint; invalid_groups bigint;
BEGIN
 IF current_user<>'postgres' THEN RAISE EXCEPTION 'administrative read only' USING ERRCODE='42501';END IF;
 SELECT snapshot,snapshot_hash INTO s,h FROM ff_private.ff360_menu_sync_state WHERE singleton;
 IF jsonb_typeof(s) IS DISTINCT FROM 'object' OR s->>'version' IS DISTINCT FROM 'V14' OR jsonb_typeof(s->'options') IS DISTINCT FROM 'object' OR jsonb_typeof(s->'rules') IS DISTINCT FROM 'object' OR jsonb_typeof(s->'addonSkus') IS DISTINCT FROM 'object' OR h IS DISTINCT FROM encode(extensions.digest(s::text,'sha256'),'hex') THEN
  RETURN jsonb_build_object('consistent',false,'snapshot_valid',false);
 END IF;
 SELECT count(*),count(DISTINCT sku) INTO n,skus FROM ff_private.ff360_menu_sync_map;
 SELECT count(*) INTO invalid_options FROM ff_private.ff360_menu_sync_map m
 WHERE jsonb_typeof(s->'options'->m.option_id) IS DISTINCT FROM 'object'
 OR s->'options'->m.option_id->>'sku' IS DISTINCT FROM m.sku
 OR jsonb_typeof(s->'options'->m.option_id->'price') IS DISTINCT FROM 'number'
 OR jsonb_typeof(s->'options'->m.option_id->'available') IS DISTINCT FROM 'boolean'
 OR s->'options'->m.option_id->'requiresMeal' IS DISTINCT FROM to_jsonb(m.requires_meal)
 OR s->'options'->m.option_id->'linkAddonIds' IS DISTINCT FROM m.linked_addons;
 IF n NOT BETWEEN 30 AND 500 OR skus<26 OR n<>(SELECT count(*) FROM jsonb_object_keys(s->'options')) OR invalid_options<>0 THEN
  RETURN jsonb_build_object('consistent',false,'snapshot_valid',true,'mapping_valid',false,'invalid_options',invalid_options);
 END IF;
 SELECT count(*) INTO invalid_groups FROM (
  SELECT 1 FROM ff_private.ff360_menu_sync_map m GROUP BY m.sku HAVING count(DISTINCT m.luxe_item_id)<>1
  UNION ALL
  SELECT 1 FROM ff_private.ff360_menu_sync_map m GROUP BY m.luxe_item_id HAVING count(DISTINCT m.sku)<>1 OR count(DISTINCT s->'options'->m.option_id->'price')<>1
 ) bad;
 IF invalid_groups<>0 THEN RETURN jsonb_build_object('consistent',false,'snapshot_valid',true,'mapping_valid',false,'invalid_groups',invalid_groups);END IF;
 WITH desired AS (
  SELECT m.luxe_item_id,min(split_part(m.sku,'-',2)) sku_group,min((s->'options'->m.option_id->>'price')::numeric) price,bool_or((s->'options'->m.option_id->>'available')::boolean) active
  FROM ff_private.ff360_menu_sync_map m GROUP BY m.luxe_item_id
 )
 SELECT count(*) FILTER(WHERE i.price IS DISTINCT FROM d.price),count(*) FILTER(WHERE i.active IS DISTINCT FROM d.active),count(*) FILTER(WHERE c.active IS DISTINCT FROM true OR d.sku_group NOT IN ('MN','BG','SM','DR','ADD') OR c.name IS DISTINCT FROM (CASE d.sku_group WHEN 'MN' THEN 'الوجبات الرئيسية' WHEN 'BG' THEN 'البرجر' WHEN 'SM' THEN 'السمبوسة' WHEN 'DR' THEN 'المشروبات' WHEN 'ADD' THEN 'الإضافات' END))
 INTO price_drift,availability_drift,category_drift
 FROM desired d LEFT JOIN public.ff_menu_items i ON i.id=d.luxe_item_id LEFT JOIN public.ff_menu_categories c ON c.id=i.category_id;
 SELECT count(*) INTO legacy_active FROM public.ff_menu_items i WHERE i.active AND NOT EXISTS(SELECT 1 FROM ff_private.ff360_menu_sync_map m WHERE m.luxe_item_id=i.id);
 RETURN jsonb_build_object('consistent',price_drift=0 AND availability_drift=0 AND category_drift=0,'snapshot_valid',true,'mapping_valid',true,'price_drift',price_drift,'availability_drift',availability_drift,'category_drift',category_drift,'unmapped_active_items',legacy_active);
END $function$
;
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
 update ff_private.ff360_menu_sync_state set snapshot=s,snapshot_hash=h,source_at=stamp,checked_at=clock_timestamp(),last_status=case when jsonb_array_length(p->'offers')>0 then 'known_products_synced_offers_need_mapping' else 'known_products_synced' end,updated_items=changed,unmapped_offers=jsonb_array_length(p->'offers') where singleton;
 return changed;
end $function$
;
DO $guard$ BEGIN IF ff_private.ff360_menu_consistency()->>'consistent' IS DISTINCT FROM 'true' THEN RAISE EXCEPTION 'Existing reviewed catalog baseline failed'; END IF; END $guard$;
COMMIT;
