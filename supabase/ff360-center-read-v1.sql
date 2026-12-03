-- FF360 F3 read-only center. Applied to the existing development database.
-- Existing A08 ACL retained. No new client grants or feature flag changes.
BEGIN;
CREATE OR REPLACE FUNCTION ff_private.ff360_center_auxiliary(p_branch uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
 SET search_path TO ''
AS $function$
declare today date:=(statement_timestamp() at time zone 'Asia/Aden')::date; b record; d record; days jsonb:='{}'; counts jsonb; audit_rows jsonb; sync_state jsonb;
begin
 if not ff_private.ff360_manager_context(p_branch) then return null;end if;
 for d in select today-6+g.n as day from generate_series(0,6) g(n) loop days:=jsonb_set(days,array[d.day::text],'0'::jsonb);end loop;
 for b in select id from public.ff_branches where ff_private.ff360_is_operating_branch(id) and (p_branch is null or id=p_branch) loop
  for d in select * from ff_private.ff360_audit_summary(b.id,today-6,today) loop
   days:=jsonb_set(days,array[d.calendar_date::text],to_jsonb((days->>d.calendar_date::text)::numeric+d.event_count));
  end loop;
 end loop;
 select jsonb_agg(jsonb_build_object('calendar_date',k,'event_count',v) order by k) into audit_rows from jsonb_each(days) e(k,v);
 select jsonb_build_object(
 'status',case when not exists(select 1 from cron.job j where j.jobname='ff360_menu_sync_v1' and j.active) then 'inactive'
 when s.last_status='known_products_synced' and s.source_at>=statement_timestamp()-interval '15 minutes' and s.checked_at>=statement_timestamp()-interval '10 minutes' then 'healthy'
 when s.last_status='known_products_synced_offers_need_mapping' then 'needs_mapping'
 when s.last_status like 'rejected_%' or s.last_status='response_timeout' then 'failed'
 else 'unavailable' end,
 'source_at',s.source_at,'checked_at',s.checked_at,'option_count',(select count(*) from ff_private.ff360_menu_sync_map),
 'sku_count',(select count(distinct sku) from ff_private.ff360_menu_sync_map),'updated_items',s.updated_items,
 'unmapped_offers',s.unmapped_offers,'job_active',exists(select 1 from cron.job j where j.jobname='ff360_menu_sync_v1' and j.active))
 into sync_state from ff_private.ff360_menu_sync_state s where s.singleton;
 return jsonb_build_object('audit',jsonb_build_object('source','ff_audit_log','timezone','Asia/Aden','scope','operating_branches_only','start',today-6,'end',today,'days',audit_rows),'menu_sync',sync_state);
end $function$
;
REVOKE ALL ON FUNCTION ff_private.ff360_center_auxiliary(uuid) FROM public,anon,authenticated,service_role;
CREATE OR REPLACE FUNCTION ff_private.ff360_center_envelope(p_branch uuid, p_source jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
 SET search_path TO ''
AS $function$
declare b record; r jsonb; m record; val jsonb; n int:=0; expected int:=case when p_branch is null then 3 else 1 end;
 totals jsonb:='{"orders_today":0,"late_today":0,"completed_today":0,"available_drivers":0}';
 items jsonb:='[]'; cards jsonb; modules jsonb; integrations jsonb; vals jsonb;
begin
 if not ff_private.ff360_manager_context(p_branch) then return null;end if;
 if p_source->>'role' is distinct from 'manager' or p_source->>'business_day' is distinct from public.ff_business_date(now())::text
 or jsonb_typeof(p_source->'branch_status') is distinct from 'array' then return null;end if;
 for b in select id,code from public.ff_branches where ff_private.ff360_is_operating_branch(id) and (p_branch is null or id=p_branch) order by code loop
  if (select count(*) from jsonb_array_elements(p_source->'branch_status') x where x->>'branch_id'=b.id::text)<>1 then return null;end if;
  select x into r from jsonb_array_elements(p_source->'branch_status') x where x->>'branch_id'=b.id::text;
  if r->>'active' is distinct from 'true' then return null;end if;
  vals:='{}';
  for m in select metric_key from ff_private.ff360_metric_registry order by metric_key loop
   if not (totals ? m.metric_key) then return null;end if;
   val:=r->m.metric_key;
   if jsonb_typeof(val) is distinct from 'number' or val::text !~ '^[0-9]+$' or (val::text)::numeric>9007199254740991 then return null;end if;
   if (totals->>m.metric_key)::numeric+(val::text)::numeric>9007199254740991 then return null;end if;
   vals:=jsonb_set(vals,array[m.metric_key],val);
   totals:=jsonb_set(totals,array[m.metric_key],to_jsonb((totals->>m.metric_key)::numeric+(val::text)::numeric));
  end loop;
  if (select count(*) from jsonb_object_keys(vals))<>4 then return null;end if;
  items:=items||jsonb_build_array(jsonb_build_object('branch_code',b.code,'metrics',vals));n:=n+1;
 end loop;
 if n<>expected then return null;end if;
 select jsonb_agg(jsonb_build_object('metric_key',mr.metric_key,'title_ar',mr.title_ar,'definition_ar',mr.definition_ar,'period_key',mr.period_key,'definition_version',mr.definition_version) order by c.sort_order) into cards
 from ff_private.ff360_metric_registry mr join ff_private.ff360_card_registry c using(metric_key);
 select jsonb_agg(to_jsonb(x) order by x.sort_order) into modules from ff_private.ff360_search_module_catalog('',p_branch) x;
 select jsonb_agg(to_jsonb(x) order by x.sort_order) into integrations from ff_private.ff360_integration_catalog(p_branch) x;
 if jsonb_array_length(cards) is distinct from 4 or jsonb_array_length(modules) is distinct from 12 or jsonb_array_length(integrations) is distinct from 12 then return null;end if;
 return jsonb_build_object('schema_version',1,'source','A08','environment','development','timezone','Asia/Aden','business_day',p_source->>'business_day','as_of',statement_timestamp(),'branch_id',p_branch,'branch_count',n,'branches',items,'totals',totals,'cards',cards,'modules',modules,'integrations',integrations,'mode','existing_read_only')||coalesce(ff_private.ff360_center_auxiliary(p_branch),'{}'::jsonb);
end $function$
;
REVOKE ALL ON FUNCTION ff_private.ff360_center_envelope(uuid,jsonb) FROM public,anon,authenticated,service_role;
CREATE OR REPLACE FUNCTION public.ff80_dashboard_metrics(p_branch uuid DEFAULT NULL::uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE r text; branches uuid[]; driver uuid; work_day date:=public.ff_business_date(now()); result jsonb;
BEGIN
 SELECT role_name,branch_ids,driver_id INTO r,branches,driver FROM ff_private.a08_dashboard_scope(p_branch);
 WITH scoped AS MATERIALIZED (SELECT * FROM ff_private.a08_order_rows(p_branch,r,branches,driver,work_day)),
 ready AS MATERIALIZED (SELECT * FROM ff_private.a08_ready_rows(p_branch,r,branches)),
 order_counts AS (SELECT branch_id,count(*) AS orders,count(*) FILTER(WHERE status='delivered') AS completed,count(*) FILTER(WHERE status NOT IN ('delivered','cancelled') AND created_at<now()-interval '60 minutes') AS late FROM scoped GROUP BY branch_id),
 ready_counts AS (SELECT branch_id,count(*) AS ready_count FROM ready GROUP BY branch_id),
 activity AS (SELECT s.order_number,s.branch_id,b.name AS branch_name,s.status,s.updated_at FROM scoped s JOIN public.ff_branches b ON b.id=s.branch_id WHERE r IN ('manager','supervisor','customer_service','cashier','driver') ORDER BY s.updated_at DESC,s.order_id DESC LIMIT 5)
 SELECT jsonb_build_object('business_day',work_day,'role',r,'orders_today',(SELECT count(*) FROM scoped),
 'late_today',(SELECT count(*) FROM scoped WHERE status NOT IN ('delivered','cancelled') AND created_at<now()-interval '60 minutes'),
 'completed_today',(SELECT count(*) FROM scoped WHERE status='delivered'),
 'available_drivers',CASE WHEN r IN ('manager','supervisor','customer_service') THEN (SELECT count(*) FROM ready) ELSE NULL END,
 'branch_status',coalesce((SELECT jsonb_agg(jsonb_build_object('branch_id',b.id,'branch_name',b.name,'active',b.active,'orders_today',coalesce(c.orders,0),'completed_today',coalesce(c.completed,0),'late_today',coalesce(c.late,0),'available_drivers',CASE WHEN r IN ('manager','supervisor','customer_service') THEN coalesce(rc.ready_count,0) ELSE NULL END) ORDER BY b.code,b.id)
 FROM public.ff_branches b LEFT JOIN order_counts c ON c.branch_id=b.id LEFT JOIN ready_counts rc ON rc.branch_id=b.id
 WHERE (p_branch IS NULL OR b.id=p_branch) AND (r='manager' OR b.id=ANY(branches)) AND (r IN ('manager','supervisor','customer_service','cashier','driver'))),'[]'::jsonb),
 'recent_activity',coalesce((SELECT jsonb_agg(to_jsonb(a) ORDER BY a.updated_at DESC,a.order_number DESC) FROM activity a),'[]'::jsonb))
 INTO result;
 -- Extend only the existing authorized manager read; retain the original A08 response for other roles.
 IF r='manager' AND ff_private.ff360_manager_context(p_branch) THEN
  BEGIN
  result:=result||jsonb_build_object('ff360_center',ff_private.ff360_center_envelope(p_branch,result));
  EXCEPTION WHEN OTHERS THEN
   -- A failure of the new center cannot interrupt the existing A08 dashboard.
   result:=result||jsonb_build_object('ff360_center',null);
  END;
 END IF;
 RETURN result;
END $function$
;
COMMIT;
