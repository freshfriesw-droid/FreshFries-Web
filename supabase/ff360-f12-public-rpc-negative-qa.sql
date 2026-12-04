-- F12 negative database-role tests. No live JWT, no real user impersonation.
-- Run as administrator able to SET ROLE. Read-only transaction; no mutations.
BEGIN READ ONLY;
SET LOCAL request.jwt.claims = '{}';
SET LOCAL request.jwt.claim.sub = '';
SET LOCAL ROLE anon;
DO $qa$
BEGIN
  BEGIN
    PERFORM public.ff360_branch_manager_overview();
    RAISE EXCEPTION 'F12 anonymous manager overview unexpectedly executed';
  EXCEPTION WHEN insufficient_privilege THEN NULL; END;
  BEGIN
    PERFORM public.ff80_dashboard_metrics(NULL::uuid);
    RAISE EXCEPTION 'F12 anonymous dashboard unexpectedly executed';
  EXCEPTION WHEN insufficient_privilege THEN NULL; END;
END $qa$;
RESET ROLE;
SET LOCAL ROLE authenticated;
DO $qa$
BEGIN
  IF auth.uid() IS NOT NULL THEN RAISE EXCEPTION 'F12 test subject must be unbound'; END IF;
  IF public.ff360_branch_manager_overview() IS NOT NULL THEN
    RAISE EXCEPTION 'F12 unbound branch overview exposed data'; END IF;
  BEGIN
    PERFORM public.ff80_dashboard_metrics(NULL::uuid);
    RAISE EXCEPTION 'F12 unbound dashboard unexpectedly executed';
  EXCEPTION WHEN insufficient_privilege THEN NULL; END;
END $qa$;
RESET ROLE;
ROLLBACK;
SELECT 'PASS: four F12 anonymous/unbound denial checks' AS result;
