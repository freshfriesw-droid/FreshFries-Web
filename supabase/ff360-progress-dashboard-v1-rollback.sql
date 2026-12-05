-- Restore only prior A08 auxiliary definition. Retain the private progress data and RLS for audit.
-- Apply only if current auxiliary still exactly equals this migration's version.
DO $guard$ BEGIN
 IF pg_get_functiondef('ff_private.ff360_center_auxiliary(uuid)'::regprocedure) IS DISTINCT FROM $after$CREATE OR REPLACE FUNCTION ff_private.ff360_center_auxiliary(p_branch uuid)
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
 return jsonb_build_object('audit',jsonb_build_object('source','ff_audit_log','timezone','Asia/Aden','scope','operating_branches_only','start',today-6,'end',today,'days',audit_rows),'menu_sync',sync_state,'reference_sync_health',ff_private.ff360_reference_sync_health(p_branch),'gl_period_review',ff_private.ff360_gl_recent_period_review(p_branch),'pos_receipt_review',ff_private.ff360_pos_recent_receipts(p_branch),'invoice_reference_review',invoice_summary,'financial_development',ff_private.ff360_financial_dev_status(p_branch),'institutional_development',ff_private.ff360_institutional_dev_status(p_branch),'development_progress',ff_private.ff360_progress_dashboard(p_branch));
end $function$
$after$ THEN RAISE EXCEPTION 'A08 source drift; review rollback'; END IF;
END $guard$;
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
 return jsonb_build_object('audit',jsonb_build_object('source','ff_audit_log','timezone','Asia/Aden','scope','operating_branches_only','start',today-6,'end',today,'days',audit_rows),'menu_sync',sync_state,'reference_sync_health',ff_private.ff360_reference_sync_health(p_branch),'gl_period_review',ff_private.ff360_gl_recent_period_review(p_branch),'pos_receipt_review',ff_private.ff360_pos_recent_receipts(p_branch),'invoice_reference_review',invoice_summary,'financial_development',ff_private.ff360_financial_dev_status(p_branch),'institutional_development',ff_private.ff360_institutional_dev_status(p_branch));
end $function$

