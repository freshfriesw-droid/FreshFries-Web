-- Applied in development as 20261204061746.
-- F12 least privilege: remove redundant direct invocation privilege from an existing trigger-only function.
-- Prior ACL was NULL (PostgreSQL default PUBLIC EXECUTE); rollback if necessary:
-- GRANT EXECUTE ON FUNCTION ff_private.ff_burger_ready_notes_guard() TO PUBLIC;
-- No change to the trigger, its body, or any operating row.
DO $pre$
BEGIN
 IF NOT EXISTS (SELECT 1 FROM pg_proc WHERE oid='ff_private.ff_burger_ready_notes_guard()'::regprocedure AND prorettype='trigger'::regtype AND NOT prosecdef)
 OR NOT EXISTS (SELECT 1 FROM pg_trigger WHERE tgfoid='ff_private.ff_burger_ready_notes_guard()'::regprocedure AND tgrelid='public.ff_burger_tickets'::regclass AND tgenabled='O' AND NOT tgisinternal)
 THEN RAISE EXCEPTION 'unexpected burger notes guard baseline'; END IF;
END $pre$;
REVOKE EXECUTE ON FUNCTION ff_private.ff_burger_ready_notes_guard() FROM PUBLIC, anon, authenticated;
DO $qa$
DECLARE rejected boolean := false;
BEGIN
 IF has_function_privilege('anon','ff_private.ff_burger_ready_notes_guard()','EXECUTE')
 OR has_function_privilege('authenticated','ff_private.ff_burger_ready_notes_guard()','EXECUTE')
 THEN RAISE EXCEPTION 'trigger-only execute grant persists'; END IF;
 CREATE TEMP TABLE ff360_f12_notes_guard_fixture(status text,notes text,items jsonb,notes_confirmed_at timestamptz) ON COMMIT DROP;
 CREATE TRIGGER notes_guard BEFORE UPDATE OF status ON ff360_f12_notes_guard_fixture FOR EACH ROW EXECUTE FUNCTION ff_private.ff_burger_ready_notes_guard();
 INSERT INTO ff360_f12_notes_guard_fixture VALUES ('preparing','synthetic QA note','[]',NULL);
 BEGIN
  UPDATE ff360_f12_notes_guard_fixture SET status='ready';
 EXCEPTION WHEN check_violation THEN rejected:=true;
 END;
 IF NOT rejected THEN RAISE EXCEPTION 'unconfirmed note accepted'; END IF;
 UPDATE ff360_f12_notes_guard_fixture SET notes_confirmed_at=now(),status='ready';
 IF NOT EXISTS (SELECT 1 FROM ff360_f12_notes_guard_fixture WHERE status='ready') THEN RAISE EXCEPTION 'confirmed note rejected'; END IF;
END $qa$;
