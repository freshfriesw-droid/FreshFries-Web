-- Reuse disposable F6 fixture and exact current reservation read routine.
DO $$ BEGIN IF current_database()<>'ff360_atomic_qa' THEN RAISE EXCEPTION 'disposable database only';END IF;END $$;
ALTER TABLE public.ff49_reservations ADD COLUMN updated_at timestamptz DEFAULT now(),ADD COLUMN revision integer DEFAULT 1;
CREATE OR REPLACE FUNCTION public.ff49_reservations_list(p_limit integer DEFAULT 80)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
                                                                                                        DECLARE v_role text;
                                                                                                        BEGIN IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION 'جلسة غير صالحة' USING ERRCODE='42501'; END IF;
                                                                                                         SELECT role INTO v_role FROM public.ff_profiles WHERE user_id=auth.uid() AND active;
                                                                                                          IF v_role IS NULL OR v_role NOT IN ('manager','customer_service','cashier','supervisor') THEN
                                                                                                            RAISE EXCEPTION 'غير مصرح بمتابعة الحجوزات' USING ERRCODE='42501'; END IF;
                                                                                                             RETURN coalesce((SELECT jsonb_agg(jsonb_build_object(
                                                                                                              'id',r.id,'branch_id',r.branch_id,'customer_name',r.customer_name,
                                                                                                               'customer_phone',r.customer_phone,'pickup_at',r.pickup_at,'pickup_unspecified',r.pickup_unspecified,'items',r.items,
                                                                                                                'notes',r.notes,'status',r.status,'updated_at',r.updated_at,'revision',r.revision)
                                                                                                                 ORDER BY r.pickup_at)
                                                                                                                  FROM (SELECT * FROM public.ff49_reservations x WHERE
                                                                                                                    (v_role IN ('manager','customer_service') OR EXISTS(
                                                                                                                       SELECT 1 FROM public.ff_user_branches WHERE user_id=auth.uid() AND branch_id=x.branch_id))
                                                                                                                          AND x.pickup_at>now()-interval '3 days'
                                                                                                                             ORDER BY pickup_at ASC LIMIT greatest(1,least(coalesce(p_limit,80),200))) r),'[]'::jsonb);
                                                                                                                             END $function$
;
REVOKE ALL ON FUNCTION public.ff49_reservations_list(integer) FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION public.ff49_reservations_list(integer) TO authenticated,service_role;
