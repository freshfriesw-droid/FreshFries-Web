-- F7 D129/D159: retain legacy settlement workflow, add session guards and detect all snapshot components.
BEGIN;
DO $guard$ BEGIN
 IF md5(pg_get_functiondef('public.ff42_settlement_close(uuid,text)'::regprocedure)) IS DISTINCT FROM 'dfa113746abdd93fdeca17affd599b2e' THEN RAISE EXCEPTION 'unexpected ff42_settlement_close baseline'; END IF;
 IF md5(pg_get_functiondef('public.ff42_settlement_detail(uuid)'::regprocedure)) IS DISTINCT FROM '2fa0f3332d3703524ad6976a6055a23f' THEN RAISE EXCEPTION 'unexpected ff42_settlement_detail baseline'; END IF;
 IF md5(pg_get_functiondef('public.ff42_settlement_overview(date,uuid)'::regprocedure)) IS DISTINCT FROM 'ec8e84b8fdf0529b6640c7fd31e4ed91' THEN RAISE EXCEPTION 'unexpected ff42_settlement_overview baseline'; END IF;
 IF md5(pg_get_functiondef('public.ff42_settlement_save(date,uuid,uuid,numeric,numeric,text)'::regprocedure)) IS DISTINCT FROM '161379619ee5234549642b2644844c6d' THEN RAISE EXCEPTION 'unexpected ff42_settlement_save baseline'; END IF;
