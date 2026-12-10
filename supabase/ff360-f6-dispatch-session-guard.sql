-- F6: Preserve existing dispatch rules and ACLs; require the approved active-session gate.
BEGIN;
DO $baseline$ BEGIN
 IF md5(pg_get_functiondef('public.ff38_sweep_offers()'::regprocedure)) IS DISTINCT FROM '36fd517f82f038da76e1f25cff096435' THEN RAISE EXCEPTION 'Unexpected dispatch baseline: public.ff38_sweep_offers()'; END IF;
 IF md5(pg_get_functiondef('public.ff60_manual_reoffer(uuid,uuid,text)'::regprocedure)) IS DISTINCT FROM '7099c54337b70b9996c33df777f1ddf3' THEN RAISE EXCEPTION 'Unexpected dispatch baseline: public.ff60_manual_reoffer(uuid,uuid,text)'; END IF;
 IF md5(pg_get_functiondef('public.ff60_read_policy()'::regprocedure)) IS DISTINCT FROM '579ae0fd29317ad3070b85ffe915e5fc' THEN RAISE EXCEPTION 'Unexpected dispatch baseline: public.ff60_read_policy()'; END IF;
 IF md5(pg_get_functiondef('public.ff60_set_policy(integer,integer)'::regprocedure)) IS DISTINCT FROM '3d54f8903be501b57aa952a9f9b17530' THEN RAISE EXCEPTION 'Unexpected dispatch baseline: public.ff60_set_policy(integer,integer)'; END IF;
 IF md5(pg_get_functiondef('public.ff_set_special_courier_capacity(uuid,integer)'::regprocedure)) IS DISTINCT FROM 'c72b368224eca601461d5dfff8f4eabf' THEN RAISE EXCEPTION 'Unexpected dispatch baseline: public.ff_set_special_courier_capacity(uuid,integer)'; END IF;
 IF md5(pg_get_functiondef('public.ff_special_courier_status(uuid)'::regprocedure)) IS DISTINCT FROM 'c8319497a64af4ebaa757a4d0183283a' THEN RAISE EXCEPTION 'Unexpected dispatch baseline: public.ff_special_courier_status(uuid)'; END IF;
END $baseline$;
CREATE OR REPLACE FUNCTION public.ff38_sweep_offers()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
                                                                                       DECLARE v_role text;v_order uuid;v_count int:=0;
                                                                                       BEGIN
 IF NOT public.ff_step12_session_valid() THEN RAISE EXCEPTION 'جلسة غير صالحة' USING ERRCODE='42501'; END IF;
                                                                                        SELECT role INTO v_role FROM public.ff_profiles WHERE user_id=auth.uid() AND active;
                                                                                         IF v_role NOT IN ('manager','customer_service') OR v_role IS NULL THEN RAISE EXCEPTION 'غير مصرح' USING ERRCODE='42501'; END IF;
                                                                                          IF NOT public.ff38_permission_allowed(auth.uid(),'assign_driver') THEN RAISE EXCEPTION 'صلاحية الإسناد مسحوبة' USING ERRCODE='42501';END IF;
 FOR v_order IN SELECT DISTINCT order_id FROM public.ff38_dispatch_offers WHERE status='offered' AND expires_at<=now() LIMIT 40 LOOP
                                                                                            IF NOT public.ff_step12_session_valid() THEN RAISE EXCEPTION 'جلسة غير صالحة' USING ERRCODE='42501'; END IF;
 PERFORM public.ff38__offer_next(v_order);v_count:=v_count+1;
                                                                                             END LOOP;
                                                                                              -- Also process new orders that were queued while no driver was present.
                                                                                               FOR v_order IN SELECT o.id FROM public.ff_orders o
                                                                                                 WHERE o.order_type='delivery' AND o.status='new' AND o.created_at>now()-interval '14 days'
                                                                                                   AND NOT EXISTS(SELECT 1 FROM public.ff38_delivery_tasks t WHERE t.order_id=o.id)
                                                                                                     AND NOT EXISTS(SELECT 1 FROM public.ff38_dispatch_offers f WHERE f.order_id=o.id AND f.status='offered' AND f.expires_at>now())
                                                                                                       ORDER BY o.created_at LIMIT 40 LOOP
                                                                                                         IF NOT public.ff_step12_session_valid() THEN RAISE EXCEPTION 'جلسة غير صالحة' USING ERRCODE='42501'; END IF;
 PERFORM public.ff38__offer_next(v_order);v_count:=v_count+1;
                                                                                                          END LOOP;
                                                                                                           RETURN jsonb_build_object('processed',v_count);
                                                                                                           END $function$;

