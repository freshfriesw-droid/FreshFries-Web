-- D129: retain existing roles, branch visibility, RPC contracts and grants; guard session and verify persisted results.
BEGIN;
DO $guard$ BEGIN
 IF md5(pg_get_functiondef('public.ff52_admin_route_save(uuid,uuid,text[],time without time zone,time without time zone,boolean)'::regprocedure)) IS DISTINCT FROM '2f01e03f456edbbb3d6589d09a0bc53e' THEN RAISE EXCEPTION 'unexpected ff52_admin_route_save baseline'; END IF;
 IF md5(pg_get_functiondef('public.ff_luxe_rate_driver_cashier(uuid,integer,text)'::regprocedure)) IS DISTINCT FROM 'cfb330126469cd1345bc51d1a6219bdf' THEN RAISE EXCEPTION 'unexpected ff_luxe_rate_driver_cashier baseline'; END IF;
 IF md5(pg_get_functiondef('public.ff_luxe_rate_driver_cs(uuid,integer,text)'::regprocedure)) IS DISTINCT FROM '7f62f25f9b84efe60c2b5a8afb6ae27b' THEN RAISE EXCEPTION 'unexpected ff_luxe_rate_driver_cs baseline'; END IF;
END $guard$;
CREATE OR REPLACE FUNCTION public.ff52_admin_route_save(p_branch uuid, p_driver uuid, p_terms text[], p_start time without time zone, p_end time without time zone, p_active boolean)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
                                                                    DECLARE v_id uuid;
                                                                    BEGIN
 IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION 'جلسة غير صالحة' USING ERRCODE='42501'; END IF;
                                                                     IF NOT EXISTS(SELECT 1 FROM public.ff_profiles WHERE user_id=auth.uid() AND role='manager' AND active) THEN
                                                                       RAISE EXCEPTION 'المدير فقط' USING ERRCODE='42501'; END IF;
                                                                        IF NOT EXISTS(SELECT 1 FROM public.ff_drivers WHERE id=p_driver AND branch_id=p_branch AND active)
                                                                         OR p_terms IS NULL OR cardinality(p_terms) NOT BETWEEN 1 AND 20 OR EXISTS(SELECT 1 FROM unnest(p_terms) AS term(v) WHERE v IS NULL OR btrim(v)='') OR p_active IS NULL
                                                                          OR p_start IS NULL OR p_end IS NULL OR p_end<=p_start THEN
                                                                            RAISE EXCEPTION 'حدد الموصل وفرعه ومناطق التوجيه ووقت البداية والنهاية'; END IF;
                                                                             IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION 'جلسة غير صالحة' USING ERRCODE='42501'; END IF;
 INSERT INTO public.ff52_priority_routes(branch_id,driver_id,area_terms,start_local,end_local,active,updated_by)
                                                                              VALUES(p_branch,p_driver,p_terms,p_start,p_end,p_active,auth.uid())
                                                                               ON CONFLICT(branch_id,driver_id) DO UPDATE SET area_terms=EXCLUDED.area_terms,
                                                                                start_local=EXCLUDED.start_local,end_local=EXCLUDED.end_local,
                                                                                 active=EXCLUDED.active,updated_by=EXCLUDED.updated_by,updated_at=now()
                                                                                  RETURNING id INTO v_id;
                                                                                   IF v_id IS NULL OR NOT EXISTS(SELECT 1 FROM public.ff52_priority_routes r WHERE r.id=v_id AND r.branch_id=p_branch AND r.driver_id=p_driver AND r.area_terms IS NOT DISTINCT FROM p_terms AND r.start_local IS NOT DISTINCT FROM p_start AND r.end_local IS NOT DISTINCT FROM p_end AND r.active IS NOT DISTINCT FROM p_active AND r.updated_by IS NOT DISTINCT FROM auth.uid()) THEN RAISE EXCEPTION 'تعذر تأكيد حفظ قاعدة التوجيه' USING ERRCODE='22023'; END IF;
 RETURN jsonb_build_object('id',v_id,'saved',true);
                                                                                   END $function$