END $guard$;
CREATE OR REPLACE FUNCTION public.ff42_settlement_close(p_settlement uuid, p_note text DEFAULT ''::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
  DECLARE
  v_uid uuid:=auth.uid();v_prev public.ff42_driver_settlements%ROWTYPE;v_saved public.ff42_driver_settlements%ROWTYPE;
  v_count integer;v_gross numeric;v_fees numeric;v_additions numeric;v_note text:=pg_catalog.btrim(COALESCE(p_note,''));
  BEGIN
 IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION 'جلسة غير صالحة' USING ERRCODE='42501'; END IF;
  IF v_uid IS NULL OR NOT EXISTS(SELECT 1 FROM public.ff_profiles WHERE user_id=v_uid AND role='manager' AND active=true) THEN
  RAISE EXCEPTION 'إقفال التسوية متاح للمدير العام فقط' USING ERRCODE='42501'; END IF;
  IF p_settlement IS NULL THEN RAISE EXCEPTION 'اختر تسوية'; END IF;
  SELECT * INTO v_prev FROM public.ff42_driver_settlements WHERE id=p_settlement FOR UPDATE;
 IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION 'جلسة غير صالحة' USING ERRCODE='42501'; END IF;
  IF NOT FOUND THEN RAISE EXCEPTION 'التسوية غير موجودة'; END IF;
  IF v_prev.status='closed' THEN RAISE EXCEPTION 'التسوية مقفلة بالفعل'; END IF;
  IF pg_catalog.char_length(v_note)>2000 THEN RAISE EXCEPTION 'ملاحظة الإقفال طويلة جدًا'; END IF;
  SELECT count(*)::integer,COALESCE(sum(o.total+COALESCE(a.additions,0)),0),COALESCE(sum(o.delivery_fee),0),COALESCE(sum(COALESCE(a.additions,0)),0)
  INTO v_count,v_gross,v_fees,v_additions
  FROM public.ff_orders o JOIN public.ff38_delivery_tasks t ON t.order_id=o.id
  LEFT JOIN LATERAL(SELECT COALESCE(sum(x.amount),0) AS additions FROM public.ff38_order_additions x
  WHERE x.order_id=o.id AND x.status='invoiced') a ON true
  WHERE o.order_type='delivery' AND o.status='delivered' AND t.delivered_at IS NOT NULL
  AND o.branch_id=v_prev.branch_id AND t.driver_id=v_prev.driver_id
  AND t.delivered_at >= (v_prev.settlement_date::timestamp AT TIME ZONE 'Asia/Aden')
  AND t.delivered_at < ((v_prev.settlement_date+1)::timestamp AT TIME ZONE 'Asia/Aden');
  IF v_prev.delivered_orders IS DISTINCT FROM v_count OR v_prev.delivered_order_value IS DISTINCT FROM v_gross OR v_prev.delivered_delivery_fees IS DISTINCT FROM v_fees OR v_prev.invoiced_additions IS DISTINCT FROM v_additions THEN
  RAISE EXCEPTION 'تغيرت الطلبات أو الإضافات منذ آخر حفظ للتسوية. أعد حفظها ثم أغلقها'; END IF;
  IF v_prev.cash_due<>v_prev.cash_received AND pg_catalog.char_length(v_note)<4 AND pg_catalog.char_length(v_prev.notes)<4 THEN
  RAISE EXCEPTION 'يوجد فرق في التوريد؛ دوّن سبب الاختلاف قبل الإقفال'; END IF;
  UPDATE public.ff42_driver_settlements SET status='closed',closed_by=v_uid,closed_at=now(),updated_at=now(),updated_by=v_uid
  WHERE id=p_settlement RETURNING * INTO v_saved;
  INSERT INTO public.ff42_settlement_events(settlement_id,actor_id,action,before_data,after_data,note)
  VALUES(p_settlement,v_uid,'closed',pg_catalog.to_jsonb(v_prev),pg_catalog.to_jsonb(v_saved),v_note);
  RETURN pg_catalog.jsonb_build_object('closed',true,'settlement_id',p_settlement,'difference',v_saved.cash_due-v_saved.cash_received);
  END $function$
;

CREATE OR REPLACE FUNCTION public.ff42_settlement_detail(p_settlement uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  DECLARE v_uid uuid:=auth.uid();v_rec public.ff42_driver_settlements%ROWTYPE;v_orders jsonb;v_events jsonb;
  BEGIN
 IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION 'جلسة غير صالحة' USING ERRCODE='42501'; END IF;
  IF v_uid IS NULL OR NOT EXISTS(SELECT 1 FROM public.ff_profiles WHERE user_id=v_uid AND role='manager' AND active=true) THEN
  RAISE EXCEPTION 'عرض التسويات المالية متاح للمدير العام فقط' USING ERRCODE='42501'; END IF;
  SELECT * INTO v_rec FROM public.ff42_driver_settlements WHERE id=p_settlement;
  IF NOT FOUND THEN RAISE EXCEPTION 'التسوية غير موجودة'; END IF;
  SELECT COALESCE(pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
  'order_number',x.order_number,'delivered_at',x.delivered_at,
  'order_total',x.order_total,'invoiced_additions',x.invoiced_additions,'customer_total',x.customer_total,
  'delivery_fee',x.delivery_fee) ORDER BY x.delivered_at,x.order_number),'[]'::jsonb)
  INTO v_orders FROM (
  SELECT o.order_number,t.delivered_at,o.total AS order_total,o.delivery_fee,
  COALESCE((SELECT sum(a.amount) FROM public.ff38_order_additions a
  WHERE a.order_id=o.id AND a.status='invoiced'),0) AS invoiced_additions,
  o.total+COALESCE((SELECT sum(a.amount) FROM public.ff38_order_additions a
  WHERE a.order_id=o.id AND a.status='invoiced'),0) AS customer_total
  FROM public.ff_orders o JOIN public.ff38_delivery_tasks t ON t.order_id=o.id
  WHERE o.order_type='delivery' AND o.status='delivered' AND t.delivered_at IS NOT NULL
  AND o.branch_id=v_rec.branch_id AND t.driver_id=v_rec.driver_id
  AND t.delivered_at >= (v_rec.settlement_date::timestamp AT TIME ZONE 'Asia/Aden')
  AND t.delivered_at < ((v_rec.settlement_date+1)::timestamp AT TIME ZONE 'Asia/Aden')
  ORDER BY t.delivered_at DESC LIMIT 500
  ) x;
  SELECT COALESCE(pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
  'action',e.action,'actor',p.display_name,'note',e.note,'created_at',e.created_at,
  'before_cash_due',e.before_data->>'cash_due','after_cash_due',e.after_data->>'cash_due',
  'before_cash_received',e.before_data->>'cash_received','after_cash_received',e.after_data->>'cash_received'
  ) ORDER BY e.id),'[]'::jsonb)
  INTO v_events FROM public.ff42_settlement_events e LEFT JOIN public.ff_profiles p ON p.user_id=e.actor_id
  WHERE e.settlement_id=p_settlement;
  RETURN pg_catalog.jsonb_build_object('settlement',pg_catalog.to_jsonb(v_rec),'orders',v_orders,'events',v_events);
  END $function$
