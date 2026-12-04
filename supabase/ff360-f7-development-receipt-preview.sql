-- Applied migration 20261204091600
-- F7/F11, decision 46: bounded manager-only development receipt snapshots via existing A08.
-- Read only; omit customer/employee identities, notes and external references.
CREATE FUNCTION ff_private.ff360_pos_receipt_amounts(p_lines jsonb,p_subtotal numeric,p_fee numeric,p_payments jsonb)
RETURNS jsonb LANGUAGE plpgsql IMMUTABLE SET search_path TO '' AS $fn$
DECLARE pay_row jsonb;method_key text;c numeric;r numeric;collected numeric:=0;refunded numeric:=0;methods jsonb:='{}';lines jsonb;
BEGIN
 IF NOT ff_private.ff360_pos_snapshot_amount_valid(p_lines,p_subtotal,p_fee) OR jsonb_typeof(p_payments) IS DISTINCT FROM 'object' THEN RETURN NULL;END IF;
 IF (SELECT count(*) FROM jsonb_object_keys(p_payments))<>3 THEN RETURN NULL;END IF;
 IF EXISTS(SELECT 1 FROM jsonb_array_elements(p_lines) x WHERE length(x->>'name')>300 OR x->>'name' ~ '[[:cntrl:]]') THEN RETURN NULL;END IF;
 FOREACH method_key IN ARRAY ARRAY['cash','wallet','bank'] LOOP
  pay_row:=p_payments->method_key;
  IF jsonb_typeof(pay_row) IS DISTINCT FROM 'object' OR jsonb_typeof(pay_row->'collected') IS DISTINCT FROM 'number' OR jsonb_typeof(pay_row->'refunded') IS DISTINCT FROM 'number' THEN RETURN NULL;END IF;
  c:=(pay_row->>'collected')::numeric;r:=(pay_row->>'refunded')::numeric;
  IF c<0 OR r<0 OR r>c OR c<>round(c,2) OR r<>round(r,2) THEN RETURN NULL;END IF;
  collected:=collected+c;refunded:=refunded+r;
  methods:=methods||jsonb_build_object(method_key,jsonb_build_object('collected',trim_scale(c)::text,'refunded',trim_scale(r)::text));
 END LOOP;
 IF collected>p_subtotal+p_fee THEN RETURN NULL;END IF;
 SELECT jsonb_agg(jsonb_build_object('name',x->>'name','quantity',(x->>'quantity')::integer,'unit_price',trim_scale((x->>'unit_price')::numeric)::text,'line_total',trim_scale((x->>'line_total')::numeric)::text) ORDER BY n) INTO lines FROM jsonb_array_elements(p_lines) WITH ORDINALITY e(x,n);
 RETURN jsonb_build_object('lines',lines,'items_subtotal',trim_scale(p_subtotal)::text,'delivery_fee',trim_scale(p_fee)::text,'total',trim_scale(p_subtotal+p_fee)::text,'collected',trim_scale(collected)::text,'refunded',trim_scale(refunded)::text,'net_collected',trim_scale(collected-refunded)::text,'uncollected_before_refunds',trim_scale(p_subtotal+p_fee-collected)::text,'methods',methods);
