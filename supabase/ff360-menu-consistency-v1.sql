-- Fresh Fries 360 F4: applied read-only catalog consistency verification.
-- Existing manager envelope; no new client grants.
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
  SELECT m.luxe_item_id,min((s->'options'->m.option_id->>'price')::numeric) price,bool_or((s->'options'->m.option_id->>'available')::boolean) active
  FROM ff_private.ff360_menu_sync_map m GROUP BY m.luxe_item_id
 )
 SELECT count(*) FILTER(WHERE i.price IS DISTINCT FROM d.price),count(*) FILTER(WHERE i.active IS DISTINCT FROM d.active),count(*) FILTER(WHERE c.active IS DISTINCT FROM true)
 INTO price_drift,availability_drift,category_drift
 FROM desired d LEFT JOIN public.ff_menu_items i ON i.id=d.luxe_item_id LEFT JOIN public.ff_menu_categories c ON c.id=i.category_id;
 SELECT count(*) INTO legacy_active FROM public.ff_menu_items i WHERE i.active AND NOT EXISTS(SELECT 1 FROM ff_private.ff360_menu_sync_map m WHERE m.luxe_item_id=i.id);
 RETURN jsonb_build_object('consistent',price_drift=0 AND availability_drift=0 AND category_drift=0,'snapshot_valid',true,'mapping_valid',true,'price_drift',price_drift,'availability_drift',availability_drift,'category_drift',category_drift,'unmapped_active_items',legacy_active);
END $function$
;
REVOKE ALL ON FUNCTION ff_private.ff360_menu_consistency() FROM PUBLIC,anon,authenticated,service_role;
CREATE OR REPLACE FUNCTION ff_private.ff360_center_auxiliary(p_branch uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
 SET search_path TO ''
AS $function$
declare today date:=(statement_timestamp() at time zone 'Asia/Aden')::date; b record; d record; days jsonb:='{}'; counts jsonb; audit_rows jsonb; sync_state jsonb; consistency jsonb;
begin
 if not ff_private.ff360_manager_context(p_branch) then return null;end if;
 for d in select today-6+g.n as day from generate_series(0,6) g(n) loop days:=jsonb_set(days,array[d.day::text],'0'::jsonb);end loop;
 for b in select id from public.ff_branches where ff_private.ff360_is_operating_branch(id) and (p_branch is null or id=p_branch) loop
  for d in select * from ff_private.ff360_audit_summary(b.id,today-6,today) loop
   days:=jsonb_set(days,array[d.calendar_date::text],to_jsonb((days->>d.calendar_date::text)::numeric+d.event_count));
  end loop;
 end loop;
 select jsonb_agg(jsonb_build_object('calendar_date',k,'event_count',v) order by k) into audit_rows from jsonb_each(days) e(k,v);
 consistency:=ff_private.ff360_menu_consistency();
 select jsonb_build_object(
 'status',case when not exists(select 1 from cron.job j where j.jobname='ff360_menu_sync_v1' and j.active) then 'inactive'
 when s.last_status like 'rejected_%' or s.last_status='response_timeout' then 'failed'
 when (consistency->>'consistent') IS DISTINCT FROM 'true' then 'failed'
 when s.source_at is null or s.checked_at is null or s.source_at<statement_timestamp()-interval '15 minutes' or s.checked_at<statement_timestamp()-interval '10 minutes' or s.source_at>statement_timestamp()+interval '1 minute' or s.checked_at>statement_timestamp()+interval '1 minute' then 'unavailable'
 when s.last_status='known_products_synced' then 'healthy'
 when s.last_status='known_products_synced_offers_need_mapping' then 'needs_mapping'
 else 'unavailable' end,
 'consistency',consistency,
 'source_at',s.source_at,'checked_at',s.checked_at,'option_count',(select count(*) from ff_private.ff360_menu_sync_map),
 'sku_count',(select count(distinct sku) from ff_private.ff360_menu_sync_map),'updated_items',s.updated_items,
 'unmapped_offers',s.unmapped_offers,'job_active',exists(select 1 from cron.job j where j.jobname='ff360_menu_sync_v1' and j.active))
 into sync_state from ff_private.ff360_menu_sync_state s where s.singleton;
 return jsonb_build_object('audit',jsonb_build_object('source','ff_audit_log','timezone','Asia/Aden','scope','operating_branches_only','start',today-6,'end',today,'days',audit_rows),'menu_sync',sync_state);
end $function$
;
REVOKE ALL ON FUNCTION ff_private.ff360_center_auxiliary(uuid) FROM PUBLIC,anon,authenticated,service_role;
COMMIT;
