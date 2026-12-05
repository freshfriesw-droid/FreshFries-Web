-- Extend existing manager-only center; expose bounded aggregate counts, not raw offer details.
DO $guard$
BEGIN
 IF md5(pg_get_functiondef('ff_private.ff360_center_auxiliary(uuid)'::regprocedure))<>'c1435c526514945d9adeee5144831f40'
 OR to_regprocedure('ff_private.ff360_offer_review_summary(jsonb,integer)') IS NOT NULL
 OR to_regprocedure('ff_private.ff360_offer_review(jsonb,timestamptz)') IS NULL
 THEN RAISE EXCEPTION 'Unexpected offer summary baseline';END IF;
END $guard$;
CREATE FUNCTION ff_private.ff360_offer_review_summary(p jsonb,p_count integer)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY INVOKER SET search_path TO ''
AS $summary$
DECLARE n integer; r integer; b integer; st text;
BEGIN
 IF current_user<>'postgres' THEN RAISE EXCEPTION 'administrative projection only' USING ERRCODE='42501';END IF;
 IF jsonb_typeof(p) IS DISTINCT FROM 'object' OR p->'schema_version' IS DISTINCT FROM '1'::jsonb OR p_count IS NULL OR p_count<0 THEN RETURN NULL;END IF;
 IF EXISTS(SELECT 1 FROM unnest(ARRAY['total','ready_for_mapping','blocked']) k WHERE jsonb_typeof(p->k) IS DISTINCT FROM 'number' OR (p->>k) !~ '^[0-9]{1,6}$') THEN RETURN NULL;END IF;
 n:=(p->>'total')::integer;r:=(p->>'ready_for_mapping')::integer;b:=(p->>'blocked')::integer;st:=p->>'status';
 IF n<>p_count OR n<>r+b THEN RETURN NULL;END IF;
 IF st='empty' AND n=0 THEN NULL;
 ELSIF st='review_required' AND n BETWEEN 1 AND 100 THEN NULL;
 ELSIF st='invalid_count' AND n>100 AND r=0 AND b=n THEN NULL;
 ELSE RETURN NULL;END IF;
 RETURN jsonb_build_object('schema_version',1,'scope','global_manager_only','mode','mapping_review_only','status',st,'total',n,'ready_for_mapping',r,'blocked',b);
END $summary$;
REVOKE ALL ON FUNCTION ff_private.ff360_offer_review_summary(jsonb,integer) FROM PUBLIC,anon,authenticated,service_role;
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
 'unmapped_offers',s.unmapped_offers,'offer_review',CASE WHEN p_branch IS NULL THEN ff_private.ff360_offer_review_summary(s.offer_review,s.unmapped_offers) ELSE NULL END,'job_active',exists(select 1 from cron.job j where j.jobname='ff360_menu_sync_v1' and j.active))
 into sync_state from ff_private.ff360_menu_sync_state s where s.singleton;
 if p_branch is not null or (sync_state->>'status') not in ('healthy','needs_mapping') then sync_state:=sync_state-'offer_review';end if;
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
end $function$;
DO $verify$
BEGIN
 IF (SELECT proacl::text FROM pg_proc WHERE oid='ff_private.ff360_center_auxiliary(uuid)'::regprocedure)<>'{postgres=X/postgres}'
 OR (SELECT proacl::text FROM pg_proc WHERE oid='ff_private.ff360_offer_review_summary(jsonb,integer)'::regprocedure)<>'{postgres=X/postgres}'
 THEN RAISE EXCEPTION 'ACL changed';END IF;
END $verify$;