END $fn$;
REVOKE ALL ON FUNCTION ff_private.ff360_pos_receipt_amounts(jsonb,numeric,numeric,jsonb) FROM PUBLIC,anon,authenticated,service_role;
CREATE FUNCTION ff_private.ff360_pos_recent_receipts(p_branch uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SET search_path TO '' AS $fn$
DECLARE day date:=public.ff_business_date(statement_timestamp());i record;pay jsonb;payload jsonb;items jsonb:='[]';total_count bigint;bad boolean:=false;
BEGIN
 IF NOT ff_private.ff360_manager_context(p_branch) THEN RETURN NULL;END IF;
 SELECT count(*) INTO total_count FROM ff_private.ff360_pos_invoices x JOIN public.ff_branches b ON b.id=x.branch_id AND ff_private.ff360_is_operating_branch(b.id) WHERE x.business_date=day AND (p_branch IS NULL OR x.branch_id=p_branch);
 FOR i IN SELECT x.*,b.code AS branch_code FROM ff_private.ff360_pos_invoices x JOIN public.ff_branches b ON b.id=x.branch_id AND ff_private.ff360_is_operating_branch(b.id) WHERE x.business_date=day AND (p_branch IS NULL OR x.branch_id=p_branch) ORDER BY x.issued_at DESC,x.id DESC LIMIT 5 LOOP
  IF i.environment<>'development' OR i.technical_number IS DISTINCT FROM 'DEV-'||i.id::text OR NOT isfinite(i.issued_at) OR i.issued_at>statement_timestamp() OR i.total IS DISTINCT FROM i.items_subtotal+i.delivery_fee OR EXISTS(SELECT 1 FROM ff_private.ff360_pos_collections c WHERE c.invoice_id=i.id AND (c.branch_id<>i.branch_id OR c.environment<>'development' OR c.amount::text IN ('NaN','Infinity','-Infinity') OR c.amount<=0 OR c.method NOT IN ('cash','wallet','bank'))) OR EXISTS(SELECT 1 FROM ff_private.ff360_pos_refunds r LEFT JOIN ff_private.ff360_pos_collections c ON c.id=r.collection_id WHERE (r.invoice_id=i.id OR c.invoice_id=i.id) AND (r.invoice_id IS DISTINCT FROM i.id OR c.invoice_id IS DISTINCT FROM i.id OR r.branch_id IS DISTINCT FROM i.branch_id OR r.method IS DISTINCT FROM c.method OR r.environment<>'development' OR r.amount::text IN ('NaN','Infinity','-Infinity') OR r.amount<=0)) OR EXISTS(SELECT 1 FROM ff_private.ff360_pos_collections c WHERE c.invoice_id=i.id AND coalesce((SELECT sum(r.amount) FROM ff_private.ff360_pos_refunds r WHERE r.collection_id=c.id),0)>c.amount) THEN bad:=true;EXIT;END IF;
  SELECT jsonb_object_agg(m,jsonb_build_object('collected',coalesce((SELECT sum(c.amount) FROM ff_private.ff360_pos_collections c WHERE c.invoice_id=i.id AND c.method=m),0),'refunded',coalesce((SELECT sum(r.amount) FROM ff_private.ff360_pos_refunds r WHERE r.invoice_id=i.id AND r.method=m),0))) INTO pay FROM unnest(ARRAY['cash','wallet','bank']) m;
  payload:=ff_private.ff360_pos_receipt_amounts(i.lines,i.items_subtotal,i.delivery_fee,pay);
  IF payload IS NULL THEN bad:=true;EXIT;END IF;
  items:=items||jsonb_build_array(payload||jsonb_build_object('technical_number',i.technical_number,'branch_id',i.branch_id,'branch_code',i.branch_code,'channel',i.channel,'issued_at',i.issued_at));
 END LOOP;
 RETURN jsonb_build_object('schema_version',1,'source','ff360_pos_recent_receipts','mode','development_receipt_preview_only','branch_id',p_branch,'business_day',day,'as_of',statement_timestamp(),'commercial_activation',false,'limit',5,'total_count',total_count,'status',CASE WHEN bad THEN 'review_required' WHEN total_count=0 THEN 'no_receipts' ELSE 'available' END,'receipts',CASE WHEN bad THEN '[]'::jsonb ELSE items END);
END $fn$;
REVOKE ALL ON FUNCTION ff_private.ff360_pos_recent_receipts(uuid) FROM PUBLIC,anon,authenticated,service_role;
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
;
DO $qa$
DECLARE j jsonb:='[{"name":"QA item","quantity":2,"unit_price":12.25,"line_total":24.50,"notes":"PRIVATE-QA"}]';p jsonb:='{"cash":{"collected":10,"refunded":2},"wallet":{"collected":5.25,"refunded":0.25},"bank":{"collected":0,"refunded":0}}';r jsonb;h int:=0;
BEGIN
 r:=ff_private.ff360_pos_receipt_amounts(j,24.50,3,p);
 IF r IS NULL OR (r->>'total')::numeric<>27.50 OR (r->>'collected')::numeric<>15.25 OR (r->>'refunded')::numeric<>2.25 OR (r->>'net_collected')::numeric<>13 OR (r->>'uncollected_before_refunds')::numeric<>12.25 THEN RAISE EXCEPTION 'receipt amount mismatch';END IF;h:=h+1;
 IF r::text LIKE '%PRIVATE-QA%' OR r->'lines'->0?'notes' OR (r->'lines'->0->>'line_total')::numeric<>24.50 THEN RAISE EXCEPTION 'receipt field redaction failed';END IF;h:=h+1;
 IF ff_private.ff360_pos_receipt_amounts(j,24.51,3,p) IS NOT NULL THEN RAISE EXCEPTION 'invalid invoice snapshot accepted';END IF;h:=h+1;
 IF ff_private.ff360_pos_receipt_amounts(j,24.50,3,jsonb_set(p,'{cash,collected}','40')) IS NOT NULL THEN RAISE EXCEPTION 'excess collection accepted';END IF;h:=h+1;
 IF ff_private.ff360_pos_receipt_amounts(j,24.50,3,jsonb_set(p,'{cash,refunded}','11')) IS NOT NULL THEN RAISE EXCEPTION 'excess refund accepted';END IF;h:=h+1;
 IF ff_private.ff360_pos_receipt_amounts(j,24.50,3,p-'bank') IS NOT NULL OR ff_private.ff360_pos_receipt_amounts(j,24.50,3,p||'{"other":{}}') IS NOT NULL THEN RAISE EXCEPTION 'payment method partition invalid';END IF;h:=h+1;
 IF ff_private.ff360_pos_receipt_amounts(j,24.50,3,jsonb_set(p,'{wallet,collected}','"NaN"')) IS NOT NULL OR ff_private.ff360_pos_receipt_amounts(j,24.50,3,jsonb_set(p,'{wallet,refunded}','0.001')) IS NOT NULL THEN RAISE EXCEPTION 'invalid payment value accepted';END IF;h:=h+1;
 IF ff_private.ff360_pos_recent_receipts(NULL) IS NOT NULL OR ff_private.ff360_pos_recent_receipts(gen_random_uuid()) IS NOT NULL THEN RAISE EXCEPTION 'unbound receipt disclosure';END IF;h:=h+1;
 IF EXISTS(SELECT 1 FROM unnest(ARRAY['anon','authenticated','service_role']) x WHERE has_function_privilege(x,'ff_private.ff360_pos_recent_receipts(uuid)','EXECUTE') OR has_function_privilege(x,'ff_private.ff360_pos_receipt_amounts(jsonb,numeric,numeric,jsonb)','EXECUTE')) THEN RAISE EXCEPTION 'client grant';END IF;h:=h+1;
 IF EXISTS(SELECT 1 FROM ff_private.ff360_pos_invoices) OR EXISTS(SELECT 1 FROM ff_private.ff360_pos_collections) OR EXISTS(SELECT 1 FROM ff_private.ff360_pos_refunds) THEN RAISE EXCEPTION 'unexpected transaction writes';END IF;h:=h+1;
 IF h<>10 THEN RAISE EXCEPTION 'QA count mismatch';END IF;
END $qa$;

