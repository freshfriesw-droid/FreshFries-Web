-- F3/F9 D129: preserve approved staff roles, delegations and ACLs; require active Step12 session at existing entrypoints and after explicit locks.
BEGIN;
DO $guard$ BEGIN
 IF md5(pg_get_functiondef('public.ff38_admin_link_user(text,text,text,uuid)'::regprocedure)) IS DISTINCT FROM '497f2215e283e075f9e76826ce450135' THEN RAISE EXCEPTION 'unexpected ff38_admin_link_user baseline'; END IF;
 IF md5(pg_get_functiondef('public.ff38_admin_permission_audit(uuid)'::regprocedure)) IS DISTINCT FROM '9c69da282b6475a53ce49b56d1bd6f40' THEN RAISE EXCEPTION 'unexpected ff38_admin_permission_audit baseline'; END IF;
 IF md5(pg_get_functiondef('public.ff38_admin_permission_matrix(uuid)'::regprocedure)) IS DISTINCT FROM '76d1f35bca2a24b9fe24bb35d623a4e2' THEN RAISE EXCEPTION 'unexpected ff38_admin_permission_matrix baseline'; END IF;
 IF md5(pg_get_functiondef('public.ff38_admin_set_permission(uuid,text,boolean)'::regprocedure)) IS DISTINCT FROM '1e2bef32da9ed22d96d00bcaa4292834' THEN RAISE EXCEPTION 'unexpected ff38_admin_set_permission baseline'; END IF;
 IF md5(pg_get_functiondef('public.ff38_admin_staff_audit()'::regprocedure)) IS DISTINCT FROM 'ce5f86436397f3cea30ce91d4a503ec0' THEN RAISE EXCEPTION 'unexpected ff38_admin_staff_audit baseline'; END IF;
 IF md5(pg_get_functiondef('public.ff38_admin_staff_list()'::regprocedure)) IS DISTINCT FROM '01c43398111d2326d388eec0aecd2d36' THEN RAISE EXCEPTION 'unexpected ff38_admin_staff_list baseline'; END IF;
 IF md5(pg_get_functiondef('public.ff38_admin_staff_set_access(uuid,text,uuid[])'::regprocedure)) IS DISTINCT FROM '4e14dc345c1a32bbcc0345d76169c293' THEN RAISE EXCEPTION 'unexpected ff38_admin_staff_set_access baseline'; END IF;
 IF md5(pg_get_functiondef('public.ff38_admin_staff_set_active(uuid,boolean)'::regprocedure)) IS DISTINCT FROM '5c8d5a0ce56aa671f0c553c30b125a00' THEN RAISE EXCEPTION 'unexpected ff38_admin_staff_set_active baseline'; END IF;
 IF md5(pg_get_functiondef('public.ff62_assembly_set_branch(uuid,uuid,boolean)'::regprocedure)) IS DISTINCT FROM 'e6e72be537d55ed63d84a946a579109c' THEN RAISE EXCEPTION 'unexpected ff62_assembly_set_branch baseline'; END IF;
 IF md5(pg_get_functiondef('public.ff68_admin_staff_set_role(uuid,text,uuid[])'::regprocedure)) IS DISTINCT FROM '73a89193e391e7bd541c9a5718c7a025' THEN RAISE EXCEPTION 'unexpected ff68_admin_staff_set_role baseline'; END IF;
 IF md5(pg_get_functiondef('public.ff_luxe_manager_prepare_staff(text,text,text,text,text,text,integer,text,integer)'::regprocedure)) IS DISTINCT FROM '098c65e1e5ac1529c88a4105fef3205b' THEN RAISE EXCEPTION 'unexpected ff_luxe_manager_prepare_staff baseline'; END IF;
 IF md5(pg_get_functiondef('public.ff_luxe_set_cashier_desk(uuid,text)'::regprocedure)) IS DISTINCT FROM '157dc182b44727ac9b279e34aeb107c1' THEN RAISE EXCEPTION 'unexpected ff_luxe_set_cashier_desk baseline'; END IF;
