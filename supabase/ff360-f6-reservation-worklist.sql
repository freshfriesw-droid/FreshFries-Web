-- F6/D125: actionable reservation worklist; do not hide unresolved cases behind closed history.
-- No changes to lifecycle, dates, commercial gates, role or branch authorization, or historical rows.
BEGIN;
DO $guard$
BEGIN IF md5(pg_get_functiondef('public.ff49_reservations_list(integer)'::regprocedure)) IS DISTINCT FROM '8c8c2647114a001e6d8822755eb1890f' THEN RAISE EXCEPTION 'reservation list baseline changed';END IF;END $guard$;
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
                                                                                                                 ORDER BY CASE WHEN r.status IN ('new','reviewed','confirmed','preparing','ready') THEN 0 ELSE 1 END,r.pickup_at,r.id)
                                                                                                                  FROM (SELECT * FROM public.ff49_reservations x WHERE
                                                                                                                    (v_role IN ('manager','customer_service') OR EXISTS(
                                                                                                                       SELECT 1 FROM public.ff_user_branches WHERE user_id=auth.uid() AND branch_id=x.branch_id))
                                                                                                                          AND (x.status IN ('new','reviewed','confirmed','preparing','ready') OR x.pickup_at>now()-interval '3 days')
                                                                                                                             ORDER BY CASE WHEN x.status IN ('new','reviewed','confirmed','preparing','ready') THEN 0 ELSE 1 END,x.pickup_at ASC,x.id LIMIT greatest(1,least(coalesce(p_limit,80),200))) r),'[]'::jsonb);
                                                                                                                             END $function$
;
DO $acl$
BEGIN IF has_function_privilege('anon','public.ff49_reservations_list(integer)','execute') OR NOT has_function_privilege('authenticated','public.ff49_reservations_list(integer)','execute') THEN RAISE EXCEPTION 'reservation read ACL changed';END IF;END $acl$;
COMMIT;
