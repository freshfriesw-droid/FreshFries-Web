-- F6/D125-D129: preserve existing late-addition lifecycle and verify persisted results.
BEGIN;
DO $guard$ BEGIN
 IF md5(pg_get_functiondef('public.ff52_late_driver_decide(uuid,boolean,text)'::regprocedure)) IS DISTINCT FROM '579e49432ef0db4e09f7cfeebea6b9f6' THEN RAISE EXCEPTION 'unexpected ff52_late_driver_decide baseline';END IF;
 IF md5(pg_get_functiondef('public.ff52_late_driver_pickup(uuid)'::regprocedure)) IS DISTINCT FROM '2acf1340f39e1326cadb58b66dbca0ec' THEN RAISE EXCEPTION 'unexpected ff52_late_driver_pickup baseline';END IF;
 IF md5(pg_get_functiondef('public.ff52_late_cancel(uuid,text)'::regprocedure)) IS DISTINCT FROM 'af27007cfe3b1d08e75c856c0849fd60' THEN RAISE EXCEPTION 'unexpected ff52_late_cancel baseline';END IF;
 IF md5(pg_get_functiondef('public.ff52_late_invoice(uuid,text)'::regprocedure)) IS DISTINCT FROM '6c62363a9aa20a994e3cfaa65e1f92ea' THEN RAISE EXCEPTION 'unexpected ff52_late_invoice baseline';END IF;