END $guard$;
CREATE OR REPLACE FUNCTION public.ff38_admin_link_user(p_email text, p_name text, p_role text, p_branch uuid DEFAULT NULL::uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_user uuid;v_role text;v_result jsonb;v_branches uuid[];
BEGIN
 IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION 'جلسة غير صالحة' USING ERRCODE='42501'; END IF;
 IF NOT public.ff_is_manager() THEN RAISE EXCEPTION 'صلاحية المدير العام مطلوبة' USING ERRCODE='42501';END IF;
 SELECT u.id INTO v_user FROM auth.users u WHERE lower(u.email)=lower(btrim(coalesce(p_email,'')));
 IF v_user IS NULL OR v_user=auth.uid() THEN RAISE EXCEPTION 'استخدم تقديم طلب انضمام لاعتماد الموظف الجديد' USING ERRCODE='42501';END IF;
 PERFORM pg_advisory_xact_lock(hashtext('ff38-user-'||v_user::text));
 IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION 'جلسة غير صالحة' USING ERRCODE='42501'; END IF;
 SELECT role INTO v_role FROM public.ff_profiles WHERE user_id=v_user AND active FOR UPDATE;
 IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION 'جلسة غير صالحة' USING ERRCODE='42501'; END IF;
 IF v_role IS NULL OR v_role='manager' THEN RAISE EXCEPTION 'يجب اعتماد الموظف أولًا عبر طلب الانضمام أو إدارة الحسابات القائمة' USING ERRCODE='42501';END IF;
 IF p_role IS NULL OR p_role NOT IN ('driver','customer_service','cashier','supervisor','burger_kitchen') OR length(btrim(coalesce(p_name,''))) NOT BETWEEN 2 AND 150 THEN
 RAISE EXCEPTION 'الاسم أو الدور غير صالح' USING ERRCODE='22023';END IF;
 v_branches:=CASE WHEN p_role IN ('driver','cashier','burger_kitchen') THEN ARRAY[p_branch] ELSE ARRAY[]::uuid[] END;
 IF p_role IN ('customer_service','supervisor') AND p_branch IS NOT NULL THEN RAISE EXCEPTION 'الدور مركزي' USING ERRCODE='22023';END IF;
 v_result:=public.ff68_admin_staff_set_role(v_user,p_role,v_branches);
 UPDATE public.ff_profiles SET display_name=btrim(p_name) WHERE user_id=v_user;
 UPDATE public.ff_drivers SET name=btrim(p_name) WHERE id=(SELECT driver_id FROM public.ff38_driver_links WHERE user_id=v_user);
 INSERT INTO public.ff_audit_log(actor_id,action,entity_type,entity_id,branch_id,details)
 VALUES(auth.uid(),'a05_existing_staff_relinked','employee',v_user::text,p_branch,jsonb_build_object('old_role',v_role,'role',p_role));
 RETURN v_result||jsonb_build_object('linked',true,'user_id',v_user);
END $function$
;
CREATE OR REPLACE FUNCTION public.ff38_admin_permission_audit(p_user uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
                                                                                                    BEGIN
 IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION 'جلسة غير صالحة' USING ERRCODE='42501'; END IF;
                                                                                                     IF auth.uid() IS NULL OR NOT EXISTS(SELECT 1 FROM public.ff_profiles WHERE user_id=auth.uid() AND role='manager' AND active=true)
                                                                                                      THEN RAISE EXCEPTION 'صلاحية المدير العام مطلوبة' USING ERRCODE='42501'; END IF;
                                                                                                       RETURN COALESCE((SELECT pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
                                                                                                        'actor_id',actor_id,'permission_key',permission_key,'old_override',old_override,
                                                                                                         'new_override',new_override,'changed_at',changed_at) ORDER BY changed_at DESC)
                                                                                                          FROM (SELECT actor_id,permission_key,old_override,new_override,changed_at
                                                                                                           FROM public.ff38_staff_permission_audit WHERE target_user_id=p_user ORDER BY changed_at DESC LIMIT 40) x),'[]'::jsonb);
                                                                                                           END $function$
;
CREATE OR REPLACE FUNCTION public.ff38_admin_permission_matrix(p_user uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
                                                           DECLARE v_role text;
                                                           BEGIN
 IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION 'جلسة غير صالحة' USING ERRCODE='42501'; END IF;
                                                            IF auth.uid() IS NULL OR NOT EXISTS(SELECT 1 FROM public.ff_profiles WHERE user_id=auth.uid() AND role='manager' AND active=true)
                                                             THEN RAISE EXCEPTION 'صلاحية المدير العام مطلوبة' USING ERRCODE='42501'; END IF;
                                                              SELECT role INTO v_role FROM public.ff_profiles WHERE user_id=p_user;
                                                               IF v_role IS NULL THEN RAISE EXCEPTION 'الموظف غير موجود'; END IF;
                                                                RETURN COALESCE((SELECT pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
                                                                  'key',d.permission_key,'default_allowed',d.allowed,'override',o.allowed,
                                                                    'effective',COALESCE(o.allowed,d.allowed),'role',v_role
                                                                     ) ORDER BY d.permission_key)
                                                                      FROM public.ff38_role_permission_defaults d
                                                                       LEFT JOIN public.ff38_staff_permission_overrides o ON o.user_id=p_user AND o.permission_key=d.permission_key
                                                                        WHERE d.role=v_role),'[]'::jsonb);
                                                                        END $function$
