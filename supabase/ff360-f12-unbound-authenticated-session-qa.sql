-- F12 negative SQL session simulation. Synthetic non-existent actor/session only.
-- Does NOT mint a JWT or exercise real HTTP authentication.
DO $qa$
DECLARE fake_actor uuid:=gen_random_uuid(); fake_session uuid:=gen_random_uuid(); denies int:=0;
BEGIN
 IF EXISTS(SELECT 1 FROM auth.users WHERE id=fake_actor) OR EXISTS(SELECT 1 FROM public.ff_profiles WHERE user_id=fake_actor) OR EXISTS(SELECT 1 FROM auth.sessions WHERE id=fake_session) THEN RAISE EXCEPTION 'fixture identity collision'; END IF;
 PERFORM set_config('request.jwt.claim.sub',fake_actor::text,true);
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',fake_actor,'role','authenticated','session_id',fake_session,'user_metadata',jsonb_build_object('role','manager'))::text,true);
 EXECUTE 'SET LOCAL ROLE authenticated';
 IF current_user<>'authenticated' OR auth.uid() IS DISTINCT FROM fake_actor THEN RAISE EXCEPTION 'session simulation invalid'; END IF;
 IF public.ff_step12_session_valid() IS DISTINCT FROM false OR public.ff_is_manager() IS DISTINCT FROM false THEN RAISE EXCEPTION 'nonexistent user/session accepted'; END IF;
 BEGIN PERFORM public.ff46_release_readiness(); RAISE EXCEPTION 'FAIL: readiness exposed'; EXCEPTION WHEN insufficient_privilege THEN denies:=denies+1; END;
 BEGIN PERFORM public.ff_a08_manager_card_source('manager',NULL,'desktop'); RAISE EXCEPTION 'FAIL: manager source exposed'; EXCEPTION WHEN insufficient_privilege THEN denies:=denies+1; END;
 BEGIN PERFORM public.ff_a08_metric_detail(NULL,'orders_today',0,1); RAISE EXCEPTION 'FAIL: scoped metric exposed'; EXCEPTION WHEN insufficient_privilege THEN denies:=denies+1; END;
 EXECUTE 'RESET ROLE';
 IF denies<>3 THEN RAISE EXCEPTION 'incomplete denial checks'; END IF;
END $qa$;
SELECT 'PASS' result,5 verified_negative_checks;
