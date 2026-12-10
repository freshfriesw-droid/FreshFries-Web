-- F11 D129/D159: preserve existing report scope, reject invalid sessions, and deduplicate same-day comparison.
BEGIN;
DO $guard$ BEGIN
 IF md5(pg_get_functiondef('public.ff_customer_views_manager(integer)'::regprocedure)) IS DISTINCT FROM '53de3bfc5275d1dfc20e9968778f7bb2' THEN RAISE EXCEPTION 'unexpected ff_customer_views_manager baseline'; END IF;
 IF md5(pg_get_functiondef('public.ff_f01_daily_summary(date,date,uuid)'::regprocedure)) IS DISTINCT FROM '3ad4279e4de6b2ede42cfdb9db8f0877' THEN RAISE EXCEPTION 'unexpected ff_f01_daily_summary baseline'; END IF;
 IF md5(pg_get_functiondef('public.ff_luxe_rating_summary_period(date,date,uuid)'::regprocedure)) IS DISTINCT FROM '45303478cede7b02542d21ca35244d87' THEN RAISE EXCEPTION 'unexpected ff_luxe_rating_summary_period baseline'; END IF;
 IF md5(pg_get_functiondef('public.ff_luxe_settlement_period(date,date,uuid)'::regprocedure)) IS DISTINCT FROM 'd5e7257d7ef2440b440fc32048a9a6c8' THEN RAISE EXCEPTION 'unexpected ff_luxe_settlement_period baseline'; END IF;
 IF md5(pg_get_functiondef('public.ff27_quality(date,date,uuid)'::regprocedure)) IS DISTINCT FROM 'ef236068b3a76650f90df618dba1bd75' THEN RAISE EXCEPTION 'unexpected ff27_quality baseline'; END IF;
 IF md5(pg_get_functiondef('public.ff51_order_archive(date,date,uuid,text,integer,integer)'::regprocedure)) IS DISTINCT FROM 'bbe83af6ad57ccd9f32c2b5b73a58d12' THEN RAISE EXCEPTION 'unexpected ff51_order_archive baseline'; END IF;
END $guard$;
CREATE OR REPLACE FUNCTION public.ff_customer_views_manager(p_limit integer DEFAULT 100)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
 IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION 'جلسة غير صالحة' USING ERRCODE='42501'; END IF;
 if not public.ff_is_manager() then raise exception 'السجل للمدير فقط' using errcode='42501'; end if;
 return coalesce((select jsonb_agg(to_jsonb(x) order by x.created_at desc)
 from (select a.id,a.created_at,a.action,a.actor_role,p.display_name as actor_name,
     a.phone,a.branch_id,a.details
    from public.ff_customer_views a left join public.ff_profiles p on p.user_id=a.actor_id
    order by a.created_at desc limit least(greatest(coalesce(p_limit,100),1),300)) x),'[]'::jsonb);
end $function$
;

