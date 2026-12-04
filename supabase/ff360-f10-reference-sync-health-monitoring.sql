-- Applied migration 20261204083814
-- F10/F11: global manager-only read monitoring for EXISTING reference synchronization.
-- No scheduling change, network call, source write, secret read, new grant or external dispatch.
CREATE FUNCTION ff_private.ff360_reference_sync_status(p_now timestamptz,p_job_active boolean,p_revision bigint,p_requested bigint,p_expected bigint,p_local bigint,p_mismatch bigint,p_success timestamptz,p_checked timestamptz,p_worker text)
RETURNS text LANGUAGE sql IMMUTABLE SET search_path TO '' AS $fn$
SELECT CASE
 WHEN p_job_active IS FALSE THEN 'inactive'
 WHEN p_now IS NULL OR NOT isfinite(p_now) OR p_job_active IS DISTINCT FROM true OR p_revision IS NULL OR p_revision<1 OR p_requested IS NULL OR p_requested<1 OR p_expected IS NULL OR p_expected<0 OR p_local IS NULL OR p_local<0 OR p_mismatch IS NULL OR p_mismatch<0 OR p_mismatch>p_local OR p_worker IS NULL OR p_worker NOT IN ('none','queued','claimed','success','failed','expired') THEN 'unavailable'
 WHEN p_local<>p_expected OR p_mismatch<>0 THEN 'inconsistent'
 WHEN p_worker IN ('failed','expired') THEN 'failed'
 WHEN p_success IS NULL OR p_checked IS NULL OR NOT isfinite(p_success) OR NOT isfinite(p_checked) OR p_success>p_now+interval '1 minute' OR p_checked>p_now+interval '1 minute' THEN 'unavailable'
 WHEN p_success<p_now-interval '15 minutes' OR p_checked<p_now-interval '15 minutes' THEN 'stale'
 WHEN p_revision<p_requested THEN 'pending_revision'
 WHEN p_worker IN ('queued','claimed') THEN 'refreshing'
 WHEN p_worker='success' THEN 'healthy'
 ELSE 'unavailable' END