;
CREATE OR REPLACE FUNCTION public.ff38_admin_set_permission(p_user uuid, p_key text, p_override boolean)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
                                                                        DECLARE v_role text;v_old boolean;v_existing boolean;
                                                                        BEGIN
 IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION 'جلسة غير صالحة' USING ERRCODE='42501'; END IF;
                                                                         IF auth.uid() IS NULL OR NOT EXISTS(SELECT 1 FROM public.ff_profiles WHERE user_id=auth.uid() AND role='manager' AND active=true)
                                                                          THEN RAISE EXCEPTION 'صلاحية المدير العام مطلوبة' USING ERRCODE='42501'; END IF;
                                                                           IF p_user=auth.uid() THEN RAISE EXCEPTION 'لا يمكنك تعديل صلاحيات حسابك'; END IF;
                                                                            SELECT role INTO v_role FROM public.ff_profiles WHERE user_id=p_user FOR UPDATE;
 IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION 'جلسة غير صالحة' USING ERRCODE='42501'; END IF;
                                                                             IF NOT FOUND OR v_role='manager' THEN RAISE EXCEPTION 'لا يمكن تعديل حساب المدير العام أو حساب غير موجود'; END IF;
                                                                              IF NOT EXISTS(SELECT 1 FROM public.ff38_role_permission_defaults WHERE role=v_role AND permission_key=p_key)
                                                                               THEN RAISE EXCEPTION 'الصلاحية غير متاحة لهذا الدور'; END IF;
                                                                                SELECT allowed INTO v_old FROM public.ff38_staff_permission_overrides
                                                                                 WHERE user_id=p_user AND permission_key=p_key;
                                                                                  v_existing:=FOUND;
                                                                                   IF p_override IS NULL THEN
                                                                                     DELETE FROM public.ff38_staff_permission_overrides WHERE user_id=p_user AND permission_key=p_key;
                                                                                      ELSE
                                                                                        INSERT INTO public.ff38_staff_permission_overrides(user_id,permission_key,allowed,updated_by)
                                                                                          VALUES(p_user,p_key,p_override,auth.uid())
                                                                                            ON CONFLICT(user_id,permission_key) DO UPDATE SET allowed=EXCLUDED.allowed,updated_by=EXCLUDED.updated_by,updated_at=now();
                                                                                             END IF;
                                                                                              IF (v_existing AND p_override IS NULL) OR (NOT v_existing AND p_override IS NOT NULL) OR (v_existing AND v_old IS DISTINCT FROM p_override) THEN
                                                                                                INSERT INTO public.ff38_staff_permission_audit(actor_id,target_user_id,permission_key,old_override,new_override)
                                                                                                  VALUES(auth.uid(),p_user,p_key,v_old,p_override);
                                                                                                   END IF;
                                                                                                    RETURN pg_catalog.jsonb_build_object('saved',true,'permission',p_key,'override',p_override);
                                                                                                    END $function$
;
CREATE OR REPLACE FUNCTION public.ff38_admin_staff_audit()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
                                                                BEGIN
 IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION 'جلسة غير صالحة' USING ERRCODE='42501'; END IF;
                                                                 IF auth.uid() IS NULL OR NOT EXISTS (SELECT 1 FROM public.ff_profiles WHERE user_id=auth.uid() AND role='manager' AND active=true) THEN
                                                                   RAISE EXCEPTION 'صلاحية المدير العام مطلوبة' USING ERRCODE='42501';
                                                                    END IF;
                                                                     RETURN COALESCE((SELECT pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object('actor_id',x.actor_id,'target_user_id',x.target_user_id,'action',x.action,'old_data',x.old_data,'new_data',x.new_data,'created_at',x.created_at) ORDER BY x.created_at DESC) FROM (SELECT * FROM public.ff38_staff_admin_audit ORDER BY created_at DESC LIMIT 100) x),'[]'::jsonb);
                                                                     END; $function$
;
CREATE OR REPLACE FUNCTION public.ff38_admin_staff_list()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
 IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION 'جلسة غير صالحة' USING ERRCODE='42501'; END IF;
 IF auth.uid() IS NULL OR NOT EXISTS (SELECT 1 FROM public.ff_profiles WHERE user_id=auth.uid() AND role='manager' AND active=true) THEN RAISE EXCEPTION 'صلاحية المدير العام مطلوبة' USING ERRCODE='42501'; END IF;
  RETURN coalesce((SELECT pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
    'user_id',p.user_id,'name',p.display_name,'role',p.role,'active',p.active,
      'branches',CASE WHEN p.role='driver' THEN coalesce((SELECT pg_catalog.jsonb_agg(d.branch_id) FROM public.ff_drivers d WHERE d.id=dl.driver_id),'[]'::jsonb)
         ELSE coalesce((SELECT pg_catalog.jsonb_agg(ub.branch_id) FROM public.ff_user_branches ub WHERE ub.user_id=p.user_id),'[]'::jsonb) END,
           'driver_id',dl.driver_id
            ) ORDER BY p.display_name) FROM public.ff_profiles p LEFT JOIN public.ff38_driver_links dl ON dl.user_id=p.user_id),'[]'::jsonb);
            END; $function$