CREATE OR REPLACE FUNCTION public.ff_f01_daily_summary(p_date date DEFAULT NULL::date, p_compare_date date DEFAULT NULL::date, p_branch uuid DEFAULT NULL::uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_role text; v_date date:=coalesce(p_date,public.ff_business_date(now()));
  v_compare date:=coalesce(p_compare_date,v_date - 1);
  v_items jsonb;
BEGIN
 IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION 'جلسة غير صالحة' USING ERRCODE='42501'; END IF;
  SELECT role INTO v_role FROM public.ff_profiles WHERE user_id=auth.uid() AND active=true;
  IF v_role IS NULL OR v_role NOT IN ('manager','customer_service','supervisor')
    OR NOT public.ff38_permission_allowed(auth.uid(),'view_reports')
  THEN RAISE EXCEPTION 'ليس لديك صلاحية الاطلاع على إحصائيات اليوم' USING ERRCODE='42501';
  END IF;
  IF v_date < date '2020-01-01' OR v_date>public.ff_business_date(now())
    OR v_compare < date '2020-01-01' OR v_compare>public.ff_business_date(now())
  THEN RAISE EXCEPTION 'تاريخ المقارنة غير صالح' USING ERRCODE='22023'; END IF;
  IF p_branch IS NOT NULL AND NOT EXISTS(
    SELECT 1 FROM public.ff_branches b WHERE b.id=p_branch AND b.active
      AND (v_role IN ('manager','customer_service') OR EXISTS (
        SELECT 1 FROM public.ff_user_branches ub
        WHERE ub.user_id=auth.uid() AND ub.branch_id=p_branch))
  ) THEN RAISE EXCEPTION 'الفرع غير مصرح به' USING ERRCODE='42501'; END IF;
  WITH days AS (SELECT v_date AS day UNION SELECT v_compare),
  counts AS (
    SELECT d.day, count(o.id)::integer AS orders,
     count(o.id) FILTER (WHERE o.status='delivered')::integer AS delivered,
     count(o.id) FILTER (WHERE o.status IN ('cancelled','canceled'))::integer AS cancelled,
     count(o.id) FILTER (WHERE o.closed_hours_flag)::integer AS anomalies,
     coalesce(sum(o.total) FILTER (
       WHERE o.id IS NOT NULL AND o.status NOT IN ('cancelled','canceled')),0)::numeric AS value
    FROM days d
    LEFT JOIN public.ff_orders o ON o.business_date=d.day
      AND o.order_type='delivery'
      AND (p_branch IS NULL OR o.branch_id=p_branch)
      AND (v_role IN ('manager','customer_service') OR EXISTS (
        SELECT 1 FROM public.ff_user_branches ub
        WHERE ub.user_id=auth.uid() AND ub.branch_id=o.branch_id))
    GROUP BY d.day
  )
  SELECT coalesce(jsonb_agg(jsonb_build_object('day',day,'orders',orders,
   'delivered',delivered,'cancelled',cancelled,'anomalies',anomalies,
   'value',value) ORDER BY day DESC),'[]'::jsonb)
  INTO v_items FROM counts;
  RETURN jsonb_build_object('business_date',v_date,'comparison_date',v_compare,
    'timezone','Asia/Aden','opens','08:00','closes','02:00','days',v_items);
END $function$
;

CREATE OR REPLACE FUNCTION public.ff_luxe_rating_summary_period(p_from date DEFAULT NULL::date, p_to date DEFAULT NULL::date, p_branch uuid DEFAULT NULL::uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_role text; d_from date:=coalesce(p_from,public.ff_business_date(now()));d_to date:=coalesce(p_to,public.ff_business_date(now()));v_driver uuid;answer jsonb;
BEGIN
 IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION 'جلسة غير صالحة' USING ERRCODE='42501'; END IF;
 SELECT p.role INTO v_role FROM public.ff_profiles p WHERE p.user_id=auth.uid() AND p.active;
 IF v_role IS NULL OR v_role NOT IN ('manager','supervisor','driver') OR EXISTS(SELECT FROM public.ff38_staff_permission_overrides WHERE user_id=auth.uid() AND permission_key='view_reports' AND NOT allowed) OR EXISTS(SELECT FROM ff_private.a10_report_section_grants WHERE user_id=auth.uid() AND section='ratings' AND NOT allowed) THEN RAISE EXCEPTION 'غير مصرح بتقرير التقييمات' USING ERRCODE='42501';END IF;
 IF d_from>d_to OR d_from<date '2020-01-01' OR d_to>public.ff_business_date(now()) OR d_to-d_from>366 THEN RAISE EXCEPTION 'نطاق التقييمات غير صحيح';END IF;
 IF p_branch IS NOT NULL AND NOT ff_private.a10_branch_visible(v_role,p_branch) THEN RAISE EXCEPTION 'الفرع غير مصرح' USING ERRCODE='42501';END IF;
 IF v_role='driver' THEN SELECT l.driver_id INTO v_driver FROM public.ff38_driver_links l JOIN public.ff_drivers d ON d.id=l.driver_id AND d.active WHERE l.user_id=auth.uid();END IF;
 SELECT coalesce(jsonb_agg(to_jsonb(q) ORDER BY q.average DESC,q.name),'[]') INTO answer FROM(SELECT d.id driver_id,d.name,count(*)::int count,round(avg(x.stars),2) average FROM public.ff51_driver_ratings x JOIN public.ff_orders o ON o.id=x.order_id JOIN public.ff_drivers d ON d.id=x.driver_id WHERE public.ff_business_date(x.rated_at) BETWEEN d_from AND d_to AND (p_branch IS NULL OR o.branch_id=p_branch) AND (v_role='driver' AND x.driver_id=v_driver OR v_role<>'driver' AND ff_private.a10_branch_visible(v_role,o.branch_id)) GROUP BY d.id,d.name)q;
 RETURN answer;
END $function$
;

CREATE OR REPLACE FUNCTION public.ff_luxe_settlement_period(p_from date, p_to date, p_branch uuid DEFAULT NULL::uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare answer jsonb;
begin
 IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION 'جلسة غير صالحة' USING ERRCODE='42501'; END IF;
 if auth.uid() is null or not exists(select 1 from public.ff_profiles p
   where p.user_id=auth.uid() and p.role='manager' and p.active)
 then raise exception 'التقرير للمدير العام فقط' using errcode='42501'; end if;
 if p_from is null or p_to is null or p_from>p_to
   or p_from<date '2020-01-01' or p_to>public.ff_business_date(now())
   or p_to-p_from>366 then raise exception 'الفترة غير صالحة أو أطول من سنة';end if;
 if p_branch is not null and not exists(select 1 from public.ff_branches b where b.id=p_branch)
 then raise exception 'الفرع غير موجود';end if;
 with delivered as (
  select o.business_date as report_date,o.branch_id,
    count(*)::integer as n,
    coalesce(sum(o.total+coalesce(a.additions,0)),0)::numeric as gross
  from public.ff_orders o
  join public.ff38_delivery_tasks t on t.order_id=o.id
  left join lateral(select coalesce(sum(x.amount),0) as additions from public.ff38_order_additions x
   where x.order_id=o.id and x.status='invoiced') a on true
  where o.order_type='delivery' and o.status='delivered'
   and o.business_date between p_from and p_to
   
   and (p_branch is null or p_branch=o.branch_id)
  group by 1,2
 ), cash as (
  select s.settlement_date as report_date,s.branch_id,
     count(*)::integer as n,
     count(*) filter(where s.status='closed')::integer as closed_n,
     coalesce(sum(s.cash_due),0)::numeric as due,
     coalesce(sum(s.cash_received),0)::numeric as received
  from public.ff42_driver_settlements s
  where s.settlement_date between p_from and p_to
    and (p_branch is null or s.branch_id=p_branch)
  group by 1,2
 ), merged as (
  select coalesce(d.report_date,c.report_date) as report_date,
    coalesce(d.branch_id,c.branch_id) as branch_id,
    coalesce(d.n,0) as delivered_orders,
    coalesce(d.gross,0) as delivered_value,
    coalesce(c.n,0) as settlements,
    coalesce(c.closed_n,0) as closed_settlements,
    coalesce(c.due,0) as cash_due,
    coalesce(c.received,0) as cash_received
  from delivered d full join cash c
  on d.report_date=c.report_date and d.branch_id=c.branch_id
 )
 select jsonb_build_object('from',p_from,'to',p_to,'read_only',true,
    'rows',coalesce(jsonb_agg(jsonb_build_object(
      'day',m.report_date,'branch',b.name,'branch_id',m.branch_id,
      'delivered_orders',m.delivered_orders,'delivered_value',m.delivered_value,
      'settlements',m.settlements,'closed_settlements',m.closed_settlements,
      'cash_due',m.cash_due,'cash_received',m.cash_received,
      'difference',m.cash_due-m.cash_received
    ) order by m.report_date desc,b.name),'[]'::jsonb),
    'totals',jsonb_build_object(
      'delivered_orders',coalesce(sum(m.delivered_orders),0),
      'delivered_value',coalesce(sum(m.delivered_value),0),
      'settlements',coalesce(sum(m.settlements),0),
      'cash_due',coalesce(sum(m.cash_due),0),
      'cash_received',coalesce(sum(m.cash_received),0)
    ))
 into answer
 from merged m join public.ff_branches b on b.id=m.branch_id;
 return answer;
end;$function$
;

CREATE OR REPLACE FUNCTION public.ff27_quality(p_from date, p_to date, p_branch uuid DEFAULT NULL::uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_documents bigint;v_undocumented bigint;v_cash numeric;v_rated bigint;v_average numeric;v_low bigint;v_items jsonb;
BEGIN
 IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION 'جلسة غير صالحة' USING ERRCODE='42501'; END IF;
 IF NOT public.ff_is_manager() OR NOT public.ff38_permission_allowed(auth.uid(),'view_reports') THEN RAISE EXCEPTION 'هذا التقرير لمدير النظام المخول فقط' USING ERRCODE='42501'; END IF;
 IF p_from IS NULL OR p_to IS NULL OR p_from>p_to OR p_to-p_from>366 THEN RAISE EXCEPTION 'الفترة غير صالحة أو تتجاوز سنة'; END IF;
 IF p_branch IS NOT NULL AND NOT EXISTS(SELECT 1 FROM public.ff_branches WHERE id=p_branch) THEN RAISE EXCEPTION 'الفرع غير موجود'; END IF;
 SELECT count(*) FILTER (WHERE NULLIF(pg_catalog.btrim(COALESCE(r.invoice_ref,'')),'') IS NOT NULL),
 count(*) FILTER (WHERE NULLIF(pg_catalog.btrim(COALESCE(r.invoice_ref,'')),'') IS NULL)
 INTO v_documents,v_undocumented FROM public.ff49_cashier_receipts r JOIN public.ff_orders o ON o.id=r.order_id
 WHERE r.invoiced_at IS NOT NULL AND o.business_date BETWEEN p_from AND p_to
 AND (p_branch IS NULL OR o.branch_id=p_branch);
 SELECT COALESCE(SUM(s.cash_received),0) INTO v_cash FROM public.ff42_driver_settlements s
 WHERE s.status='closed' AND s.settlement_date BETWEEN p_from AND p_to AND (p_branch IS NULL OR s.branch_id=p_branch);
 SELECT count(*) FILTER (WHERE o.rating IS NOT NULL),pg_catalog.round(avg(o.rating::numeric),2),
 count(*) FILTER (WHERE o.rating IS NOT NULL AND o.rating<=2)
 INTO v_rated,v_average,v_low FROM public.ff_orders o
 WHERE o.business_date BETWEEN p_from AND p_to
 AND (p_branch IS NULL OR o.branch_id=p_branch) AND o.status='delivered';
 SELECT COALESCE(pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object('name',d.item_name,'qty',d.qty) ORDER BY d.qty DESC),'[]'::jsonb)
 INTO v_items FROM (
 SELECT i.item_name,SUM(i.quantity) qty FROM public.ff_order_items i JOIN public.ff_orders o ON o.id=i.order_id
 WHERE o.business_date BETWEEN p_from AND p_to
 AND (p_branch IS NULL OR o.branch_id=p_branch) AND o.status='delivered'
 GROUP BY i.item_name ORDER BY qty DESC LIMIT 50
 ) d;
 RETURN pg_catalog.jsonb_build_object('documented',v_documents,'undocumented',v_undocumented,
 'confirmed_cash',v_cash,'rated',v_rated,'average',v_average,'low',v_low,'items',v_items);
END;
$function$
;

CREATE OR REPLACE FUNCTION public.ff51_order_archive(p_from date, p_to date, p_branch uuid DEFAULT NULL::uuid, p_status text DEFAULT NULL::text, p_limit integer DEFAULT 60, p_offset integer DEFAULT 0)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
                                                           DECLARE v_role text;v_rows jsonb;v_total bigint;
                                                           BEGIN
 IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION 'جلسة غير صالحة' USING ERRCODE='42501'; END IF;
                                                            SELECT role INTO v_role FROM public.ff_profiles WHERE user_id=auth.uid() AND active=true;
                                                             IF v_role IS NULL OR v_role NOT IN ('manager','customer_service','cashier','supervisor') THEN
                                                               RAISE EXCEPTION 'غير مصرح بالأرشيف' USING ERRCODE='42501'; END IF;
                                                                
 IF v_role<>'manager' AND ((v_role IN ('customer_service','supervisor') AND NOT public.ff38_permission_allowed(auth.uid(),'view_reports'))
 OR EXISTS(SELECT 1 FROM public.ff38_staff_permission_overrides WHERE user_id=auth.uid() AND permission_key='view_reports' AND allowed=false)) THEN
 RAISE EXCEPTION 'صلاحية التقارير مسحوبة' USING ERRCODE='42501';END IF;
 IF p_from IS NULL OR p_to IS NULL OR p_to<p_from OR p_to-p_from>366 THEN
                                                                  RAISE EXCEPTION 'الفترة مطلوبة وبحد أقصى سنة'; END IF;
                                                                   IF p_status IS NOT NULL AND p_status NOT IN ('delivered','cancelled','sent','new') THEN
                                                                     RAISE EXCEPTION 'فلتر الحالة غير مدعوم'; END IF;
                                                                      SELECT count(*) INTO v_total FROM public.ff_orders o
                                                                       WHERE o.order_type='delivery'
                                                                        AND o.business_date BETWEEN p_from AND p_to
                                                                         
                                                                          AND (p_branch IS NULL OR o.branch_id=p_branch)
 AND (v_role<>'cashier' OR ff_private.a05_can_read_order(o.id))
 
                                                                           AND (p_status IS NULL OR o.status=p_status)
                                                                            AND (v_role IN ('manager','customer_service') OR EXISTS(
                                                                              SELECT 1 FROM public.ff_user_branches ub WHERE ub.user_id=auth.uid() AND ub.branch_id=o.branch_id));
                                                                               SELECT coalesce(jsonb_agg(jsonb_build_object(
                                                                                 'id',o.id,'number',o.order_number,'branch_id',o.branch_id,'phone',o.phone_snapshot,
                                                                                   'customer_name',coalesce(d.customer_name,''),'channel',coalesce(d.channel,'phone'),
                                                                                     'address',coalesce(d.full_address,o.area_snapshot),'status',o.status,
                                                                                       'created_at',o.created_at,'notes',o.notes,'items_total',o.items_total,
                                                                                         'delivery_fee',o.delivery_fee,'total',o.total,'driver_name',dr.name,
                                                                                           'cashier_stage',t.cashier_stage,'driver_phase',t.phase,
                                                                                             'items',(SELECT coalesce(jsonb_agg(jsonb_build_object('name',it.item_name,'qty',it.quantity,'price',it.unit_price,'item_notes',it.item_notes)),'[]'::jsonb)
                                                                                                        FROM public.ff_order_items it WHERE it.order_id=o.id),
                                                                                                          'events',(SELECT coalesce(jsonb_agg(to_jsonb(ev)),'[]'::jsonb)
                                                                                                                     FROM (SELECT * FROM public.ff_order_events e WHERE e.order_id=o.id LIMIT 100) ev),
                                                                                                                       'changes',(SELECT coalesce(jsonb_agg(jsonb_build_object('status',c.status,'old_items',c.old_items,
                                                                                                                             'new_items',c.new_items,'reason',c.reason,'requested_at',c.requested_at,'external_invoice_ref',c.external_invoice_ref)
                                                                                                                                   ORDER BY c.requested_at),'[]'::jsonb)
                                                                                                                                         FROM public.ff50_order_changes c WHERE c.order_id=o.id),
                                                                                                                                           'addition_events',(SELECT coalesce(jsonb_agg(jsonb_build_object('action',al.action,'created_at',al.created_at,'actor_id',al.actor_id,'details',al.details) ORDER BY al.created_at,al.id),'[]'::jsonb)
 FROM public.ff_audit_log al JOIN public.ff38_order_additions ax ON ax.id::text=al.entity_id
 WHERE ax.order_id=o.id AND al.entity_type='order_addition_event'),
 'additions',(SELECT coalesce(jsonb_agg(jsonb_build_object('id',a.id,'status',a.status,'amount',a.amount,'created_at',a.created_at,'addition_notes',a.addition_notes,
 'invoice_ref',(SELECT invoice_ref FROM public.ff52_addition_pos pos WHERE pos.addition_id=a.id),
 'late_state',(SELECT state FROM public.ff52_late_addition_consent cs WHERE cs.addition_id=a.id),
 'items',(SELECT coalesce(jsonb_agg(jsonb_build_object('item_name',ai.item_name,'quantity',ai.quantity,'unit_price',ai.unit_price,'line_total',ai.line_total,'item_notes',ai.item_notes) ORDER BY ai.id),'[]'::jsonb) FROM public.ff38_order_addition_items ai WHERE ai.addition_id=a.id)) ORDER BY a.created_at,a.id),'[]'::jsonb)
                                                                                                                                                 FROM public.ff38_order_additions a WHERE a.order_id=o.id)
                                                                                                                                                  ) ORDER BY o.created_at DESC),'[]'::jsonb) INTO v_rows
                                                                                                                                                   FROM (SELECT * FROM public.ff_orders o
                                                                                                                                                    WHERE o.order_type='delivery'
                                                                                                                                                     AND o.business_date BETWEEN p_from AND p_to
                                                                                                                                                      
                                                                                                                                                       AND (p_branch IS NULL OR o.branch_id=p_branch)
 AND (v_role<>'cashier' OR ff_private.a05_can_read_order(o.id))
 
                                                                                                                                                        AND (p_status IS NULL OR o.status=p_status)
                                                                                                                                                         AND (v_role IN ('manager','customer_service') OR EXISTS(
                                                                                                                                                           SELECT 1 FROM public.ff_user_branches ub WHERE ub.user_id=auth.uid() AND ub.branch_id=o.branch_id))
                                                                                                                                                            ORDER BY created_at DESC LIMIT greatest(1,least(coalesce(p_limit,60),150)) OFFSET greatest(0,least(coalesce(p_offset,0),100000))) o
                                                                                                                                                             LEFT JOIN public.ff49_order_details d ON d.order_id=o.id
                                                                                                                                                              LEFT JOIN public.ff38_delivery_tasks t ON t.order_id=o.id
                                                                                                                                                               LEFT JOIN public.ff_drivers dr ON dr.id=t.driver_id;
                                                                                                                                                                RETURN jsonb_build_object('total',v_total,'rows',v_rows,'offset',greatest(0,p_offset));
                                                                                                                                                                END $function$
;

COMMIT;
