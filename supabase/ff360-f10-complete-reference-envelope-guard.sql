-- F10: require combined reference envelope; both existing acceptors validate contents.
-- Source v2 and worker v5 already deliver both domains. No external requests or new grants.
DO $pre$
BEGIN
 IF md5(pg_get_functiondef('ff_private.ff360_supplier_sync_finish(uuid,jsonb)'::regprocedure)) <> '270a64d70a683d246fe67163be435600' THEN
   RAISE EXCEPTION 'worker finish changed; reconcile';
 END IF;
END $pre$;
CREATE OR REPLACE FUNCTION ff_private.ff360_supplier_sync_finish(p_id uuid, p jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
DECLARE r jsonb;
BEGIN
 PERFORM 1 FROM ff_private.ff360_supplier_sync_requests WHERE id=p_id AND status='claimed' AND claimed_at>clock_timestamp()-interval '3 minutes' FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'sync request not eligible' USING ERRCODE='42501';END IF;
 IF p IS NULL THEN
 UPDATE ff_private.ff360_supplier_sync_requests SET status='failed',finished_at=clock_timestamp() WHERE id=p_id;
 UPDATE ff_private.ff360_supplier_sync_state SET last_status='worker_failed',checked_at=clock_timestamp() WHERE singleton;
 RETURN jsonb_build_object('status','failed');
 END IF;
 IF jsonb_typeof(p->'employees') IS DISTINCT FROM 'object' THEN
  RAISE EXCEPTION 'complete employee snapshot required' USING ERRCODE='22023';
 END IF;
 r:=ff_private.ff360_supplier_accept_snapshot(p);
 PERFORM ff_private.ff360_employee_accept_snapshot(p->'employees',(p->>'revision')::bigint);
 UPDATE ff_private.ff360_supplier_sync_requests SET status='success',finished_at=clock_timestamp() WHERE id=p_id;
 RETURN r;
END $function$;
DO $qa$
DECLARE ticket uuid:=gen_random_uuid(); candidate jsonb; rejected int:=0; caught boolean:=false;
BEGIN
 BEGIN
  PERFORM ff_private.ff360_supplier_sync_finish(ticket,'{}'::jsonb);
  RAISE EXCEPTION 'unknown ticket accepted';
 EXCEPTION WHEN insufficient_privilege THEN NULL;END;
 -- Isolated subtransaction; test-only claimed ticket is never committed.
 BEGIN
  INSERT INTO ff_private.ff360_supplier_sync_requests(id,created_at,claimed_at,status)
  VALUES(ticket,clock_timestamp(),clock_timestamp(),'claimed');
  FOR candidate IN SELECT value FROM jsonb_array_elements('[{},{"employees":null},{"employees":[]}]'::jsonb)
  LOOP
   BEGIN
    PERFORM ff_private.ff360_supplier_sync_finish(ticket,candidate);
    RAISE EXCEPTION 'partial envelope unexpectedly accepted';
   EXCEPTION WHEN invalid_parameter_value THEN
    IF SQLERRM <> 'complete employee snapshot required' THEN RAISE;END IF;
    rejected:=rejected+1;
   END;
   IF NOT EXISTS(SELECT 1 FROM ff_private.ff360_supplier_sync_requests WHERE id=ticket AND status='claimed' AND finished_at IS NULL)
   THEN RAISE EXCEPTION 'invalid envelope changed ticket state';END IF;
  END LOOP;
  IF rejected<>3 THEN RAISE EXCEPTION 'missing negative cases';END IF;
  RAISE EXCEPTION USING ERRCODE='P0Q01',MESSAGE='rollback isolated ticket fixture';
 EXCEPTION WHEN SQLSTATE 'P0Q01' THEN caught:=true;END;
 IF NOT caught OR EXISTS(SELECT 1 FROM ff_private.ff360_supplier_sync_requests WHERE id=ticket) THEN RAISE EXCEPTION 'fixture residue';END IF;
 IF EXISTS(SELECT 1 FROM pg_roles r WHERE rolname IN ('anon','authenticated','service_role') AND has_function_privilege(r.rolname,'ff_private.ff360_supplier_sync_finish(uuid,jsonb)','EXECUTE')) THEN RAISE EXCEPTION 'unexpected client grant';END IF;
END $qa$;