;
CREATE OR REPLACE FUNCTION public.ff38_admin_staff_set_access(p_user uuid, p_role text, p_branches uuid[] DEFAULT ARRAY[]::uuid[])
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
 v_old public.ff_profiles%ROWTYPE;
  v_driver uuid;
   v_old_branch uuid;
    v_old_branches jsonb;
     v_new_branches jsonb;
      v_branch uuid;
       v_tasks integer;
        v_offers integer;
         v_conversion boolean;
         BEGIN
 IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION 'جلسة غير صالحة' USING ERRCODE='42501'; END IF;
          IF auth.uid() IS NULL OR NOT EXISTS (
            SELECT 1 FROM public.ff_profiles WHERE user_id=auth.uid() AND role='manager' AND active=true
             ) THEN RAISE EXCEPTION 'صلاحية المدير العام مطلوبة' USING ERRCODE='42501'; END IF;
              IF p_user IS NULL OR p_role IS NULL OR p_role NOT IN ('customer_service','cashier','supervisor','driver','burger_kitchen') THEN
                RAISE EXCEPTION 'الموظف أو الدور غير صالح'; END IF;
                 IF p_user=auth.uid() THEN RAISE EXCEPTION 'لا يمكنك تعديل دور حسابك'; END IF;
                  PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtext('ff38-user-'||p_user::text));
 IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION 'جلسة غير صالحة' USING ERRCODE='42501'; END IF;
                   SELECT * INTO v_old FROM public.ff_profiles WHERE user_id=p_user FOR UPDATE;
 IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION 'جلسة غير صالحة' USING ERRCODE='42501'; END IF;
                    IF NOT FOUND THEN RAISE EXCEPTION 'حساب الموظف غير موجود'; END IF;
                     IF v_old.role='manager' THEN RAISE EXCEPTION 'لا يمكن تعديل حساب المدير العام'; END IF;
                      IF NOT v_old.active THEN RAISE EXCEPTION 'فعّل حساب الموظف أولًا قبل تغيير دوره'; END IF;
                       IF p_role='driver' AND coalesce(pg_catalog.array_length(p_branches,1),0)<>1 THEN
                         RAISE EXCEPTION 'اختر فرعًا واحدًا فقط للموصل'; END IF;
                          IF p_role='cashier' AND coalesce(pg_catalog.array_length(p_branches,1),0)<1 THEN
                            RAISE EXCEPTION 'اختر فرعًا واحدًا على الأقل للكاشير'; END IF;
                             IF p_role='burger_kitchen' AND coalesce(pg_catalog.array_length(p_branches,1),0)<>1 THEN
    RAISE EXCEPTION 'اختر فرعًا واحدًا فقط لقسم البرجر'; END IF;
   IF p_role IN ('customer_service','supervisor') AND coalesce(pg_catalog.array_length(p_branches,1),0)>0 THEN
                               RAISE EXCEPTION 'هذا الدور مركزي ولا يحتاج تحديد فروع'; END IF;
                                IF EXISTS (SELECT 1 FROM pg_catalog.unnest(p_branches) x WHERE x IS NULL OR NOT EXISTS (
                                  SELECT 1 FROM public.ff_branches b WHERE b.id=x AND b.active=true)) THEN
                                    RAISE EXCEPTION 'فرع غير موجود أو غير نشط'; END IF;
                                     SELECT coalesce(pg_catalog.jsonb_agg(branch_id ORDER BY branch_id),'[]'::jsonb)
                                      INTO v_old_branches FROM public.ff_user_branches WHERE user_id=p_user;
                                       SELECT l.driver_id INTO v_driver FROM public.ff38_driver_links l WHERE l.user_id=p_user FOR UPDATE;
 IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION 'جلسة غير صالحة' USING ERRCODE='42501'; END IF;
                                        IF v_old.role='driver' AND v_driver IS NULL THEN
                                          RAISE EXCEPTION 'حساب الموصل لا يرتبط بسجل موصل، يلزم إصلاح الربط أولًا'; END IF;
                                           IF v_driver IS NOT NULL THEN
                                             PERFORM 1 FROM public.ff38_driver_presence WHERE driver_id=v_driver FOR UPDATE;
 IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION 'جلسة غير صالحة' USING ERRCODE='42501'; END IF;
                                               SELECT d.branch_id INTO v_old_branch FROM public.ff_drivers d WHERE d.id=v_driver FOR UPDATE;
 IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION 'جلسة غير صالحة' USING ERRCODE='42501'; END IF;
                                                 -- Check active work before any driver role conversion or branch transfer.
                                                   IF p_role<>'driver' OR v_old_branch IS DISTINCT FROM p_branches[1] THEN
                                                      SELECT count(*) INTO v_tasks FROM public.ff38_delivery_tasks t
                                                          JOIN public.ff_orders o ON o.id=t.order_id
                                                              WHERE t.driver_id=v_driver AND t.delivered_at IS NULL
                                                                    AND t.phase IS DISTINCT FROM 'delivered'
                                                                          AND o.status NOT IN ('delivered','cancelled','reservation_completed');
                                                                             SELECT count(*) INTO v_offers FROM public.ff38_dispatch_offers f
                                                                                 WHERE f.driver_id=v_driver AND f.status='offered' AND f.expires_at>now();
                                                                                    IF v_tasks>0 OR v_offers>0 THEN
                                                                                        RAISE EXCEPTION 'لا يمكن تحويل الموصل أو تغيير فرعه قبل إنهاء طلباته وعروضه النشطة'; END IF;
                                                                                          END IF;
                                                                                           END IF;
                                                                                            v_conversion := (v_old.role='driver') IS DISTINCT FROM (p_role='driver');
                                                                                             -- Lock target branch driver allocation during driver creation.
                                                                                              IF p_role='driver' AND v_driver IS NULL THEN
                                                                                                v_branch:=p_branches[1];
                                                                                                  PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtext('ff38-branch-rr-'||v_branch::text));
 IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION 'جلسة غير صالحة' USING ERRCODE='42501'; END IF;
                                                                                                    INSERT INTO public.ff_drivers(name,branch_id,status,active,sort_order)
                                                                                                      VALUES(v_old.display_name,v_branch,'ready',true,100) RETURNING id INTO v_driver;
                                                                                                        INSERT INTO public.ff38_driver_links(user_id,driver_id) VALUES(p_user,v_driver);
                                                                                                          INSERT INTO public.ff38_driver_presence(driver_id) VALUES(v_driver) ON CONFLICT DO NOTHING;
                                                                                                           ELSIF p_role='driver' AND v_driver IS NOT NULL THEN
                                                                                                             UPDATE public.ff_drivers SET branch_id=p_branches[1],active=true,name=v_old.display_name WHERE id=v_driver;
                                                                                                              ELSIF p_role<>'driver' AND v_driver IS NOT NULL THEN
                                                                                                                -- Preserve driver history; deactivate historical driver and unlink only the user mapping.
                                                                                                                  UPDATE public.ff38_driver_presence SET state='offline',checked_out_at=now(),updated_at=now() WHERE driver_id=v_driver;
                                                                                                                    UPDATE public.ff_drivers SET active=false WHERE id=v_driver;
                                                                                                                      DELETE FROM public.ff38_driver_links WHERE user_id=p_user;
                                                                                                                       END IF;
                                                                                                                        UPDATE public.ff_profiles SET role=p_role WHERE user_id=p_user;
                                                                                                                         DELETE FROM public.ff_user_branches WHERE user_id=p_user;
                                                                                                                          IF p_role IN ('cashier','burger_kitchen') THEN
                                                                                                                            INSERT INTO public.ff_user_branches(user_id,branch_id)
                                                                                                                              SELECT p_user,x FROM (SELECT DISTINCT pg_catalog.unnest(p_branches) x) s;
                                                                                                                               END IF;
                                                                                                                                SELECT coalesce(pg_catalog.jsonb_agg(branch_id ORDER BY branch_id),'[]'::jsonb)
                                                                                                                                 INTO v_new_branches FROM public.ff_user_branches WHERE user_id=p_user;
                                                                                                                                  
 WITH removed AS (
 DELETE FROM public.ff_luxe_cashier_staff_desks sd WHERE sd.user_id=p_user
 AND (p_role<>'cashier' OR NOT EXISTS(
 SELECT 1 FROM public.ff_luxe_cashier_desks d JOIN public.ff_user_branches ub ON ub.branch_id=d.branch_id
 WHERE d.code=sd.desk_code AND d.active AND ub.user_id=p_user))
 RETURNING desk_code)
 INSERT INTO public.ff_audit_log(actor_id,action,entity_type,entity_id,details)
 SELECT auth.uid(),'a05_cashier_desk_reset','employee',p_user,jsonb_build_object('old_desk',desk_code,'new_role',p_role) FROM removed;
 INSERT INTO public.ff38_staff_admin_audit(actor_id,target_user_id,action,old_data,new_data)
                                                                                                                                   VALUES(auth.uid(),p_user,'set_access',
                                                                                                                                     pg_catalog.jsonb_build_object('role',v_old.role,'branches',v_old_branches,'driver_id',CASE WHEN v_old.role='driver' THEN v_driver ELSE NULL END),
                                                                                                                                       pg_catalog.jsonb_build_object('role',p_role,'branches',v_new_branches,'driver_id',CASE WHEN p_role='driver' THEN v_driver ELSE NULL END,'driver_branch',CASE WHEN p_role='driver' THEN p_branches[1] ELSE NULL END));
                                                                                                                                        RETURN pg_catalog.jsonb_build_object('changed',true,'role',p_role,'branches',v_new_branches,'driver_id',CASE WHEN p_role='driver' THEN v_driver ELSE NULL END,'converted',v_conversion);
                                                                                                                                        END; $function$