CREATE OR REPLACE FUNCTION public.ff60_manual_reoffer(p_order uuid, p_driver uuid, p_reason text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_role text;v_order public.ff_orders%ROWTYPE;v_used integer;v_waiting integer;v_offer uuid;v_exp timestamptz;
BEGIN
 IF NOT public.ff_step12_session_valid() THEN RAISE EXCEPTION 'جلسة غير صالحة' USING ERRCODE='42501'; END IF;
  SELECT role INTO v_role FROM public.ff_profiles WHERE user_id=auth.uid() AND active;
    IF v_role NOT IN ('manager','customer_service') OR v_role IS NULL
         OR NOT public.ff38_permission_allowed(auth.uid(),'assign_driver') THEN
             RAISE EXCEPTION 'صلاحية الإسناد مطلوبة' USING ERRCODE='42501';
               END IF;
                 IF length(btrim(coalesce(p_reason,''))) NOT BETWEEN 5 AND 500 THEN
                     RAISE EXCEPTION 'اكتب سبب إعادة العرض (5 إلى 500 حرف)';
                       END IF;
                         PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtext('ff38-o-' || p_order::text));
                           SELECT * INTO v_order FROM public.ff_orders WHERE id=p_order FOR UPDATE;
                             IF NOT FOUND OR v_order.order_type<>'delivery' OR v_order.status IN ('cancelled','delivered','reservation_completed') THEN
                                 RAISE EXCEPTION 'الطلب غير صالح لإعادة العرض';
                                   END IF;
                                     PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtext('ff38-branch-rr-' || v_order.branch_id::text));
 IF NOT public.ff_step12_session_valid() THEN RAISE EXCEPTION 'جلسة غير صالحة' USING ERRCODE='42501'; END IF;
                                       IF EXISTS(SELECT 1 FROM public.ff38_delivery_tasks WHERE order_id=p_order) THEN
                                           RAISE EXCEPTION 'الطلب مسند بالفعل لموصل';
                                             END IF;
                                               UPDATE public.ff38_dispatch_offers SET status='expired',responded_at=now()
                                                  WHERE order_id=p_order AND status='offered' AND expires_at<=now();
                                                    IF EXISTS(SELECT 1 FROM public.ff38_dispatch_offers
                                                                WHERE order_id=p_order AND status='offered' AND expires_at>now()) THEN
                                                                    RAISE EXCEPTION 'يوجد عرض نشط؛ انتظر انتهاءه أو استخدم إجراء الإلغاء المعتمد';
                                                                      END IF;
                                                                        IF NOT EXISTS(SELECT 1 FROM public.ff38_dispatch_offers
                                                                                        WHERE order_id=p_order AND driver_id=p_driver AND status IN ('rejected','expired')) THEN
                                                                                            RAISE EXCEPTION 'هذا الموصل لم يرفض عرضًا سابقًا ولم تنته مهلة عرضه';
                                                                                              END IF;
                                                                                                PERFORM 1 FROM public.ff38_driver_presence p
                                                                                                   JOIN public.ff_drivers d ON d.id=p.driver_id
                                                                                                      WHERE d.id=p_driver AND d.branch_id=v_order.branch_id AND d.active
                                                                                                           AND p.checked_in_at IS NOT NULL AND p.checked_out_at IS NULL AND p.last_seen_at>clock_timestamp()-interval '90 seconds'
                                                                                                                AND p.state IN ('ready','busy') FOR UPDATE OF p;
 IF NOT public.ff_step12_session_valid() THEN RAISE EXCEPTION 'جلسة غير صالحة' USING ERRCODE='42501'; END IF;
                                                                                                                  IF NOT FOUND THEN RAISE EXCEPTION 'الموصل ليس نشطًا ومتصلًا في هذا الفرع'; END IF;
                                                                                                                    SELECT count(*) INTO v_used FROM public.ff38_delivery_tasks
                                                                                                                        WHERE driver_id=p_driver AND delivered_at IS NULL;
                                                                                                                          SELECT count(*) INTO v_waiting FROM public.ff38_dispatch_offers
                                                                                                                              WHERE driver_id=p_driver AND status='offered' AND expires_at>now();
                                                                                                                                IF v_used+v_waiting>=5 OR v_waiting>0 THEN
                                                                                                                                    RAISE EXCEPTION 'الموصل عند الحد الأقصى أو لديه عرض آخر بانتظار الرد';
                                                                                                                                      END IF;
                                                                                                                                        INSERT INTO public.ff38_dispatch_offers(order_id,driver_id,created_by,expires_at)
                                                                                                                                            VALUES(p_order,p_driver,auth.uid(),now()+interval '10 minutes')
                                                                                                                                                RETURNING id,expires_at INTO v_offer,v_exp;
                                                                                                                                                  INSERT INTO public.ff60_workflow_events(order_id,branch_id,event_type,to_value,driver_id,actor_id,details)
                                                                                                                                                      VALUES(p_order,v_order.branch_id,'manual_reoffer','offered',p_driver,auth.uid(),
                                                                                                                                                                 jsonb_build_object('reason',btrim(p_reason),'offer_id',v_offer));
                                                                                                                                                                   RETURN jsonb_build_object('state','offered','offer_id',v_offer,'order_id',p_order,
                                                                                                                                                                                               'driver_id',p_driver,'expires_at',v_exp);
                                                                                                                                                                                               END $function$;

