-- Disposable PostgreSQL only: reuse auth, profile, branch and order fixtures established by earlier QA.
DO $$ BEGIN IF current_database()<>'ff360_atomic_qa' THEN RAISE EXCEPTION 'disposable database only';END IF;END $$;
ALTER TABLE public.ff_orders ADD COLUMN IF NOT EXISTS status text DEFAULT 'sent';
ALTER TABLE public.ff38_delivery_tasks ADD COLUMN IF NOT EXISTS cashier_stage text DEFAULT 'handed_over';
CREATE TABLE public.ff52_priority_routes(id uuid PRIMARY KEY DEFAULT gen_random_uuid(),branch_id uuid NOT NULL,driver_id uuid NOT NULL,area_terms text[] NOT NULL,start_local time NOT NULL,end_local time NOT NULL,active boolean NOT NULL,updated_by uuid NOT NULL,updated_at timestamptz DEFAULT now(),UNIQUE(branch_id,driver_id));
CREATE TABLE public.ff51_driver_ratings(id uuid PRIMARY KEY DEFAULT gen_random_uuid(),order_id uuid NOT NULL,driver_id uuid NOT NULL,stars integer NOT NULL CHECK(stars BETWEEN 1 AND 5),note text,rater_id uuid NOT NULL,rater_role text NOT NULL,UNIQUE(order_id,rater_role));
CREATE OR REPLACE FUNCTION ff_private.a10_cashier_order_visible(p_order uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE
 SET search_path TO ''
AS $function$
 SELECT EXISTS(SELECT FROM public.ff_orders o JOIN public.ff_profiles p ON p.user_id=auth.uid() AND p.active AND p.role='cashier' JOIN public.ff_user_branches u ON u.user_id=p.user_id AND u.branch_id=o.branch_id LEFT JOIN public.ff_luxe_cashier_order_desks od ON od.order_id=o.id LEFT JOIN public.ff_luxe_cashier_staff_desks sd ON sd.user_id=p.user_id WHERE o.id=p_order AND o.order_type='delivery' AND (sd.user_id IS NULL OR od.order_id IS NULL OR sd.desk_code=od.desk_code))
$function$
;
CREATE OR REPLACE FUNCTION public.ff52_admin_route_save(p_branch uuid, p_driver uuid, p_terms text[], p_start time without time zone, p_end time without time zone, p_active boolean)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
                                                                    DECLARE v_id uuid;
                                                                    BEGIN
                                                                     IF NOT EXISTS(SELECT 1 FROM public.ff_profiles WHERE user_id=auth.uid() AND role='manager' AND active) THEN
                                                                       RAISE EXCEPTION 'المدير فقط' USING ERRCODE='42501'; END IF;
                                                                        IF NOT EXISTS(SELECT 1 FROM public.ff_drivers WHERE id=p_driver AND branch_id=p_branch AND active)
                                                                         OR p_terms IS NULL OR array_length(p_terms,1) NOT BETWEEN 1 AND 20
                                                                          OR p_start IS NULL OR p_end IS NULL OR p_end<=p_start THEN
                                                                            RAISE EXCEPTION 'حدد الموصل وفرعه ومناطق التوجيه ووقت البداية والنهاية'; END IF;
                                                                             INSERT INTO public.ff52_priority_routes(branch_id,driver_id,area_terms,start_local,end_local,active,updated_by)
                                                                              VALUES(p_branch,p_driver,p_terms,p_start,p_end,p_active,auth.uid())
                                                                               ON CONFLICT(branch_id,driver_id) DO UPDATE SET area_terms=EXCLUDED.area_terms,
                                                                                start_local=EXCLUDED.start_local,end_local=EXCLUDED.end_local,
                                                                                 active=EXCLUDED.active,updated_by=EXCLUDED.updated_by,updated_at=now()
                                                                                  RETURNING id INTO v_id;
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
 INSERT INTO public.ff51_driver_ratings(order_id,driver_id,stars,note,rater_id,rater_role)
 VALUES(p_order,v_driver,p_stars,left(btrim(coalesce(p_note,'')),500),auth.uid(),v_rating_role)
 ON CONFLICT (order_id,rater_role) DO NOTHING;
 IF NOT FOUND THEN RAISE EXCEPTION 'تم تسجيل تقييم هذا الدور مسبقًا';END IF;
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
 INSERT INTO public.ff51_driver_ratings(order_id,driver_id,stars,note,rater_id,rater_role)
 VALUES(p_order,v_driver,p_stars,left(btrim(coalesce(p_note,'')),500),auth.uid(),v_role)
 ON CONFLICT (order_id,rater_role) DO NOTHING;
 IF NOT FOUND THEN RAISE EXCEPTION 'تم تسجيل تقييم هذا الدور مسبقًا';END IF;
 RETURN jsonb_build_object('saved',true,'role',v_role);
END
$function$
;