;
CREATE OR REPLACE FUNCTION public.ff38_admin_staff_set_active(p_user uuid, p_active boolean)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
                   DECLARE v_profile public.ff_profiles%ROWTYPE; v_driver uuid; v_tasks int; v_offers int;
                   BEGIN
 IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION 'جلسة غير صالحة' USING ERRCODE='42501'; END IF;
                    IF auth.uid() IS NULL OR NOT EXISTS (SELECT 1 FROM public.ff_profiles WHERE user_id=auth.uid() AND role='manager' AND active=true) THEN
                      RAISE EXCEPTION 'صلاحية المدير العام مطلوبة' USING ERRCODE='42501';
                       END IF;
                        IF p_user IS NULL OR p_active IS NULL THEN RAISE EXCEPTION 'معرّف الموظف والحالة مطلوبان'; END IF;
                         IF p_user=auth.uid() AND p_active=false THEN RAISE EXCEPTION 'لا يمكنك تعطيل حسابك أثناء استخدامه'; END IF;
                          PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtext('ff38-user-'||p_user::text));
 IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION 'جلسة غير صالحة' USING ERRCODE='42501'; END IF;
                           SELECT * INTO v_profile FROM public.ff_profiles WHERE user_id=p_user FOR UPDATE;
 IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION 'جلسة غير صالحة' USING ERRCODE='42501'; END IF;
                            IF NOT FOUND THEN RAISE EXCEPTION 'حساب الموظف غير موجود'; END IF;
                             IF v_profile.role='manager' THEN RAISE EXCEPTION 'لا يمكن تغيير حالة حساب المدير من هذه الشاشة'; END IF;
                              IF v_profile.active=p_active THEN RETURN pg_catalog.jsonb_build_object('changed',false,'active',p_active); END IF;
                               SELECT driver_id INTO v_driver FROM public.ff38_driver_links WHERE user_id=p_user;
                                IF v_driver IS NOT NULL AND p_active=false THEN
                                  SELECT count(*) INTO v_tasks FROM public.ff38_delivery_tasks t JOIN public.ff_orders o ON o.id=t.order_id
                                     WHERE t.driver_id=v_driver AND t.delivered_at IS NULL AND t.phase IS DISTINCT FROM 'delivered'
                                         AND o.status NOT IN ('delivered','cancelled','reservation_completed');
                                           SELECT count(*) INTO v_offers FROM public.ff38_dispatch_offers
                                              WHERE driver_id=v_driver AND status='offered' AND expires_at>now();
                                                IF v_tasks>0 OR v_offers>0 THEN RAISE EXCEPTION 'لا يمكن تعطيل الموصل قبل إنهاء طلباته وعروضه النشطة'; END IF;
                                                 END IF;
                                                  UPDATE public.ff_profiles SET active=p_active WHERE user_id=p_user;
                                                   IF v_driver IS NOT NULL THEN
                                                     UPDATE public.ff_drivers SET active=p_active WHERE id=v_driver;
                                                       IF p_active=false THEN
                                                          UPDATE public.ff38_driver_presence SET state='offline',checked_out_at=now(),updated_at=now() WHERE driver_id=v_driver;
                                                            END IF;
                                                             END IF;
                                                              INSERT INTO public.ff38_staff_admin_audit(actor_id,target_user_id,action,old_data,new_data)
                                                               VALUES(auth.uid(),p_user,'set_active',pg_catalog.jsonb_build_object('active',v_profile.active),pg_catalog.jsonb_build_object('active',p_active));
                                                                RETURN pg_catalog.jsonb_build_object('changed',true,'active',p_active);
                                                                END; $function$
