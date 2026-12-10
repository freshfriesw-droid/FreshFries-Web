-- F6/F7 D129/D159: retain existing customer/desk/driver boundaries and reject inactive sessions.
BEGIN;
DO $guard$ BEGIN
 IF md5(pg_get_functiondef('public.ff_luxe_cashier_cancel_alerts()'::regprocedure)) IS DISTINCT FROM '22599c60093f4a272466e3b6abf61a30' THEN RAISE EXCEPTION 'unexpected ff_luxe_cashier_cancel_alerts baseline'; END IF;
 IF md5(pg_get_functiondef('public.ff_luxe_driver_cancel_alerts()'::regprocedure)) IS DISTINCT FROM 'ddee93b4060f04595a6df0d9d03f51f2' THEN RAISE EXCEPTION 'unexpected ff_luxe_driver_cancel_alerts baseline'; END IF;
 IF md5(pg_get_functiondef('public.ff27_document_invoice(uuid,text,text)'::regprocedure)) IS DISTINCT FROM '4fc0b2158060fedb91b7fe01ac5a6cfd' THEN RAISE EXCEPTION 'unexpected ff27_document_invoice baseline'; END IF;
 IF md5(pg_get_functiondef('public.ff28_customer(uuid,integer)'::regprocedure)) IS DISTINCT FROM '95d9fddba50963df0ac0e2257c22ae13' THEN RAISE EXCEPTION 'unexpected ff28_customer baseline'; END IF;
END $guard$;
CREATE OR REPLACE FUNCTION public.ff_luxe_cashier_cancel_alerts()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
 IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION 'جلسة غير صالحة' USING ERRCODE='42501'; END IF;
 RETURN (
select coalesce(
 jsonb_agg(
  jsonb_build_object(
   'order_id',a.order_id,'number',o.order_number,'branch_id',a.branch_id,
   'reason',a.reason,'cancelled_at',a.cancelled_at,
   'acknowledged',a.acknowledged_at is not null,
   'acknowledged_at',a.acknowledged_at,
   'customer_name',coalesce(c.name,'عميل'),
   'phone',o.phone_snapshot,'area',o.area_snapshot,
   'notes',o.notes,'delivery_fee',o.delivery_fee,'total',o.total,
   'driver_name',coalesce(d.name,'لم يُحدد موصل'),
   'cashier_stage',t.cashier_stage,
   'invoice_ref',r.invoice_ref,
   'items',coalesce((
     select jsonb_agg(jsonb_build_object(
       'qty',i.quantity,'name',i.item_name,
       'price',i.unit_price,'notes',i.item_notes
     ) order by i.id)
     from public.ff_order_items i where i.order_id=o.id
   ),'[]'::jsonb)
  ) order by a.cancelled_at desc
 ),'[]'::jsonb)
from public.ff_luxe_cancel_ack a
join public.ff_orders o on o.id=a.order_id
left join public.ff_customers c on c.id=o.customer_id
left join public.ff38_delivery_tasks t on t.order_id=o.id
left join public.ff_drivers d on d.id=coalesce(t.driver_id,o.driver_id)
left join public.ff49_cashier_receipts r on r.order_id=o.id
left join public.ff_luxe_cashier_order_desks od on od.order_id=o.id
where exists (
 select 1 from public.ff_profiles p
 where p.user_id=auth.uid() and p.active and (
  p.role='manager' or (
    p.role='cashier' and exists (
      select 1 from public.ff_user_branches ub
      where ub.user_id=auth.uid() and ub.branch_id=a.branch_id
    ) and (
      not exists (select 1 from public.ff_luxe_cashier_staff_desks sd where sd.user_id=auth.uid())
      or od.order_id is null
      or exists (
        select 1 from public.ff_luxe_cashier_staff_desks sd
        where sd.user_id=auth.uid() and sd.desk_code=od.desk_code
      )
    )
  )
 )
)
and (a.acknowledged_at is null or a.cancelled_at>now()-interval '24 hours')
 );
END;
$function$
;

