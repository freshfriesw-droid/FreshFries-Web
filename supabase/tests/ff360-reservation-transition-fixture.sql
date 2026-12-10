-- Reuse isolated reservation worklist fixture. No production data.
DO $$ BEGIN IF current_database()<>'ff360_atomic_qa' THEN RAISE EXCEPTION 'disposable database only';END IF;END $$;
ALTER TABLE public.ff49_reservations ADD COLUMN updated_by uuid;
ALTER TABLE public.ff49_reservation_events ADD COLUMN id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY;
CREATE OR REPLACE FUNCTION public.ff49_reservation_transition(p_id uuid, p_next text, p_note text DEFAULT ''::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
                                                                                                                             DECLARE v public.ff49_reservations%ROWTYPE;v_role text;
                                                                                                                             BEGIN
 IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION 'جلسة غير صالحة' USING ERRCODE='42501';END IF;
                                                                                                                              SELECT * INTO v FROM public.ff49_reservations WHERE id=p_id FOR UPDATE;
 IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION 'جلسة غير صالحة' USING ERRCODE='42501';END IF;
                                                                                                                               IF NOT FOUND THEN RAISE EXCEPTION 'الحجز غير موجود'; END IF;
                                                                                                                                SELECT role INTO v_role FROM public.ff_profiles WHERE user_id=auth.uid() AND active=true;
                                                                                                                                 IF NOT public.ff49_can_work_branch(v.branch_id,ARRAY['manager','cashier','customer_service']) THEN
                                                                                                                                   RAISE EXCEPTION 'غير مصرح لهذا الفرع' USING ERRCODE='42501'; END IF;
                                                                                                                                    IF v.status IN ('collected','cancelled') OR NOT (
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
                                                                                                                                                           updated_at=now(),revision=revision+1 WHERE id=p_id;
                                                                                                                                                            INSERT INTO public.ff49_reservation_events(reservation_id,old_status,new_status,actor_id,note)
                                                                                                                                                             VALUES(p_id,v.status,p_next,auth.uid(),left(coalesce(p_note,''),500));
                                                                                                                                                              RETURN jsonb_build_object('reservation_id',p_id,'status',p_next);
                                                                                                                                                              END $function$
;
REVOKE ALL ON FUNCTION public.ff49_reservation_transition(uuid,text,text) FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION public.ff49_reservation_transition(uuid,text,text) TO authenticated,service_role;
