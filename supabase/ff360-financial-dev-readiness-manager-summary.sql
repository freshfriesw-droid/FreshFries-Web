-- Manager-scoped readiness only. No amounts, personal IDs, or new API grants.
BEGIN;
CREATE FUNCTION ff_private.ff360_financial_dev_status(p_branch uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SET search_path TO ''
AS $fn$
DECLARE result jsonb; gate_state boolean;
BEGIN
 IF NOT ff_private.ff360_manager_context(p_branch) THEN RETURN NULL;END IF;
 SELECT enabled INTO gate_state FROM ff_private.ff360_financial_dev_gate WHERE singleton;
 IF gate_state IS NULL THEN RETURN NULL;END IF;
 WITH scoped AS MATERIALIZED (SELECT id FROM public.ff_branches WHERE ff_private.ff360_is_operating_branch(id) AND (p_branch IS NULL OR id=p_branch)),
 desks AS MATERIALIZED (
 SELECT d.code,EXISTS(SELECT 1 FROM public.ff_luxe_cashier_staff_desks a JOIN public.ff_profiles p ON p.user_id=a.user_id WHERE a.desk_code=d.code AND p.active AND p.role='cashier') assigned
 FROM public.ff_luxe_cashier_desks d JOIN scoped b ON b.id=d.branch_id WHERE d.active
 ), drafts AS MATERIALIZED (SELECT d.channel FROM ff_private.ff360_pos_drafts d JOIN scoped b ON b.id=d.branch_id),
 shifts AS MATERIALIZED (SELECT s.state FROM ff_private.ff360_cashbox_shifts s JOIN scoped b ON b.id=s.branch_id)
 SELECT jsonb_build_object('schema_version',1,'mode','development_only','scope','operating_branches_only','branch_id',p_branch,'as_of',statement_timestamp(),
 'gate_enabled',gate_state,'commercial_activation',false,
 'desks',(SELECT count(*) FROM desks),'assigned_desks',(SELECT count(*) FROM desks WHERE assigned),
 'drafts',(SELECT count(*) FROM drafts),'local_drafts',(SELECT count(*) FROM drafts WHERE channel='local'),'delivery_drafts',(SELECT count(*) FROM drafts WHERE channel='delivery'),'reservation_drafts',(SELECT count(*) FROM drafts WHERE channel='reservation'),
 'opening_proposals',(SELECT count(*) FROM ff_private.ff360_cashbox_opening_drafts x JOIN scoped b ON b.id=x.branch_id),
 'shifts',(SELECT count(*) FROM shifts),'open_shifts',(SELECT count(*) FROM shifts WHERE state='open'),'closed_shifts',(SELECT count(*) FROM shifts WHERE state='closed'),
 'invoices',(SELECT count(*) FROM ff_private.ff360_pos_invoices x JOIN scoped b ON b.id=x.branch_id),
 'collections',(SELECT count(*) FROM ff_private.ff360_pos_collections x JOIN scoped b ON b.id=x.branch_id),
 'refunds',(SELECT count(*) FROM ff_private.ff360_pos_refunds x JOIN scoped b ON b.id=x.branch_id),
 'closings',(SELECT count(*) FROM ff_private.ff360_cashbox_closings x JOIN scoped b ON b.id=x.branch_id))
 INTO result;
 RETURN result;
END $fn$;
REVOKE ALL ON FUNCTION ff_private.ff360_financial_dev_status(uuid) FROM PUBLIC,anon,authenticated,service_role;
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
 return jsonb_build_object('audit',jsonb_build_object('source','ff_audit_log','timezone','Asia/Aden','scope','operating_branches_only','start',today-6,'end',today,'days',audit_rows),'menu_sync',sync_state,'invoice_reference_review',invoice_summary,'financial_development',ff_private.ff360_financial_dev_status(p_branch));
end $function$
;
DO $qa$
DECLARE m uuid;ms uuid;c uuid;cs uuid;b uuid;q jsonb;a jsonb;
BEGIN
 SELECT p.user_id,se.id INTO m,ms FROM public.ff_profiles p JOIN auth.sessions se ON se.user_id=p.user_id WHERE p.role='manager' AND p.active AND (se.not_after IS NULL OR se.not_after>now()) ORDER BY se.created_at DESC LIMIT 1;
 SELECT p.user_id,se.id INTO c,cs FROM public.ff_profiles p JOIN auth.sessions se ON se.user_id=p.user_id WHERE p.role='customer_service' AND p.active AND (se.not_after IS NULL OR se.not_after>now()) ORDER BY se.created_at DESC LIMIT 1;
 SELECT id INTO STRICT b FROM public.ff_branches WHERE code='khamseen' AND active;
 IF m IS NULL OR c IS NULL THEN RAISE EXCEPTION 'session fixture unavailable';END IF;
 IF ff_private.ff360_financial_dev_status(NULL) IS NOT NULL THEN RAISE EXCEPTION 'anonymous summary permitted';END IF;
 PERFORM set_config('request.jwt.claim.sub',m::text,true);PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',m,'session_id',ms,'role','authenticated')::text,true);
 a:=ff_private.ff360_financial_dev_status(NULL);
 IF a->>'mode' IS DISTINCT FROM 'development_only' OR a->>'gate_enabled' IS DISTINCT FROM 'false' OR a->>'commercial_activation' IS DISTINCT FROM 'false' OR a->>'desks' IS DISTINCT FROM '4' OR a->>'assigned_desks' IS DISTINCT FROM '3' OR a->>'invoices' IS DISTINCT FROM '0' OR a->'branch_id' IS DISTINCT FROM 'null'::jsonb THEN RAISE EXCEPTION 'global financial readiness mismatch';END IF;
 q:=public.ff80_dashboard_metrics(NULL);
 IF q->'ff360_center'->'financial_development' IS DISTINCT FROM a THEN RAISE EXCEPTION 'existing A08 route mismatch';END IF;
 a:=public.ff80_dashboard_metrics(b)->'ff360_center'->'financial_development';
 IF a->>'branch_id' IS DISTINCT FROM b::text OR a->>'desks' IS DISTINCT FROM '1' OR a->>'assigned_desks' IS DISTINCT FROM '0' THEN RAISE EXCEPTION 'branch status mismatch';END IF;
 IF ff_private.ff360_financial_dev_status(gen_random_uuid()) IS NOT NULL THEN RAISE EXCEPTION 'unknown branch permitted';END IF;
 PERFORM set_config('request.jwt.claim.sub',c::text,true);PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',c,'session_id',cs,'role','authenticated')::text,true);
 IF ff_private.ff360_financial_dev_status(NULL) IS NOT NULL OR public.ff80_dashboard_metrics(NULL) ? 'ff360_center' THEN RAISE EXCEPTION 'nonmanager summary leak';END IF;
END $qa$;
COMMIT;