CREATE OR REPLACE FUNCTION public.ff60_read_policy()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
                                                                    DECLARE p public.ff60_offer_policy%ROWTYPE;
                                                                    BEGIN
 IF NOT public.ff_step12_session_valid() THEN RAISE EXCEPTION 'جلسة غير صالحة' USING ERRCODE='42501'; END IF;
                                                                     IF NOT EXISTS(SELECT 1 FROM public.ff_profiles WHERE user_id=auth.uid() AND active) THEN
                                                                        RAISE EXCEPTION 'غير مصرح' USING ERRCODE='42501';
                                                                         END IF;
                                                                          SELECT * INTO p FROM public.ff60_offer_policy WHERE singleton=1;
                                                                           RETURN jsonb_build_object('fast_seconds',p.fast_seconds,'slow_seconds',p.slow_seconds,
                                                                                                      'updated_at',p.updated_at);
                                                                                                      END $function$;

CREATE OR REPLACE FUNCTION public.ff60_set_policy(p_fast_seconds integer, p_slow_seconds integer)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
                                                                                                      DECLARE v_old public.ff60_offer_policy%ROWTYPE;
                                                                                                      BEGIN
 IF NOT public.ff_step12_session_valid() THEN RAISE EXCEPTION 'جلسة غير صالحة' USING ERRCODE='42501'; END IF;
                                                                                                       IF NOT EXISTS(SELECT 1 FROM public.ff_profiles WHERE user_id=auth.uid() AND role='manager' AND active) THEN
                                                                                                         RAISE EXCEPTION 'صلاحية المدير العام مطلوبة' USING ERRCODE='42501';
                                                                                                          END IF;
                                                                                                           IF p_fast_seconds NOT BETWEEN 60 AND 600 OR p_slow_seconds NOT BETWEEN 180 AND 1800
                                                                                                               OR p_fast_seconds>=p_slow_seconds THEN
                                                                                                                 RAISE EXCEPTION 'مهلة البديل 60–600 ثانية، ومهلة الوحيد 180–1800 ثانية، ويجب أن تكون الأولى أقصر';
                                                                                                                  END IF;
                                                                                                                   SELECT * INTO v_old FROM public.ff60_offer_policy WHERE singleton=1 FOR UPDATE;
 IF NOT public.ff_step12_session_valid() THEN RAISE EXCEPTION 'جلسة غير صالحة' USING ERRCODE='42501'; END IF;
                                                                                                                    UPDATE public.ff60_offer_policy SET fast_seconds=p_fast_seconds,slow_seconds=p_slow_seconds,
                                                                                                                       updated_at=now(),updated_by=auth.uid() WHERE singleton=1;
                                                                                                                        INSERT INTO public.ff_audit_log(actor_id,action,entity_type,entity_id,details)
                                                                                                                         VALUES(auth.uid(),'ff60_offer_policy_updated','dispatch_policy','singleton',
                                                                                                                            jsonb_build_object('old_fast_seconds',v_old.fast_seconds,
                                                                                                                                                  'old_slow_seconds',v_old.slow_seconds,
                                                                                                                                                                        'new_fast_seconds',p_fast_seconds,
                                                                                                                                                                                              'new_slow_seconds',p_slow_seconds));
                                                                                                                                                                                               RETURN jsonb_build_object('fast_seconds',p_fast_seconds,'slow_seconds',p_slow_seconds);
                                                                                                                                                                                               END $function$;

