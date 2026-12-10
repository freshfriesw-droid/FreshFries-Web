-- F6 D125: verify exact reservation transition and audit event atomically.
BEGIN;
DO $guard$ BEGIN IF md5(pg_get_functiondef('public.ff49_reservation_transition(uuid,text,text)'::regprocedure)) IS DISTINCT FROM 'd9c8fe3267ab8f49db7b0d3678e71b27' THEN RAISE EXCEPTION 'reservation transition baseline changed';END IF;END $guard$;
CREATE OR REPLACE FUNCTION public.ff49_reservation_transition(p_id uuid, p_next text, p_note text DEFAULT ''::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
                                                                                                                             DECLARE v public.ff49_reservations%ROWTYPE;v_role text; saved public.ff49_reservations%ROWTYPE; event_id bigint; actor uuid:=auth.uid();
                                                                                                                             BEGIN
 IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION 'جلسة غير صالحة' USING ERRCODE='42501';END IF;
                                                                                                                              SELECT * INTO v FROM public.ff49_reservations WHERE id=p_id FOR UPDATE;
 IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION 'جلسة غير صالحة' USING ERRCODE='42501';END IF;
                                                                                                                               IF NOT FOUND THEN RAISE EXCEPTION 'الحجز غير موجود'; END IF;
                                                                                                                                SELECT role INTO v_role FROM public.ff_profiles WHERE user_id=auth.uid() AND active=true;
                                                                                                                                 IF v_role IS NULL OR public.ff49_can_work_branch(v.branch_id,ARRAY['manager','cashier','customer_service']) IS DISTINCT FROM true THEN
                                                                                                                                   RAISE EXCEPTION 'غير مصرح لهذا الفرع' USING ERRCODE='42501'; END IF;
                                                                                                                                    IF p_next IS NULL OR v.status IN ('collected','cancelled') OR NOT (
                                                                                                                                      (v.status='new' AND p_next='reviewed') OR
                                                                                                                                        (v.status='reviewed' AND p_next='confirmed') OR
                                                                                                                                          (v.status='confirmed' AND p_next='preparing') OR
                                                                                                                                            (v.status='preparing' AND p_next='ready') OR
                                                                                                                                              (v.status='ready' AND p_next='collected') OR
                                                                                                                                                (p_next='cancelled' AND v.status NOT IN ('collected','cancelled'))
                                                                                                                                                 ) THEN RAISE EXCEPTION 'الانتقال بين حالات الحجز غير مسموح'; END IF;
                                                                                                                                                  IF (p_next IN ('reviewed','confirmed') AND v_role NOT IN ('manager','customer_service'))
                                                                                                                                                   OR (p_next IN ('preparing','ready','collected') AND v_role NOT IN ('manager','cashier')) THEN
                                                                                                                                                     RAISE EXCEPTION 'الحالة المطلوبة تحتاج الدور المناسب' USING ERRCODE='42501'; END IF;
                                                                                                                                                      IF p_next='cancelled' AND length(btrim(coalesce(p_note,'')))<5 THEN
                                                                                                                                                        RAISE EXCEPTION 'سبب إلغاء الحجز إلزامي'; END IF;
                                                                                                                                                         UPDATE public.ff49_reservations SET status=p_next,updated_by=auth.uid(),
                                                                                                                                                           updated_at=now(),revision=revision+1 WHERE id=p_id RETURNING * INTO STRICT saved;
 IF saved.status IS DISTINCT FROM p_next OR saved.revision IS DISTINCT FROM v.revision+1 OR saved.updated_by IS DISTINCT FROM actor OR (to_jsonb(saved)-ARRAY['status','revision','updated_at','updated_by']) IS DISTINCT FROM (to_jsonb(v)-ARRAY['status','revision','updated_at','updated_by']) THEN RAISE EXCEPTION 'عدم تطابق حالة الحجز المحفوظة' USING ERRCODE='22023'; END IF;
                                                                                                                                                            INSERT INTO public.ff49_reservation_events(reservation_id,old_status,new_status,actor_id,note)
                                                                                                                                                             VALUES(p_id,v.status,p_next,actor,left(coalesce(p_note,''),500)) RETURNING id INTO STRICT event_id;
 IF NOT EXISTS(SELECT 1 FROM public.ff49_reservation_events e WHERE e.id=event_id AND e.reservation_id=p_id AND e.old_status=v.status AND e.new_status=p_next AND e.actor_id=actor AND e.note=left(coalesce(p_note,''),500)) OR NOT EXISTS(SELECT 1 FROM public.ff49_reservations q WHERE q.id=p_id AND to_jsonb(q)=to_jsonb(saved)) THEN RAISE EXCEPTION 'عدم تطابق سجل انتقال الحجز' USING ERRCODE='22023'; END IF;
 IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION 'جلسة غير صالحة' USING ERRCODE='42501'; END IF;
                                                                                                                                                              RETURN jsonb_build_object('reservation_id',p_id,'status',p_next);
                                                                                                                                                              END $function$
;
DO $acl$ BEGIN IF has_function_privilege('anon','public.ff49_reservation_transition(uuid,text,text)','execute') OR NOT has_function_privilege('authenticated','public.ff49_reservation_transition(uuid,text,text)','execute') THEN RAISE EXCEPTION 'reservation ACL changed';END IF;END $acl$;
COMMIT;