;
CREATE OR REPLACE FUNCTION public.ff62_assembly_set_branch(p_user uuid, p_branch uuid, p_enabled boolean)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
                                                                                                                   DECLARE v_actor uuid:=auth.uid();v_old jsonb;
                                                                                                                   BEGIN
 IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION 'جلسة غير صالحة' USING ERRCODE='42501'; END IF;
                                                                                                                    IF NOT public.ff_is_manager() THEN RAISE EXCEPTION 'صلاحية المدير العام مطلوبة' USING ERRCODE='42501'; END IF;
                                                                                                                     IF p_enabled IS NULL OR p_user IS NULL OR p_user=v_actor OR p_branch IS NULL THEN
                                                                                                                        RAISE EXCEPTION 'بيانات التجميع غير صالحة' USING ERRCODE='22023'; END IF;
                                                                                                                         PERFORM 1 FROM public.ff_profiles WHERE user_id=p_user AND role='assembly' FOR UPDATE;
 IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION 'جلسة غير صالحة' USING ERRCODE='42501'; END IF;
                                                                                                                          IF NOT FOUND THEN RAISE EXCEPTION 'هذا الموظف ليس في دور نقطة التجميع'; END IF;
                                                                                                                           IF NOT EXISTS (SELECT 1 FROM public.ff_branches WHERE id=p_branch AND active) THEN
                                                                                                                              RAISE EXCEPTION 'الفرع غير نشط أو غير موجود'; END IF;
                                                                                                                               SELECT coalesce(pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object('branch',branch_id,'enabled',enabled)),'[]'::jsonb)
                                                                                                                                INTO v_old FROM public.ff_v9_assembly_access WHERE user_id=p_user;
                                                                                                                                 -- Disable ALL previous grants before setting precisely one new branch.
                                                                                                                                  UPDATE public.ff_v9_assembly_access SET enabled=false WHERE user_id=p_user;
                                                                                                                                   DELETE FROM public.ff_user_branches WHERE user_id=p_user;
                                                                                                                                    IF p_enabled THEN
                                                                                                                                       INSERT INTO public.ff_user_branches(user_id,branch_id) VALUES(p_user,p_branch);
                                                                                                                                          INSERT INTO public.ff_v9_assembly_access(user_id,branch_id,enabled,granted_by)
                                                                                                                                             VALUES(p_user,p_branch,true,v_actor)
                                                                                                                                                ON CONFLICT (user_id,branch_id) DO UPDATE SET enabled=true,granted_by=v_actor,granted_at=now();
                                                                                                                                                 END IF;
                                                                                                                                                  INSERT INTO public.ff_audit_log(actor_id,action,entity_type,entity_id,branch_id,details)
                                                                                                                                                   VALUES(v_actor,'ff62_assembly_access_changed','employee',p_user::text,p_branch,
                                                                                                                                                      pg_catalog.jsonb_build_object('previous',v_old,'enabled',p_enabled,'branch',p_branch));
                                                                                                                                                       RETURN pg_catalog.jsonb_build_object('saved',true,'enabled',p_enabled,'branch',p_branch);
                                                                                                                                                       END $function$
