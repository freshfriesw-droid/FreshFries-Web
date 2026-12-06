BEGIN;
-- F6/F7/F12: existing reservation read must reject revoked or invalid sessions.
-- Exact baseline, preserve role checks, scope, returned data, ACL and properties.
DO $guard$
DECLARE d text; patched text;
BEGIN
 d:=pg_get_functiondef('public.ff49_reservations_list(integer)'::regprocedure);
 IF md5(d)<>'bb6d5813888823fcd7bc4f9c057d2115' OR md5(pg_get_functiondef('public.ff_step12_session_valid()'::regprocedure))<>'ea261f02b342e146cb03a623fdb38f79' THEN RAISE EXCEPTION 'reservation session baseline changed'; END IF;
 IF (length(d)-length(replace(d,'BEGIN','')))/5<>1 THEN RAISE EXCEPTION 'ambiguous reservation body';END IF;
 patched:=replace(d,'BEGIN','BEGIN IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION ''جلسة غير صالحة'' USING ERRCODE=''42501''; END IF;');
 EXECUTE patched;
 IF EXISTS(SELECT 1 FROM pg_proc WHERE oid='public.ff49_reservations_list(integer)'::regprocedure AND (proacl::text IS DISTINCT FROM '{postgres=X/postgres,authenticated=X/postgres,service_role=X/postgres}' OR NOT prosecdef OR provolatile<>'s')) THEN RAISE EXCEPTION 'reservation ACL or properties changed';END IF;
END $guard$;
COMMIT;