END $guard$;
CREATE OR REPLACE FUNCTION public.ff52_late_driver_decide(p_addition uuid, p_accept boolean, p_reason text DEFAULT ''::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
                                                                    DECLARE v_driver uuid;v public.ff52_late_addition_consent%ROWTYPE;v_phase text; v_current_driver uuid; v_add_status text;
                                                                    BEGIN
 IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION 'جلسة غير صالحة' USING ERRCODE='42501';END IF;
                                                                     SELECT driver_id INTO v_driver FROM public.ff38_driver_links l
                                                                      JOIN public.ff_profiles p ON p.user_id=l.user_id AND p.role='driver' AND p.active
                                                                       WHERE l.user_id=auth.uid();
                                                                        SELECT * INTO v FROM public.ff52_late_addition_consent WHERE addition_id=p_addition FOR UPDATE;
 IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION 'جلسة غير صالحة' USING ERRCODE='42501';END IF;

                                                                         IF NOT FOUND OR v_driver IS NULL OR v.driver_id IS DISTINCT FROM v_driver OR v.state<>'awaiting_driver' THEN
                                                                           RAISE EXCEPTION 'هذه الإضافة غير متاحة لك' USING ERRCODE='42501'; END IF;
                                                                            IF p_accept IS NULL THEN RAISE EXCEPTION 'حدد قبول الإضافة أو رفضها' USING ERRCODE='22023'; END IF;
 SELECT t.phase,t.driver_id,a.status INTO v_phase,v_current_driver,v_add_status FROM public.ff38_delivery_tasks t JOIN public.ff38_order_additions a
                                                                             ON a.order_id=t.order_id WHERE a.id=p_addition FOR UPDATE OF t;
 IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION 'جلسة غير صالحة' USING ERRCODE='42501';END IF;

                                                                              IF v_phase IS NULL OR v_phase NOT IN ('on_way','arrived') OR v_current_driver IS DISTINCT FROM v_driver OR v_add_status IS DISTINCT FROM 'pending' THEN RAISE EXCEPTION 'تغيرت حالة رحلة التوصيل'; END IF;
                                                                               UPDATE public.ff52_late_addition_consent SET
                                                                                state=CASE WHEN p_accept THEN 'driver_accepted' ELSE 'driver_rejected' END,
                                                                                 driver_decided_at=now(),rejection_reason=CASE WHEN p_accept THEN NULL ELSE left(coalesce(p_reason,''),500) END
                                                                                  WHERE addition_id=p_addition;
                                                                                   IF NOT p_accept THEN
                                                                                     UPDATE public.ff38_order_additions SET status='cancelled' WHERE id=p_addition;
                                                                                      END IF;
                                                                                       IF NOT EXISTS(SELECT 1 FROM public.ff52_late_addition_consent x JOIN public.ff38_order_additions a ON a.id=x.addition_id WHERE x.addition_id=p_addition AND x.driver_id=v_driver AND x.state=CASE WHEN p_accept THEN 'driver_accepted' ELSE 'driver_rejected' END AND x.driver_decided_at=now() AND x.rejection_reason IS NOT DISTINCT FROM CASE WHEN p_accept THEN NULL ELSE left(coalesce(p_reason,''),500) END AND a.status=CASE WHEN p_accept THEN 'pending' ELSE 'cancelled' END) THEN RAISE EXCEPTION 'عدم تطابق قرار الإضافة المحفوظ' USING ERRCODE='22023'; END IF;
 IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION 'جلسة غير صالحة' USING ERRCODE='42501';END IF;
 RETURN jsonb_build_object('accepted',p_accept);
                                                                                       END $function$
;
CREATE OR REPLACE FUNCTION public.ff52_late_driver_pickup(p_addition uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
                  DECLARE v_driver uuid;v public.ff52_late_addition_consent%ROWTYPE;v_phase text; v_current_driver uuid; v_add_status text;
                  BEGIN
 IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION 'جلسة غير صالحة' USING ERRCODE='42501';END IF;
                   SELECT driver_id INTO v_driver FROM public.ff38_driver_links l JOIN public.ff_profiles p
                    ON p.user_id=l.user_id AND p.role='driver' AND p.active WHERE l.user_id=auth.uid();
                     SELECT * INTO v FROM public.ff52_late_addition_consent WHERE addition_id=p_addition FOR UPDATE;
 IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION 'جلسة غير صالحة' USING ERRCODE='42501';END IF;

                      IF NOT FOUND OR v_driver IS NULL OR v.driver_id IS DISTINCT FROM v_driver OR v.state<>'invoiced' THEN
                        RAISE EXCEPTION 'يجب اعتماد الفاتورة أولًا ويكون الاستلام للموصل صاحب الطلب' USING ERRCODE='42501'; END IF;
                         SELECT t.phase,t.driver_id,a.status INTO v_phase,v_current_driver,v_add_status FROM public.ff38_delivery_tasks t JOIN public.ff38_order_additions a ON a.order_id=t.order_id WHERE a.id=p_addition FOR UPDATE OF t;
 IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION 'جلسة غير صالحة' USING ERRCODE='42501';END IF;

                          IF v_phase IS NULL OR v_phase NOT IN ('on_way','arrived') OR v_current_driver IS DISTINCT FROM v_driver OR v_add_status IS DISTINCT FROM 'invoiced' THEN RAISE EXCEPTION 'الرحلة مكتملة ولا يمكن تسجيل استلام متأخر'; END IF;
                           UPDATE public.ff52_late_addition_consent SET state='picked_up',driver_pickup_at=now() WHERE addition_id=p_addition;
                            IF NOT EXISTS(SELECT 1 FROM public.ff52_late_addition_consent x JOIN public.ff38_order_additions a ON a.id=x.addition_id JOIN public.ff52_addition_pos z ON z.addition_id=a.id WHERE x.addition_id=p_addition AND x.driver_id=v_driver AND x.state='picked_up' AND x.driver_pickup_at=now() AND a.status='invoiced') THEN RAISE EXCEPTION 'عدم تطابق استلام الإضافة المحفوظ' USING ERRCODE='22023'; END IF;
 IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION 'جلسة غير صالحة' USING ERRCODE='42501';END IF;
 RETURN jsonb_build_object('picked_up',true);
                            END $function$
;
CREATE OR REPLACE FUNCTION public.ff52_late_cancel(p_addition uuid, p_reason text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
                            DECLARE v_state text; v_branch uuid; v_role text;
                            BEGIN
 IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION 'جلسة غير صالحة' USING ERRCODE='42501';END IF;
                             IF public.ff38_permission_allowed(auth.uid(),'edit_order') IS DISTINCT FROM true
                              OR length(btrim(coalesce(p_reason,''))) NOT BETWEEN 5 AND 500 THEN
                                RAISE EXCEPTION 'السبب وصلاحية التعديل مطلوبان' USING ERRCODE='42501'; END IF;
                                 SELECT role INTO v_role FROM public.ff_profiles WHERE user_id=auth.uid() AND active;
 SELECT x.state,o.branch_id INTO v_state,v_branch
 FROM public.ff52_late_addition_consent x
 JOIN public.ff38_order_additions a ON a.id=x.addition_id
 JOIN public.ff_orders o ON o.id=a.order_id
 WHERE x.addition_id=p_addition FOR UPDATE OF x;
 IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION 'جلسة غير صالحة' USING ERRCODE='42501';END IF;

 IF NOT FOUND OR v_role IS NULL OR public.ff49_can_work_branch(v_branch,ARRAY[v_role]) IS DISTINCT FROM true THEN
   RAISE EXCEPTION 'الإضافة غير مصرح بها لهذا الفرع' USING ERRCODE='42501';
 END IF;
                                  IF v_state NOT IN ('awaiting_driver','driver_accepted') THEN
                                    RAISE EXCEPTION 'الإضافة المفوترة لا تلغى هنا؛ عالج فاتورتها خارجيًا أولًا'; END IF;
                                     UPDATE public.ff38_order_additions SET status='cancelled' WHERE id=p_addition AND status='pending';
 IF NOT FOUND THEN RAISE EXCEPTION 'الإضافة لم تعد معلقة';END IF;
                                      UPDATE public.ff52_late_addition_consent SET state='cancelled',cancellation_reason=btrim(p_reason)
                                       WHERE addition_id=p_addition;
                                        IF NOT EXISTS(SELECT 1 FROM public.ff52_late_addition_consent x JOIN public.ff38_order_additions a ON a.id=x.addition_id WHERE x.addition_id=p_addition AND x.state='cancelled' AND x.cancellation_reason=btrim(p_reason) AND a.status='cancelled') THEN RAISE EXCEPTION 'عدم تطابق إلغاء الإضافة المحفوظ' USING ERRCODE='22023'; END IF;
 IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION 'جلسة غير صالحة' USING ERRCODE='42501';END IF;
 RETURN jsonb_build_object('cancelled',true);
                                        END $function$
;
CREATE OR REPLACE FUNCTION public.ff52_late_invoice(p_addition uuid, p_invoice_ref text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
    DECLARE v_branch uuid;v_state text;v_phase text; v_consent_driver uuid; v_task_driver uuid; v_add_status text;
    BEGIN
 IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION 'جلسة غير صالحة' USING ERRCODE='42501';END IF;
     SELECT o.branch_id,c.state,t.phase,c.driver_id,t.driver_id,a.status INTO v_branch,v_state,v_phase,v_consent_driver,v_task_driver,v_add_status
       FROM public.ff52_late_addition_consent c
          JOIN public.ff38_order_additions a ON a.id=c.addition_id
              JOIN public.ff_orders o ON o.id=a.order_id
                   JOIN public.ff38_delivery_tasks t ON t.order_id=o.id
                         WHERE c.addition_id=p_addition FOR UPDATE OF c,t;
 IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION 'جلسة غير صالحة' USING ERRCODE='42501';END IF;

                                IF NOT FOUND OR v_state<>'driver_accepted' OR v_phase NOT IN ('on_way','arrived')
                                        OR v_consent_driver IS DISTINCT FROM v_task_driver OR v_add_status IS DISTINCT FROM 'pending' OR public.ff49_can_work_branch(v_branch,ARRAY['manager','cashier']) IS DISTINCT FROM true
                                                 OR length(btrim(coalesce(p_invoice_ref,''))) > 80 THEN
                                                            RAISE EXCEPTION 'موافقة الموصل والكاشير لازمة؛ مرجع الفاتورة اختياري وبحد 80 حرفًا'; END IF;
                                                                        IF public.ff_is_manager() IS DISTINCT FROM true AND NOT ff_private.a05_can_read_order((SELECT a.order_id FROM public.ff38_order_additions a WHERE a.id=p_addition)) THEN RAISE EXCEPTION 'الطلب غير متاح لهذه الوجهة' USING ERRCODE='42501'; END IF;
 INSERT INTO public.ff52_addition_pos(addition_id,invoice_ref,recorded_by)
                                                                                     VALUES(p_addition,nullif(btrim(p_invoice_ref),''),auth.uid());
                                                                                                   UPDATE public.ff38_order_additions SET status='invoiced',invoiced_by=auth.uid(),invoiced_at=now()
                                                                                                                  WHERE id=p_addition AND status='pending';
                                                                                                                                  IF NOT FOUND THEN RAISE EXCEPTION 'الإضافة لم تعد معلقة'; END IF;
                                                                                                                                                   UPDATE public.ff52_late_addition_consent SET state='invoiced' WHERE addition_id=p_addition;
                                                                                                                                                                     IF NOT EXISTS(SELECT 1 FROM public.ff52_late_addition_consent x JOIN public.ff38_order_additions a ON a.id=x.addition_id JOIN public.ff52_addition_pos z ON z.addition_id=a.id WHERE x.addition_id=p_addition AND x.driver_id=v_task_driver AND x.state='invoiced' AND a.status='invoiced' AND a.invoiced_by=auth.uid() AND a.invoiced_at=now() AND z.recorded_by=auth.uid() AND z.invoice_ref IS NOT DISTINCT FROM nullif(btrim(p_invoice_ref),'')) THEN RAISE EXCEPTION 'عدم تطابق فاتورة الإضافة المحفوظة' USING ERRCODE='22023'; END IF;
 IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION 'جلسة غير صالحة' USING ERRCODE='42501';END IF;
 RETURN jsonb_build_object('invoiced',true);
                                                                                                                                                                                       END; $function$
;
DO $acl$ BEGIN
 IF has_function_privilege('anon','public.ff52_late_driver_decide(uuid,boolean,text)','execute') OR NOT has_function_privilege('authenticated','public.ff52_late_driver_decide(uuid,boolean,text)','execute') THEN RAISE EXCEPTION 'late addition ACL changed';END IF;
 IF has_function_privilege('anon','public.ff52_late_driver_pickup(uuid)','execute') OR NOT has_function_privilege('authenticated','public.ff52_late_driver_pickup(uuid)','execute') THEN RAISE EXCEPTION 'late addition ACL changed';END IF;
 IF has_function_privilege('anon','public.ff52_late_cancel(uuid,text)','execute') OR NOT has_function_privilege('authenticated','public.ff52_late_cancel(uuid,text)','execute') THEN RAISE EXCEPTION 'late addition ACL changed';END IF;
 IF has_function_privilege('anon','public.ff52_late_invoice(uuid,text)','execute') OR NOT has_function_privilege('authenticated','public.ff52_late_invoice(uuid,text)','execute') THEN RAISE EXCEPTION 'late addition ACL changed';END IF;
END $acl$;
COMMIT;