CREATE OR REPLACE FUNCTION public.ff_luxe_driver_cancel_alerts()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
 IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION 'جلسة غير صالحة' USING ERRCODE='42501'; END IF;
 RETURN (
SELECT coalesce(jsonb_agg(
  jsonb_build_object(
   'order_id',a.order_id,
   'number',o.order_number,
   'branch_id',a.branch_id,
   'reason',a.reason,
   'cancelled_at',a.cancelled_at,
   'skipped',s.user_id IS NOT NULL,
   'customer_name',coalesce(c.name,'عميل'),
   'phone',o.phone_snapshot,
   'area',o.area_snapshot,
   'notes',o.notes,
   'delivery_fee',o.delivery_fee,
   'total',o.total,
   'driver_name',coalesce(d.name,'لم يُحدد موصل'),
   'cashier_stage',t.cashier_stage,
   'invoice_ref',r.invoice_ref,
   'items',coalesce((
     SELECT jsonb_agg(jsonb_build_object(
       'qty',i.quantity,'name',i.item_name,
       'price',i.unit_price,'notes',i.item_notes
     ) ORDER BY i.id)
     FROM public.ff_order_items i WHERE i.order_id=o.id
   ),'[]'::jsonb)
  ) ORDER BY a.cancelled_at DESC
 ),'[]'::jsonb)
 FROM public.ff_luxe_cancel_ack a
 JOIN public.ff_orders o ON o.id=a.order_id
 JOIN public.ff38_delivery_tasks t ON t.order_id=a.order_id
 JOIN public.ff_drivers d ON d.id=t.driver_id
 JOIN public.ff38_driver_links l ON l.driver_id=d.id AND l.user_id=auth.uid()
 JOIN public.ff_profiles p ON p.user_id=l.user_id AND p.active AND p.role='driver'
 LEFT JOIN public.ff_customers c ON c.id=o.customer_id
 LEFT JOIN public.ff49_cashier_receipts r ON r.order_id=o.id
 LEFT JOIN public.ff_luxe_driver_cancel_skip s ON s.order_id=a.order_id AND s.user_id=l.user_id
 WHERE o.status IN ('cancelled','canceled') AND s.user_id IS NULL
   AND a.cancelled_at > now()-interval '7 days'
 );
END;
$function$
;