;

CREATE OR REPLACE FUNCTION public.ff42_settlement_overview(p_day date DEFAULT NULL::date, p_branch uuid DEFAULT NULL::uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  DECLARE v_uid uuid:=auth.uid();v_day date:=COALESCE(p_day,(pg_catalog.timezone('Asia/Aden',now()))::date);v_rows jsonb;
  BEGIN
 IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION 'جلسة غير صالحة' USING ERRCODE='42501'; END IF;
  IF v_uid IS NULL OR NOT EXISTS(SELECT 1 FROM public.ff_profiles WHERE user_id=v_uid AND role='manager' AND active=true) THEN
  RAISE EXCEPTION 'التسويات المالية متاحة للمدير العام فقط' USING ERRCODE='42501'; END IF;
  IF v_day>(pg_catalog.timezone('Asia/Aden',now()))::date OR v_day<date '2020-01-01' THEN
  RAISE EXCEPTION 'تاريخ التسوية غير صالح'; END IF;
  IF p_branch IS NOT NULL AND NOT EXISTS(SELECT 1 FROM public.ff_branches WHERE id=p_branch) THEN
  RAISE EXCEPTION 'الفرع غير موجود'; END IF;
  WITH eligible AS (
  SELECT DISTINCT x.driver_id,x.branch_id FROM (
  SELECT d.id AS driver_id,d.branch_id FROM public.ff_drivers d WHERE d.active=true
  UNION ALL
  SELECT t.driver_id,o.branch_id FROM public.ff_orders o
  JOIN public.ff38_delivery_tasks t ON t.order_id=o.id
  WHERE o.order_type='delivery' AND o.status='delivered' AND t.delivered_at IS NOT NULL
  AND t.delivered_at >= (v_day::timestamp AT TIME ZONE 'Asia/Aden')
  AND t.delivered_at < ((v_day+1)::timestamp AT TIME ZONE 'Asia/Aden')
  AND t.driver_id IS NOT NULL
  UNION ALL
  SELECT s.driver_id,s.branch_id FROM public.ff42_driver_settlements s WHERE s.settlement_date=v_day
  ) x WHERE p_branch IS NULL OR x.branch_id=p_branch
  ), report AS (
  SELECT d.id AS driver_id,d.name AS driver_name,b.id AS branch_id,b.name AS branch_name,
  COALESCE(tally.orders,0)::integer AS delivered_orders,
  COALESCE(tally.gross,0)::numeric AS delivered_order_value,
  COALESCE(tally.fees,0)::numeric AS delivered_delivery_fees,
  COALESCE(tally.additions,0)::numeric AS invoiced_additions,
  s.id AS settlement_id,s.status AS settlement_status,s.cash_due,s.cash_received,
  (s.cash_due-s.cash_received) AS difference,s.notes,s.updated_at,s.closed_at,
  (s.id IS NOT NULL AND (s.delivered_orders IS DISTINCT FROM COALESCE(tally.orders,0)
  OR s.delivered_order_value IS DISTINCT FROM COALESCE(tally.gross,0)
  OR s.delivered_delivery_fees IS DISTINCT FROM COALESCE(tally.fees,0)
  OR s.invoiced_additions IS DISTINCT FROM COALESCE(tally.additions,0))) AS snapshot_changed
  FROM eligible e
  JOIN public.ff_drivers d ON d.id=e.driver_id
  JOIN public.ff_branches b ON b.id=e.branch_id
  LEFT JOIN LATERAL (
  SELECT count(*)::integer AS orders,
  COALESCE(sum(o.total + COALESCE(a.additions,0)),0)::numeric AS gross,
  COALESCE(sum(o.delivery_fee),0)::numeric AS fees,
  COALESCE(sum(COALESCE(a.additions,0)),0)::numeric AS additions
  FROM public.ff_orders o JOIN public.ff38_delivery_tasks t ON t.order_id=o.id
  LEFT JOIN LATERAL (SELECT COALESCE(sum(x.amount),0) AS additions FROM public.ff38_order_additions x
  WHERE x.order_id=o.id AND x.status='invoiced') a ON true
  WHERE o.order_type='delivery' AND o.status='delivered' AND t.delivered_at IS NOT NULL
  AND o.branch_id=e.branch_id AND t.driver_id=e.driver_id
  AND t.delivered_at >= (v_day::timestamp AT TIME ZONE 'Asia/Aden')
  AND t.delivered_at < ((v_day+1)::timestamp AT TIME ZONE 'Asia/Aden')
  ) tally ON true
  LEFT JOIN public.ff42_driver_settlements s ON s.settlement_date=v_day AND s.branch_id=e.branch_id AND s.driver_id=e.driver_id
  )
  SELECT COALESCE(pg_catalog.jsonb_agg(pg_catalog.to_jsonb(r) ORDER BY r.branch_name,r.driver_name),'[]'::jsonb)
  INTO v_rows FROM report r;
  RETURN pg_catalog.jsonb_build_object('day',v_day,'branch_id',p_branch,'currency','YER','rows',v_rows);
  END $function$
;

CREATE OR REPLACE FUNCTION public.ff42_settlement_save(p_day date, p_branch uuid, p_driver uuid, p_cash_due numeric, p_cash_received numeric, p_notes text DEFAULT ''::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
  DECLARE
  v_uid uuid:=auth.uid();v_prev public.ff42_driver_settlements%ROWTYPE;v_saved public.ff42_driver_settlements%ROWTYPE;
  v_count integer;v_gross numeric;v_fees numeric;v_additions numeric;v_note text:=pg_catalog.btrim(COALESCE(p_notes,''));
  BEGIN
 IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION 'جلسة غير صالحة' USING ERRCODE='42501'; END IF;
  IF v_uid IS NULL OR NOT EXISTS(SELECT 1 FROM public.ff_profiles WHERE user_id=v_uid AND role='manager' AND active=true) THEN
  RAISE EXCEPTION 'التسويات المالية متاحة للمدير العام فقط' USING ERRCODE='42501'; END IF;
  IF p_day IS NULL OR p_day<date '2020-01-01' OR p_day>(pg_catalog.timezone('Asia/Aden',now()))::date
  OR p_branch IS NULL OR p_driver IS NULL THEN RAISE EXCEPTION 'حدد تاريخًا وفرعًا وموصلًا صالحًا'; END IF;
  IF p_cash_due IS NULL OR p_cash_received IS NULL OR p_cash_due<0 OR p_cash_received<0
  OR p_cash_due>100000000000 OR p_cash_received>100000000000 THEN RAISE EXCEPTION 'مبلغ التوريد غير صالح'; END IF;
  IF pg_catalog.char_length(v_note)>2000 THEN RAISE EXCEPTION 'الملاحظة طويلة جدًا'; END IF;
  IF NOT EXISTS(SELECT 1 FROM public.ff_branches WHERE id=p_branch)
  OR NOT EXISTS(SELECT 1 FROM public.ff_drivers WHERE id=p_driver) THEN RAISE EXCEPTION 'الفرع أو الموصل غير موجود'; END IF;
  -- Lock per business key. Closing/updating same settlement cannot overtake one another.
  PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtext('ff42-'||p_day::text||'-'||p_branch::text||'-'||p_driver::text));
 IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION 'جلسة غير صالحة' USING ERRCODE='42501'; END IF;
  SELECT * INTO v_prev FROM public.ff42_driver_settlements
  WHERE settlement_date=p_day AND branch_id=p_branch AND driver_id=p_driver FOR UPDATE;
 IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION 'جلسة غير صالحة' USING ERRCODE='42501'; END IF;
  IF FOUND AND v_prev.status='closed' THEN RAISE EXCEPTION 'التسوية مقفلة ولا يمكن تعديلها'; END IF;
  SELECT count(*)::integer,COALESCE(sum(o.total+COALESCE(a.additions,0)),0),
  COALESCE(sum(o.delivery_fee),0),COALESCE(sum(COALESCE(a.additions,0)),0)
  INTO v_count,v_gross,v_fees,v_additions
  FROM public.ff_orders o JOIN public.ff38_delivery_tasks t ON t.order_id=o.id
  LEFT JOIN LATERAL(SELECT COALESCE(sum(x.amount),0) AS additions FROM public.ff38_order_additions x
  WHERE x.order_id=o.id AND x.status='invoiced') a ON true
  WHERE o.order_type='delivery' AND o.status='delivered' AND t.delivered_at IS NOT NULL
  AND o.branch_id=p_branch AND t.driver_id=p_driver
  AND t.delivered_at >= (p_day::timestamp AT TIME ZONE 'Asia/Aden')
  AND t.delivered_at < ((p_day+1)::timestamp AT TIME ZONE 'Asia/Aden');
  IF v_count=0 AND v_prev.id IS NULL THEN RAISE EXCEPTION 'لا توجد طلبات مسلّمة لهذا الموصل في اليوم والفرع المحددين'; END IF;
  IF (p_cash_due IS DISTINCT FROM v_gross OR p_cash_received IS DISTINCT FROM p_cash_due)
  AND pg_catalog.char_length(v_note)<4 THEN
  RAISE EXCEPTION 'عند اختلاف التوريد عن قيمة الطلبات أو المقبوض يلزم توضيح سبب الاختلاف (4 أحرف على الأقل)'; END IF;
  IF v_prev.id IS NULL THEN
  INSERT INTO public.ff42_driver_settlements(settlement_date,branch_id,driver_id,delivered_orders,
  delivered_order_value,delivered_delivery_fees,invoiced_additions,cash_due,cash_received,notes,created_by,updated_by)
  VALUES(p_day,p_branch,p_driver,v_count,v_gross,v_fees,v_additions,p_cash_due,p_cash_received,v_note,v_uid,v_uid)
  RETURNING * INTO v_saved;
  INSERT INTO public.ff42_settlement_events(settlement_id,actor_id,action,after_data,note)
  VALUES(v_saved.id,v_uid,'created',pg_catalog.to_jsonb(v_saved),v_note);
  ELSE
  UPDATE public.ff42_driver_settlements SET delivered_orders=v_count,delivered_order_value=v_gross,
  delivered_delivery_fees=v_fees,invoiced_additions=v_additions,cash_due=p_cash_due,cash_received=p_cash_received,
  notes=v_note,updated_by=v_uid,updated_at=now() WHERE id=v_prev.id RETURNING * INTO v_saved;
  INSERT INTO public.ff42_settlement_events(settlement_id,actor_id,action,before_data,after_data,note)
  VALUES(v_saved.id,v_uid,'updated',pg_catalog.to_jsonb(v_prev),pg_catalog.to_jsonb(v_saved),v_note);
  END IF;
  RETURN pg_catalog.jsonb_build_object('saved',true,'settlement_id',v_saved.id,'status',v_saved.status,
  'delivered_orders',v_count,'delivered_order_value',v_gross,'difference',p_cash_due-p_cash_received);
  END $function$
;

COMMIT;