;
CREATE OR REPLACE FUNCTION public.ff68_admin_staff_set_role(p_user uuid, p_role text, p_branches uuid[] DEFAULT ARRAY[]::uuid[])
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
                                                                                                                   DECLARE v_old_role text; v_branch uuid; v_result jsonb;
                                                                                                                   BEGIN
 IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION 'جلسة غير صالحة' USING ERRCODE='42501'; END IF;
                                                                                                                    IF NOT public.ff_is_manager() THEN RAISE EXCEPTION 'صلاحية المدير العام مطلوبة' USING ERRCODE='42501'; END IF;
                                                                                                                     IF p_user IS NULL OR p_user=auth.uid() OR p_role NOT IN ('assembly','driver','cashier','supervisor','customer_service','burger_kitchen')
                                                                                                                      THEN RAISE EXCEPTION 'طلب تعديل الدور غير صالح' USING ERRCODE='22023'; END IF;
                                                                                                                       PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtext('ff38-user-'||p_user::text));
 IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION 'جلسة غير صالحة' USING ERRCODE='42501'; END IF;
 SELECT role INTO v_old_role FROM public.ff_profiles WHERE user_id=p_user AND active=true FOR UPDATE;
 IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION 'جلسة غير صالحة' USING ERRCODE='42501'; END IF;
                                                                                                                        IF v_old_role IS NULL OR v_old_role='manager' THEN RAISE EXCEPTION 'الموظف غير موجود أو غير نشط أو حساب مدير'; END IF;
                                                                                                                         IF p_role='assembly' THEN
                                                                                                                            IF COALESCE(pg_catalog.array_length(p_branches,1),0)<>1
                                                                                                                               THEN RAISE EXCEPTION 'نقطة التجميع يجب ربطها بفرع واحد فقط'; END IF;
                                                                                                                                  v_branch:=p_branches[1];
                                                                                                                                     IF v_branch IS NULL OR NOT EXISTS (SELECT 1 FROM public.ff_branches WHERE id=v_branch AND active=true)
                                                                                                                                        THEN RAISE EXCEPTION 'الفرع غير صالح أو غير نشط'; END IF;
                                                                                                                                           IF v_old_role='assembly' THEN
                                                                                                                                                RETURN public.ff62_assembly_set_branch(p_user,v_branch,true);
                                                                                                                                                   END IF;
                                                                                                                                                      -- Reuse the existing manager-only conversion for driver safety checks,
                                                                                                                                                         -- removal of old driver assignments, and individual permission reset.
                                                                                                                                                            PERFORM public.ff38_admin_staff_set_access(p_user,'cashier',ARRAY[v_branch]);
                                                                                                                                                               UPDATE public.ff_profiles SET role='assembly' WHERE user_id=p_user;
 -- The intermediate cashier conversion can retain a same-branch desk. Clear it on the final assembly role and audit the scope removal.
 WITH removed AS (
  DELETE FROM public.ff_luxe_cashier_staff_desks sd WHERE sd.user_id=p_user RETURNING desk_code
 ) INSERT INTO public.ff_audit_log(actor_id,action,entity_type,entity_id,details)
 SELECT auth.uid(),'a05_cashier_desk_reset','employee',p_user,pg_catalog.jsonb_build_object('old_desk',desk_code,'new_role','assembly') FROM removed;
                                                                                                                                                                  UPDATE public.ff_v9_assembly_access SET enabled=false WHERE user_id=p_user;
                                                                                                                                                                     DELETE FROM public.ff_user_branches WHERE user_id=p_user;
                                                                                                                                                                        INSERT INTO public.ff_user_branches(user_id,branch_id) VALUES(p_user,v_branch);
                                                                                                                                                                           INSERT INTO public.ff_v9_assembly_access(user_id,branch_id,enabled,granted_by)
                                                                                                                                                                              VALUES(p_user,v_branch,true,auth.uid())
                                                                                                                                                                                 ON CONFLICT (user_id,branch_id) DO UPDATE SET enabled=true,granted_by=auth.uid(),granted_at=now();
                                                                                                                                                                                  ELSE
                                                                                                                                                                                     IF v_old_role='assembly' THEN
                                                                                                                                                                                           -- Revoke special assembly access before changing back to an ordinary role.
                                                                                                                                                                                                 UPDATE public.ff_v9_assembly_access SET enabled=false WHERE user_id=p_user;
                                                                                                                                                                                                    END IF;
                                                                                                                                                                                                       v_result:=public.ff38_admin_staff_set_access(p_user,p_role,p_branches);
                                                                                                                                                                                                          RETURN v_result;
                                                                                                                                                                                                           END IF;
                                                                                                                                                                                                            INSERT INTO public.ff_audit_log(actor_id,action,entity_type,entity_id,branch_id,details)
                                                                                                                                                                                                             VALUES(auth.uid(),'ff68_staff_assembly_role','employee',p_user::text,v_branch,
                                                                                                                                                                                                                pg_catalog.jsonb_build_object('old_role',v_old_role,'new_role',p_role,'branch',v_branch));
                                                                                                                                                                                                                 RETURN pg_catalog.jsonb_build_object('saved',true,'role',p_role,'branch',v_branch);
                                                                                                                                                                                                                 END;
                                                                                                                                                                                                                 $function$