;
CREATE OR REPLACE FUNCTION public.ff_luxe_rate_driver_cashier(p_order uuid, p_stars integer, p_note text DEFAULT ''::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_role text; v_branch uuid; v_driver uuid; v_rating_role text;
BEGIN
 IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION 'جلسة غير صالحة' USING ERRCODE='42501'; END IF;
 SELECT role INTO v_role FROM public.ff_profiles WHERE user_id=auth.uid() AND active;
 IF v_role IS NULL OR v_role NOT IN ('cashier','manager') THEN
 RAISE EXCEPTION 'تقييم الموصل للكاشير أو المدير فقط' USING ERRCODE='42501';
 END IF;
 IF p_stars IS NULL OR p_stars NOT BETWEEN 1 AND 5 THEN
 RAISE EXCEPTION 'التقييم من نجمة إلى خمس نجوم';
 END IF;
 SELECT o.branch_id,t.driver_id INTO v_branch,v_driver
 FROM public.ff_orders o
 JOIN public.ff38_delivery_tasks t ON t.order_id=o.id
 WHERE o.id=p_order AND o.status <> 'cancelled' AND t.cashier_stage='handed_over';
 IF v_driver IS NULL THEN RAISE EXCEPTION 'الطلب غير موجود أو لا يوجد موصل مسند'; END IF;
 IF v_role='cashier' AND NOT EXISTS (
 SELECT 1 FROM public.ff_user_branches b WHERE b.user_id=auth.uid() AND b.branch_id=v_branch
 ) THEN RAISE EXCEPTION 'ليس لديك صلاحية التقييم لهذا الفرع' USING ERRCODE='42501'; END IF;
 v_rating_role:=CASE WHEN v_role='manager' THEN 'manager' ELSE 'cashier' END;
 IF v_role='cashier' AND NOT ff_private.a10_cashier_order_visible(p_order) THEN RAISE EXCEPTION 'الطلب خارج نقطة الكاشير المصرح بها' USING ERRCODE='42501';END IF;
 IF v_role='customer_service' AND NOT EXISTS(SELECT FROM public.ff_orders o WHERE o.id=p_order AND o.created_by=auth.uid()) THEN RAISE EXCEPTION 'الطلب لا يخص موظف الخدمة' USING ERRCODE='42501';END IF;
 IF p_stars IS NULL OR NOT EXISTS(SELECT FROM public.ff_orders o WHERE o.id=p_order AND o.status NOT IN ('cancelled','canceled','closed')) THEN RAISE EXCEPTION 'التقييم غير متاح لهذا الطلب';END IF;
 IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION 'جلسة غير صالحة' USING ERRCODE='42501'; END IF;
 INSERT INTO public.ff51_driver_ratings(order_id,driver_id,stars,note,rater_id,rater_role)
 VALUES(p_order,v_driver,p_stars,left(btrim(coalesce(p_note,'')),500),auth.uid(),v_rating_role)
 ON CONFLICT (order_id,rater_role) DO NOTHING;
 IF NOT FOUND THEN RAISE EXCEPTION 'تم تسجيل تقييم هذا الدور مسبقًا';END IF;
 IF NOT EXISTS(SELECT 1 FROM public.ff51_driver_ratings r WHERE r.order_id=p_order AND r.driver_id=v_driver AND r.stars=p_stars AND r.note IS NOT DISTINCT FROM left(btrim(coalesce(p_note,'')),500) AND r.rater_id=auth.uid() AND r.rater_role=v_rating_role) THEN RAISE EXCEPTION 'تعذر تأكيد حفظ تقييم الموصل' USING ERRCODE='22023'; END IF;
 RETURN jsonb_build_object('saved',true,'role',v_rating_role);
END
$function$
;
CREATE OR REPLACE FUNCTION public.ff_luxe_rate_driver_cs(p_order uuid, p_stars integer, p_note text DEFAULT ''::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_role text; v_driver uuid; v_branch uuid;
BEGIN
 IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION 'جلسة غير صالحة' USING ERRCODE='42501'; END IF;
 SELECT role INTO v_role FROM public.ff_profiles WHERE user_id=auth.uid() AND active;
 IF v_role IS NULL OR v_role NOT IN ('manager','customer_service') THEN
 RAISE EXCEPTION 'غير مصرح بالتقييم' USING ERRCODE='42501';
 END IF;
 IF p_stars IS NULL OR p_stars NOT BETWEEN 1 AND 5 THEN
 RAISE EXCEPTION 'التقييم من 1 إلى 5';
 END IF;
 SELECT o.branch_id,t.driver_id INTO v_branch,v_driver
 FROM public.ff_orders o JOIN public.ff38_delivery_tasks t ON t.order_id=o.id
 WHERE o.id=p_order AND o.status<>'cancelled';
 IF v_driver IS NULL THEN RAISE EXCEPTION 'لا يوجد موصل مسند'; END IF;
 IF v_role='cashier' AND NOT ff_private.a10_cashier_order_visible(p_order) THEN RAISE EXCEPTION 'الطلب خارج نقطة الكاشير المصرح بها' USING ERRCODE='42501';END IF;
 IF v_role='customer_service' AND NOT EXISTS(SELECT FROM public.ff_orders o WHERE o.id=p_order AND o.created_by=auth.uid()) THEN RAISE EXCEPTION 'الطلب لا يخص موظف الخدمة' USING ERRCODE='42501';END IF;
 IF p_stars IS NULL OR NOT EXISTS(SELECT FROM public.ff_orders o WHERE o.id=p_order AND o.status NOT IN ('cancelled','canceled','closed')) THEN RAISE EXCEPTION 'التقييم غير متاح لهذا الطلب';END IF;
 IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION 'جلسة غير صالحة' USING ERRCODE='42501'; END IF;
 INSERT INTO public.ff51_driver_ratings(order_id,driver_id,stars,note,rater_id,rater_role)
 VALUES(p_order,v_driver,p_stars,left(btrim(coalesce(p_note,'')),500),auth.uid(),v_role)
 ON CONFLICT (order_id,rater_role) DO NOTHING;
 IF NOT FOUND THEN RAISE EXCEPTION 'تم تسجيل تقييم هذا الدور مسبقًا';END IF;
 IF NOT EXISTS(SELECT 1 FROM public.ff51_driver_ratings r WHERE r.order_id=p_order AND r.driver_id=v_driver AND r.stars=p_stars AND r.note IS NOT DISTINCT FROM left(btrim(coalesce(p_note,'')),500) AND r.rater_id=auth.uid() AND r.rater_role=v_role) THEN RAISE EXCEPTION 'تعذر تأكيد حفظ تقييم الموصل' USING ERRCODE='22023'; END IF;
 RETURN jsonb_build_object('saved',true,'role',v_role);
END
$function$
;
COMMIT;