CREATE OR REPLACE FUNCTION public.ff27_document_invoice(p_branch uuid, p_number text, p_ref text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_id uuid;v_existing text;v_stage text;v_invoiced timestamptz;v_ref text:=pg_catalog.btrim(COALESCE(p_ref,''));
BEGIN
 IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION 'جلسة غير صالحة' USING ERRCODE='42501'; END IF;
 IF auth.uid() IS NULL
   OR NOT public.ff49_can_work_branch(p_branch,ARRAY['manager','cashier'])
   OR NOT public.ff38_permission_allowed(auth.uid(),'edit_order')
 THEN RAISE EXCEPTION 'ليس لديك صلاحية توثيق الفاتورة' USING ERRCODE='42501'; END IF;
 IF p_number IS NULL OR p_number !~ '^[0-9]{1,18}$' OR pg_catalog.length(v_ref) NOT BETWEEN 1 AND 80 THEN
  RAISE EXCEPTION 'رقم الطلب أو مرجع الفاتورة غير صحيح';
 END IF;
 SELECT o.id,r.invoice_ref,t.cashier_stage,r.invoiced_at
 INTO v_id,v_existing,v_stage,v_invoiced
 FROM public.ff_orders o JOIN public.ff49_cashier_receipts r ON r.order_id=o.id
 JOIN public.ff38_delivery_tasks t ON t.order_id=o.id
 WHERE o.branch_id=p_branch AND o.order_number=p_number::bigint FOR UPDATE OF r;
 IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION 'جلسة غير صالحة' USING ERRCODE='42501'; END IF;
 IF NOT FOUND THEN RAISE EXCEPTION 'لا يوجد طلب موثق بهذا الرقم ضمن الفرع'; END IF;
 IF NOT public.ff_is_manager() AND NOT ff_private.a10_cashier_order_visible(v_id) THEN RAISE EXCEPTION 'الطلب غير متاح لهذه الوجهة' USING ERRCODE='42501'; END IF;
 IF v_invoiced IS NULL OR v_stage NOT IN ('printed','preparing','ready','handed_over') THEN
  RAISE EXCEPTION 'يجب إصدار الفاتورة في MicroPOS أولًا';
 END IF;
 IF NULLIF(pg_catalog.btrim(COALESCE(v_existing,'')),'') IS NOT NULL THEN
  IF pg_catalog.btrim(v_existing)=v_ref THEN RETURN pg_catalog.jsonb_build_object('documented',true,'already_documented',true,'order_id',v_id); END IF;
  RAISE EXCEPTION 'هذا الطلب موثق بمرجع مختلف؛ يُراجع المدير قبل التصحيح';
 END IF;
 UPDATE public.ff49_cashier_receipts SET invoice_ref=v_ref WHERE order_id=v_id;
 INSERT INTO public.ff_audit_log(actor_id,action,entity_type,entity_id,details)
 VALUES(auth.uid(),'ff27_document_invoice','order',v_id::text,pg_catalog.jsonb_build_object('invoice_ref',v_ref,'branch_id',p_branch));
 RETURN pg_catalog.jsonb_build_object('documented',true,'already_documented',false,'order_id',v_id);
END;
$function$
;

CREATE OR REPLACE FUNCTION public.ff28_customer(p_order uuid DEFAULT NULL::uuid, p_stars integer DEFAULT NULL::integer)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_phone text; v_number text; v_order uuid; v_result jsonb;
BEGIN
 IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION 'جلسة غير صالحة' USING ERRCODE='42501'; END IF;
 IF auth.uid() IS NULL OR EXISTS(SELECT 1 FROM public.ff_profiles WHERE user_id=auth.uid()) THEN
  RAISE EXCEPTION 'بوابة العميل متاحة للعملاء المخولين فقط' USING ERRCODE='42501';
 END IF;
 SELECT phone INTO v_phone FROM auth.users
 WHERE id=auth.uid() AND phone_confirmed_at IS NOT NULL;
 v_number:=pg_catalog.regexp_replace(coalesce(v_phone,''),'[^0-9]','','g');
 IF v_number !~ '^9677[0-9]{8}$' THEN RAISE EXCEPTION 'يرجى تأكيد ملكية رقم هاتف يمني صالح' USING ERRCODE='42501'; END IF;
 v_number:=pg_catalog.right(v_number,9);
 IF p_order IS NOT NULL OR p_stars IS NOT NULL THEN
   IF p_order IS NULL OR p_stars IS NULL OR p_stars NOT BETWEEN 1 AND 5 THEN
    RAISE EXCEPTION 'معرف الطلب والتقييم 1–5 مطلوبان' USING ERRCODE='22023';
   END IF;
   UPDATE public.ff_orders o SET rating=p_stars,updated_at=now()
     WHERE o.id=p_order AND o.status='delivered' AND o.rating IS NULL
       AND pg_catalog.regexp_replace(pg_catalog.translate(coalesce(o.phone_snapshot,''),'٠١٢٣٤٥٦٧٨٩۰۱۲۳۴۵۶۷۸۹','01234567890123456789'),'[^0-9]','','g') IN
  (v_number,'967'||v_number,'00967'||v_number)
   RETURNING o.id INTO v_order;
   IF v_order IS NULL THEN RAISE EXCEPTION 'الطلب غير متاح للتقييم أو تم تقييمه مسبقًا' USING ERRCODE='42501'; END IF;
 END IF;
 SELECT COALESCE(pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
  'id',r.id,'order_number',r.order_number,'status',r.status,'total',r.total,
  'phase',r.phase,'cashier_stage',r.cashier_stage,'rating',r.rating
 ) ORDER BY r.created_at DESC),'[]'::jsonb)
 INTO v_result FROM (
   SELECT o.id,o.order_number,o.status,o.total+coalesce((SELECT sum(a.amount) FROM public.ff38_order_additions a WHERE a.order_id=o.id AND a.status='invoiced'),0) AS total,o.rating,o.created_at,
    t.phase,t.cashier_stage
   FROM public.ff_orders o
   LEFT JOIN LATERAL (
      SELECT dt.phase,dt.cashier_stage FROM public.ff38_delivery_tasks dt
      WHERE dt.order_id=o.id ORDER BY dt.updated_at DESC LIMIT 1
   ) t ON true
   WHERE pg_catalog.regexp_replace(pg_catalog.translate(coalesce(o.phone_snapshot,''),'٠١٢٣٤٥٦٧٨٩۰۱۲۳۴۵۶۷۸۹','01234567890123456789'),'[^0-9]','','g') IN
       (v_number,'967'||v_number,'00967'||v_number)
   ORDER BY o.created_at DESC LIMIT 100
 ) r;
 RETURN v_result;
END;
$function$
;

COMMIT;