CREATE OR REPLACE FUNCTION public.ff_set_special_courier_capacity(p_driver uuid, p_capacity integer)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare branch uuid; previous integer;
begin
 IF NOT public.ff_step12_session_valid() THEN RAISE EXCEPTION 'جلسة غير صالحة' USING ERRCODE='42501'; END IF;
 if not exists(select 1 from public.ff_profiles where user_id=auth.uid() and role='manager' and active)
 then raise exception 'تعديل السقف للمدير العام' using errcode='42501'; end if;
 select branch_id into strict branch from public.ff_drivers where id=p_driver;
 if not public.ff49_can_work_branch(branch,array['manager']) then raise exception 'الفرع خارج الصلاحية'; end if;
 select capacity into strict previous from ff_private.special_courier_capacity where driver_id=p_driver for update;
 IF NOT public.ff_step12_session_valid() THEN RAISE EXCEPTION 'جلسة غير صالحة' USING ERRCODE='42501'; END IF;
 if p_capacity is null or p_capacity<1 then raise exception 'السقف يجب أن يكون عددًا صحيحًا موجبًا'; end if;
 update ff_private.special_courier_capacity set capacity=p_capacity where driver_id=p_driver;
 insert into public.ff_audit_log(actor_id,action,entity_type,entity_id,branch_id,details)
 values(auth.uid(),'special_courier_capacity_changed','driver',p_driver::text,branch,jsonb_build_object('before',previous,'after',p_capacity));
 return public.ff_special_courier_status(p_driver);
end $function$;

CREATE OR REPLACE FUNCTION public.ff_special_courier_status(p_driver uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare role_name text; branch uuid; lim integer;
begin
 IF NOT public.ff_step12_session_valid() THEN RAISE EXCEPTION 'جلسة غير صالحة' USING ERRCODE='42501'; END IF;
 select role into role_name from public.ff_profiles where user_id=auth.uid() and active;
 select d.branch_id,c.capacity into branch,lim from public.ff_drivers d
 join ff_private.special_courier_capacity c on c.driver_id=d.id where d.id=p_driver;
 if lim is null then return null; end if;
 if role_name is null or role_name not in ('manager','customer_service','supervisor')
 or not public.ff49_can_work_branch(branch,array[role_name]) then raise exception 'غير مصرح' using errcode='42501'; end if;
 return jsonb_build_object('capacity',lim,'active',ff_private.special_courier_load(p_driver),'can_manage',role_name='manager');
end $function$;
COMMIT;
