-- F11 scoped development readiness counts; existing manager A08 only.
BEGIN;
CREATE FUNCTION ff_private.ff360_institutional_dev_status(p_branch uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SET search_path TO '' AS $fn$
DECLARE result jsonb; gl_enabled boolean; inv_enabled boolean;
BEGIN
 IF NOT ff_private.ff360_manager_context(p_branch) THEN RETURN NULL;END IF;
 SELECT enabled INTO gl_enabled FROM ff_private.ff360_gl_dev_gate WHERE singleton;
 SELECT enabled INTO inv_enabled FROM ff_private.ff360_inventory_dev_gate WHERE singleton;
 IF gl_enabled IS NULL OR inv_enabled IS NULL THEN RETURN NULL;END IF;
 WITH branches AS MATERIALIZED(SELECT id FROM public.ff_branches WHERE ff_private.ff360_is_operating_branch(id) AND (p_branch IS NULL OR id=p_branch)),
 warehouses AS MATERIALIZED(SELECT w.id FROM ff_private.ff360_inventory_warehouses w WHERE (w.branch_id IS NULL AND p_branch IS NULL AND w.warehouse_kind='central') OR w.branch_id IN (SELECT id FROM branches)),
 journals AS MATERIALIZED(SELECT e.id,e.sealed FROM ff_private.ff360_gl_entries e JOIN branches b ON b.id=e.branch_id),
 movements AS MATERIALIZED(SELECT m.id FROM ff_private.ff360_inventory_movements m WHERE m.from_warehouse_id IN(SELECT id FROM warehouses) OR m.to_warehouse_id IN(SELECT id FROM warehouses)),
 purchases AS MATERIALIZED(SELECT o.id FROM ff_private.ff360_purchase_orders o WHERE o.warehouse_id IN(SELECT id FROM warehouses)),
 purchase_lines AS MATERIALIZED(SELECT l.id FROM ff_private.ff360_purchase_order_lines l JOIN purchases o ON o.id=l.order_id)
 SELECT jsonb_build_object('schema_version',1,'mode','development_readiness_only','scope','operating_branches_plus_central_when_global','branch_id',p_branch,'as_of',statement_timestamp(),'commercial_activation',false,
 'accounting',jsonb_build_object('gate_enabled',gl_enabled,'accounts',CASE WHEN p_branch IS NULL THEN (SELECT count(*) FROM ff_private.ff360_gl_accounts) ELSE NULL END,'entries',(SELECT count(*) FROM journals),'sealed_entries',(SELECT count(*) FROM journals WHERE sealed),'lines',(SELECT count(*) FROM ff_private.ff360_gl_lines l JOIN journals j ON j.id=l.entry_id)),
 'inventory',jsonb_build_object('gate_enabled',inv_enabled,'materials',CASE WHEN p_branch IS NULL THEN (SELECT count(*) FROM ff_private.ff360_inventory_materials) ELSE NULL END,'warehouses',(SELECT count(*) FROM warehouses),'movements',(SELECT count(*) FROM movements),'balance_rows',(SELECT count(*) FROM ff_private.ff360_inventory_balances b JOIN warehouses w ON w.id=b.warehouse_id),'drifts',(SELECT count(*) FROM ff_private.ff360_inventory_reconciliation r JOIN warehouses w ON w.id=r.warehouse_id WHERE NOT r.consistent)),
 'purchases',jsonb_build_object('supplier_refs',CASE WHEN p_branch IS NULL THEN (SELECT count(*) FROM ff_private.ff360_purchase_supplier_refs) ELSE NULL END,'verified_supplier_refs',CASE WHEN p_branch IS NULL THEN (SELECT count(*) FROM ff_private.ff360_purchase_supplier_refs WHERE verified) ELSE NULL END,'orders',(SELECT count(*) FROM purchases),'lines',(SELECT count(*) FROM purchase_lines),'receipts',(SELECT count(*) FROM ff_private.ff360_purchase_receipts r JOIN purchase_lines l ON l.id=r.order_line_id)),
 'hr',CASE WHEN p_branch IS NULL THEN (SELECT jsonb_build_object('scope','global_identity_review_only','candidates',candidates,'verified',verified,'pending',pending,'profile_candidates',profile_candidates,'staff_candidates',staff_candidates) FROM ff_private.ff360_hr_identity_review_status) ELSE NULL END)
 INTO result;
 RETURN result;
END $fn$;
REVOKE ALL ON FUNCTION ff_private.ff360_institutional_dev_status(uuid) FROM PUBLIC,anon,authenticated,service_role;
CREATE OR REPLACE FUNCTION ff_private.ff360_center_auxiliary(p_branch uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
 SET search_path TO ''
AS $function$
declare today date:=(statement_timestamp() at time zone 'Asia/Aden')::date; b record; d record; days jsonb:='{}'; counts jsonb; audit_rows jsonb; sync_state jsonb; consistency jsonb; invoice_summary jsonb;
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
 -- Counts only: no invoice identifiers, amounts, customer or employee data leave the private view.
 with scoped as materialized (
  select ev.reference,ev.order_id from ff_private.ff360_invoice_reference_events ev
  join public.ff_branches br on br.id=ev.branch_id and br.active and br.code in ('cairo','sam_mall','khamseen')
  where (p_branch is null or ev.branch_id=p_branch)
  and ev.event_at >= ((today-6)::timestamp at time zone 'Asia/Aden')
  and ev.event_at < ((today+1)::timestamp at time zone 'Asia/Aden')
 ), grouped as (
  select reference,count(*) events,count(distinct order_id) linked_orders,count(*) filter(where order_id is null) unlinked
  from scoped where reference is not null group by reference
 )
 select jsonb_build_object('source','ff360_invoice_reference_events','scope','operating_branches_only','timezone','Asia/Aden','start',today-6,'end',today,'branch_id',p_branch,
 'events',(select count(*) from scoped),'with_reference',(select count(*) from scoped where reference is not null),
 'without_reference',(select count(*) from scoped where reference is null),
 'reference_groups',(select count(*) from grouped),
 'cross_order_review',(select count(*) from grouped where linked_orders>1),
 'unlinked_ticket_review',(select count(*) from grouped where linked_orders<=1 and unlinked>0 and events>1),
 'same_order_reuse',(select count(*) from grouped where linked_orders=1 and unlinked=0 and events>1),
 'mode','reference_review_not_financial_totals') into invoice_summary;
 return jsonb_build_object('audit',jsonb_build_object('source','ff_audit_log','timezone','Asia/Aden','scope','operating_branches_only','start',today-6,'end',today,'days',audit_rows),'menu_sync',sync_state,'invoice_reference_review',invoice_summary,'financial_development',ff_private.ff360_financial_dev_status(p_branch),'institutional_development',ff_private.ff360_institutional_dev_status(p_branch));
end $function$
;
DO $qa$
DECLARE m uuid;ms uuid;c uuid;cs uuid;b uuid;a jsonb;q jsonb;
BEGIN
 SELECT p.user_id,se.id INTO m,ms FROM public.ff_profiles p JOIN auth.sessions se ON se.user_id=p.user_id WHERE p.role='manager' AND p.active AND (se.not_after IS NULL OR se.not_after>now()) ORDER BY se.created_at DESC LIMIT 1;
 SELECT p.user_id,se.id INTO c,cs FROM public.ff_profiles p JOIN auth.sessions se ON se.user_id=p.user_id WHERE p.role='customer_service' AND p.active AND (se.not_after IS NULL OR se.not_after>now()) ORDER BY se.created_at DESC LIMIT 1;
 SELECT id INTO STRICT b FROM public.ff_branches WHERE code='cairo' AND active;
 IF m IS NULL OR c IS NULL THEN RAISE EXCEPTION 'session fixture unavailable';END IF;
 IF ff_private.ff360_institutional_dev_status(NULL) IS NOT NULL THEN RAISE EXCEPTION 'anonymous status permitted';END IF;
 PERFORM set_config('request.jwt.claim.sub',m::text,true);PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',m,'session_id',ms,'role','authenticated')::text,true);
 a:=ff_private.ff360_institutional_dev_status(NULL);
 IF a->>'commercial_activation' IS DISTINCT FROM 'false' OR a->'accounting'->>'gate_enabled' IS DISTINCT FROM 'false' OR a->'inventory'->>'gate_enabled' IS DISTINCT FROM 'false' OR a->'purchases'->>'orders' IS DISTINCT FROM '0' OR a->'hr'->>'candidates' IS DISTINCT FROM '9' OR a->'hr'->>'verified' IS DISTINCT FROM '0' THEN RAISE EXCEPTION 'global status mismatch';END IF;
 q:=public.ff80_dashboard_metrics(NULL)->'ff360_center';
 IF q->'institutional_development' IS DISTINCT FROM a OR q->'financial_development' IS NULL THEN RAISE EXCEPTION 'A08 route or previous contract changed';END IF;
 a:=public.ff80_dashboard_metrics(b)->'ff360_center'->'institutional_development';
 IF a->>'branch_id' IS DISTINCT FROM b::text OR a->'hr' IS DISTINCT FROM 'null'::jsonb OR a->'accounting'->'accounts' IS DISTINCT FROM 'null'::jsonb OR a->'purchases'->'supplier_refs' IS DISTINCT FROM 'null'::jsonb THEN RAISE EXCEPTION 'branch/global scope leak';END IF;
 IF ff_private.ff360_institutional_dev_status(gen_random_uuid()) IS NOT NULL THEN RAISE EXCEPTION 'unknown branch permitted';END IF;
 PERFORM set_config('request.jwt.claim.sub',c::text,true);PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',c,'session_id',cs,'role','authenticated')::text,true);
 IF ff_private.ff360_institutional_dev_status(NULL) IS NOT NULL OR public.ff80_dashboard_metrics(NULL) ? 'ff360_center' THEN RAISE EXCEPTION 'nonmanager summary leak';END IF;
END $qa$;
COMMIT;