$fn$;
REVOKE ALL ON FUNCTION ff_private.ff360_reference_sync_status(timestamptz,boolean,bigint,bigint,bigint,bigint,bigint,timestamptz,timestamptz,text) FROM PUBLIC,anon,authenticated,service_role;
CREATE FUNCTION ff_private.ff360_reference_sync_health(p_branch uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SET search_path TO '' AS $fn$
DECLARE t timestamptz:=statement_timestamp(); s ff_private.ff360_supplier_sync_state%ROWTYPE; e ff_private.ff360_employee_sync_state%ROWTYPE; active boolean; worker text; target_revision bigint; sc bigint; ec bigint; sm bigint; em bigint; attempts jsonb;
BEGIN
 IF p_branch IS NOT NULL OR NOT ff_private.ff360_manager_context(NULL) THEN RETURN NULL;END IF;
 SELECT * INTO s FROM ff_private.ff360_supplier_sync_state WHERE singleton;
 IF NOT FOUND THEN RETURN NULL;END IF;
 SELECT * INTO e FROM ff_private.ff360_employee_sync_state WHERE singleton;
 IF NOT FOUND THEN RETURN NULL;END IF;
 active:=EXISTS(SELECT 1 FROM cron.job WHERE jobname='ff360_supplier_master_sync_v1' AND cron.job.active);
 SELECT status INTO worker FROM ff_private.ff360_supplier_sync_requests ORDER BY created_at DESC,id DESC LIMIT 1;
 worker:=coalesce(worker,'none');
 target_revision:=greatest(s.revision,s.requested_revision);
 SELECT count(*),count(*) FILTER(WHERE source_revision IS DISTINCT FROM s.revision) INTO sc,sm FROM ff_private.ff360_purchase_supplier_refs WHERE source_present AND source_revision IS NOT NULL;
 SELECT count(*),count(*) FILTER(WHERE source_revision IS DISTINCT FROM e.revision) INTO ec,em FROM ff_private.ff360_employee_master_refs WHERE source_present;
 SELECT jsonb_build_object('total',count(*),'success',count(*) FILTER(WHERE status='success'),'failed',count(*) FILTER(WHERE status='failed'),'expired',count(*) FILTER(WHERE status='expired'),'queued',count(*) FILTER(WHERE status='queued'),'claimed',count(*) FILTER(WHERE status='claimed')) INTO attempts FROM ff_private.ff360_supplier_sync_requests WHERE created_at>=t-interval '24 hours' AND created_at<=t;
 RETURN jsonb_build_object('schema_version',1,'source','ff360_reference_sync_health','scope','global_reference_sync_only','branch_id',NULL,'mode','existing_read_only','as_of',t,'window_start',t-interval '24 hours','job_active',active,'latest_worker_status',worker,'attempts',attempts,
 'supplier',jsonb_build_object('status',ff_private.ff360_reference_sync_status(t,active,s.revision,target_revision,s.row_count,sc,sm,s.last_success_at,s.checked_at,worker),'revision',s.revision,'requested_revision',target_revision,'source_count',s.row_count,'local_count',sc,'revision_mismatches',sm,'last_success_at',s.last_success_at,'checked_at',s.checked_at),
 'employee',jsonb_build_object('status',ff_private.ff360_reference_sync_status(t,active,e.revision,target_revision,e.row_count,ec,em,e.last_success_at,e.last_success_at,worker),'revision',e.revision,'requested_revision',target_revision,'source_count',e.row_count,'local_count',ec,'revision_mismatches',em,'last_success_at',e.last_success_at,'checked_at',e.last_success_at));
END $fn$;
REVOKE ALL ON FUNCTION ff_private.ff360_reference_sync_health(uuid) FROM PUBLIC,anon,authenticated,service_role;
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
 return jsonb_build_object('audit',jsonb_build_object('source','ff_audit_log','timezone','Asia/Aden','scope','operating_branches_only','start',today-6,'end',today,'days',audit_rows),'menu_sync',sync_state,'reference_sync_health',ff_private.ff360_reference_sync_health(p_branch),'invoice_reference_review',invoice_summary,'financial_development',ff_private.ff360_financial_dev_status(p_branch),'institutional_development',ff_private.ff360_institutional_dev_status(p_branch));
end $function$
;
DO $qa$
DECLARE t timestamptz:='2026-12-04T08:00:00Z'; h integer:=0;
BEGIN
 IF ff_private.ff360_reference_sync_status(t,true,14,14,12,12,0,t,t,'success')<>'healthy' THEN RAISE EXCEPTION 'fresh equal snapshot rejected';END IF;h:=h+1;
 IF ff_private.ff360_reference_sync_status(t,true,14,15,12,12,0,t,t,'success')<>'pending_revision' THEN RAISE EXCEPTION 'pending revision hidden';END IF;h:=h+1;
 IF ff_private.ff360_reference_sync_status(t,true,14,14,12,11,0,t,t,'success')<>'inconsistent' OR ff_private.ff360_reference_sync_status(t,true,14,14,12,12,1,t,t,'success')<>'inconsistent' THEN RAISE EXCEPTION 'local count/revision mismatch hidden';END IF;h:=h+1;
 IF ff_private.ff360_reference_sync_status(t,true,14,14,12,12,0,t,t,'failed')<>'failed' OR ff_private.ff360_reference_sync_status(t,true,14,14,12,12,0,t,t,'expired')<>'failed' THEN RAISE EXCEPTION 'failed worker hidden';END IF;h:=h+1;
 IF ff_private.ff360_reference_sync_status(t,false,14,14,12,12,0,t,t,'success')<>'inactive' THEN RAISE EXCEPTION 'inactive cron reported healthy';END IF;h:=h+1;
 IF ff_private.ff360_reference_sync_status(t,true,14,14,12,12,0,t-interval '16 minutes',t,'success')<>'stale' OR ff_private.ff360_reference_sync_status(t,true,14,14,12,12,0,t,t-interval '16 minutes','success')<>'stale' THEN RAISE EXCEPTION 'stale evidence hidden';END IF;h:=h+1;
 IF ff_private.ff360_reference_sync_status(t,true,14,14,12,12,0,t+interval '2 minutes',t,'success')<>'unavailable' OR ff_private.ff360_reference_sync_status(t,true,14,14,12,12,0,NULL,t,'success')<>'unavailable' THEN RAISE EXCEPTION 'future or absent evidence accepted';END IF;h:=h+1;
 IF ff_private.ff360_reference_sync_status(t,true,14,14,12,12,0,t,t,'queued')<>'refreshing' OR ff_private.ff360_reference_sync_status(t,true,14,14,12,12,0,t,t,'claimed')<>'refreshing' THEN RAISE EXCEPTION 'in-flight attempt not distinguished';END IF;h:=h+1;
 IF ff_private.ff360_reference_sync_status(t,true,14,14,12,12,0,t,t,'none')<>'unavailable' OR ff_private.ff360_reference_sync_status(t,true,NULL,14,12,12,0,t,t,'success')<>'unavailable' OR ff_private.ff360_reference_sync_status(t,true,14,14,12,12,13,t,t,'success')<>'unavailable' THEN RAISE EXCEPTION 'missing or invalid data accepted';END IF;h:=h+1;
 IF ff_private.ff360_reference_sync_health(NULL) IS NOT NULL OR ff_private.ff360_reference_sync_health(gen_random_uuid()) IS NOT NULL OR ff_private.ff360_center_auxiliary(NULL) IS NOT NULL THEN RAISE EXCEPTION 'unbound or branch-scoped health disclosed';END IF;h:=h+1;
 IF EXISTS(SELECT 1 FROM unnest(ARRAY['anon','authenticated','service_role']) r WHERE has_function_privilege(r,'ff_private.ff360_reference_sync_health(uuid)','EXECUTE') OR has_function_privilege(r,'ff_private.ff360_reference_sync_status(timestamptz,boolean,bigint,bigint,bigint,bigint,bigint,timestamptz,timestamptz,text)','EXECUTE')) THEN RAISE EXCEPTION 'unexpected client grant';END IF;h:=h+1;
 IF h<>11 THEN RAISE EXCEPTION 'QA count mismatch';END IF;
END $qa$;

