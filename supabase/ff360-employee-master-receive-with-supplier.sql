BEGIN;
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
 r:=ff_private.ff360_supplier_accept_snapshot(p);
 IF p ? 'employees' THEN PERFORM ff_private.ff360_employee_accept_snapshot(p->'employees',(p->>'revision')::bigint);END IF;
 UPDATE ff_private.ff360_supplier_sync_requests SET status='success',finished_at=clock_timestamp() WHERE id=p_id;
 RETURN r;
END $function$
;
COMMIT;