;
CREATE OR REPLACE FUNCTION public.ff_luxe_manager_prepare_staff(p_name text, p_phone text, p_email text, p_role text, p_qualification text, p_address text, p_age integer, p_marital text, p_experience integer DEFAULT NULL::integer)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_actor uuid:=auth.uid();v_id uuid;v_name text;v_phone text;v_email text;
BEGIN
 IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION 'جلسة غير صالحة' USING ERRCODE='42501'; END IF;
 IF v_actor IS NULL OR NOT EXISTS(
  SELECT 1 FROM public.ff_profiles p
  WHERE p.user_id=v_actor AND p.role='manager' AND p.active
 ) THEN RAISE EXCEPTION 'إضافة موظف جديد مخصصة للمدير العام فقط' USING ERRCODE='42501'; END IF;
 v_name:=regexp_replace(btrim(coalesce(p_name,'')),'\s+',' ','g');
 v_phone:=regexp_replace(coalesce(p_phone,''),'[^0-9]','','g');
 IF left(v_phone,2)='00' THEN v_phone:=substr(v_phone,3); END IF;
 IF length(v_phone)=9 AND left(v_phone,1)='7' THEN v_phone:='967'||v_phone; END IF;
 v_email:=nullif(lower(btrim(coalesce(p_email,''))),'');
 IF length(v_name)<3 OR length(v_name)>150 OR array_length(regexp_split_to_array(v_name,'\s+'),1)<2
 THEN RAISE EXCEPTION 'اسم الموظف ثنائي على الأقل'; END IF;
 IF v_phone !~ '^9677[0-9]{8}$' AND v_phone !~ '^[1-9][0-9]{7,14}$'
 THEN RAISE EXCEPTION 'رقم الهاتف غير صحيح'; END IF;
 IF v_email IS NOT NULL AND (length(v_email)>254 OR v_email !~ '^[^[:space:]@]+@[^[:space:]@]+\.[^[:space:]@]+$')
 THEN RAISE EXCEPTION 'البريد الإلكتروني غير صالح'; END IF;
 IF p_role NOT IN ('driver','cashier','customer_service','supervisor','assembly','burger_kitchen')
 THEN RAISE EXCEPTION 'الوظيفة غير صحيحة'; END IF;
 IF length(btrim(coalesce(p_qualification,''))) NOT BETWEEN 2 AND 150
 OR length(btrim(coalesce(p_address,''))) NOT BETWEEN 5 AND 240
 OR p_age NOT BETWEEN 16 AND 90
 OR p_marital NOT IN ('single','married','other','prefer_not_say')
 OR (p_experience IS NOT NULL AND p_experience NOT BETWEEN 0 AND 60)
 THEN RAISE EXCEPTION 'راجع المؤهل والعنوان والعمر والحالة الاجتماعية'; END IF;
 -- Avoid creating pending duplicates for existing employees or pending applicants.
 IF EXISTS (
  SELECT 1 FROM auth.users u
  WHERE regexp_replace(coalesce(u.phone,''),'[^0-9]','','g')=v_phone
    OR (v_email IS NOT NULL AND lower(u.email)=v_email)
 ) THEN RAISE EXCEPTION 'يوجد حساب دخول مسجل بهذا الهاتف أو البريد؛ استخدم إدارة الحسابات بدل إنشاء حساب جديد'; END IF;
 IF EXISTS (
  SELECT 1 FROM public.ff61_employee_applications a
  WHERE a.status='pending' AND
   (regexp_replace(a.phone,'[^0-9]','','g')=v_phone
     OR (v_email IS NOT NULL AND lower(a.email)=v_email))
 ) THEN RAISE EXCEPTION 'يوجد طلب انضمام معلّق لهذا الموظف؛ اعتمد الطلب الموجود أولًا'; END IF;
 INSERT INTO public.ff61_employee_applications(
  full_name,phone,email,qualification,address,age_years,marital_status,
  requested_role,experience_years,applicant_message,status
 ) VALUES(
  v_name,'+'||v_phone,v_email,btrim(p_qualification),btrim(p_address),p_age,p_marital,
  p_role,p_experience,'إنشاء حساب مباشرة بواسطة المدير العام من إدارة الموظفين','pending'
 ) RETURNING id INTO v_id;
 INSERT INTO public.ff_audit_log(actor_id,action,entity_type,entity_id,details)
 VALUES(v_actor,'manager_prepared_employee','employee_application',v_id::text,
        jsonb_build_object('name',v_name,'role',p_role,'direct_create',true));
 RETURN jsonb_build_object('ok',true,'application_id',v_id,'phone','+'||v_phone);
END;
$function$
;
CREATE OR REPLACE FUNCTION public.ff_luxe_set_cashier_desk(p_user uuid, p_desk text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare b uuid;nm text;role_ text;allowed boolean:=false;
begin
 IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION 'جلسة غير صالحة' USING ERRCODE='42501'; END IF;
 if auth.uid() is null then
   raise exception 'يجب تسجيل الدخول' using errcode='42501';
 end if;
 select p.role into role_ from public.ff_profiles p
 where p.user_id=auth.uid() and p.active;
 select exists (
  select 1 from public.ff61_application_delegations d
  where d.user_id=auth.uid() and d.may_approve AND EXISTS(
 SELECT 1 FROM public.ff61_employee_applications a WHERE a.approved_user_id=p_user AND a.status='approved' AND a.approved_role='cashier' AND a.decided_by=auth.uid() AND a.decided_at>now()-interval '10 minutes'
 )
 ) into allowed;
 if role_ is null or (role_ <> 'manager' and not coalesce(allowed,false)) then
   raise exception 'إسناد وجهة الكاشير غير مصرح به' using errcode='42501';
 end if;
 if not exists(select 1 from public.ff_profiles p where p.user_id=p_user and p.active and p.role='cashier') then
   raise exception 'يجب أن يكون الحساب كاشيرًا نشطًا';
 end if;
 select d.branch_id,d.label into b,nm from public.ff_luxe_cashier_desks d
 where d.code=p_desk and d.active;
 if not found then raise exception 'وجهة الكاشير غير موجودة'; end if;
 if not exists (
  select 1 from public.ff_user_branches ub where ub.user_id=p_user and ub.branch_id=b
 ) then raise exception 'الكاشير غير مرتبط بفرع التوصيل لهذه الوجهة'; end if;
 insert into public.ff_luxe_cashier_staff_desks(user_id,desk_code,assigned_by,assigned_at)
 values(p_user,p_desk,auth.uid(),now())
 on conflict(user_id) do update
 set desk_code=excluded.desk_code,assigned_by=excluded.assigned_by,assigned_at=excluded.assigned_at;
 insert into public.ff_audit_log(actor_id,action,entity_type,entity_id,details)
 values(auth.uid(),'cashier_desk_changed','employee',p_user,
  jsonb_build_object('desk',p_desk,'desk_name',nm))
 on conflict do nothing;
 return jsonb_build_object('ok',true,'desk',p_desk,'label',nm);
end;
$function$
;
COMMIT;
