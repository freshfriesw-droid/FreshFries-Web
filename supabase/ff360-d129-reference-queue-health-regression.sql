BEGIN;
DO $qa$
DECLARE t timestamptz:='2000-01-02 12:00:00+00';r jsonb; q uuid:=gen_random_uuid(); bad uuid:=gen_random_uuid();
BEGIN
 IF auth.uid() IS NOT NULL OR EXISTS(SELECT 1 FROM ff_private.ff360_supplier_sync_requests WHERE created_at<=t) THEN RAISE EXCEPTION 'isolated fixture window required';END IF;
 IF ff_private.ff360_reference_queue_health(NULL) IS NOT NULL OR ff_private.ff360_reference_queue_health('infinity') IS NOT NULL THEN RAISE EXCEPTION 'invalid observation accepted';END IF;
 r:=ff_private.ff360_reference_queue_health(t);
 IF r->>'status'<>'no_evidence' OR r->'oldest_pending_seconds'<>'null'::jsonb OR r->'avg_success_duration_ms_24h'<>'null'::jsonb THEN RAISE EXCEPTION 'empty window falsely healthy';END IF;
 INSERT INTO ff_private.ff360_supplier_sync_requests(status,created_at,claimed_at,finished_at) VALUES
 ('success',t-interval '60 minutes',t-interval '60 minutes'+interval '1 second',t-interval '60 minutes'+interval '2 seconds'),
 ('success',t-interval '40 minutes',t-interval '40 minutes'+interval '1 second',t-interval '40 minutes'+interval '4 seconds'),
 ('failed',t-interval '20 minutes',t-interval '20 minutes'+interval '1 second',t-interval '20 minutes'+interval '2 seconds'),
 ('expired',t-interval '10 minutes',NULL,t-interval '6 minutes');
 r:=ff_private.ff360_reference_queue_health(t);
 IF r->>'status'<>'review_required' OR (r->>'consecutive_failed_or_expired_24h')::int<>2 OR (r->>'failed_or_expired_24h')::int<>2 OR (r->>'successful_duration_samples_24h')::int<>2 OR (r->>'avg_success_duration_ms_24h')::int<>3000 OR (r->>'max_success_duration_ms_24h')::int<>4000 THEN RAISE EXCEPTION 'terminal metrics mismatch';END IF;
 INSERT INTO ff_private.ff360_supplier_sync_requests(id,status,created_at) VALUES(q,'queued',t-interval '25 hours');
 r:=ff_private.ff360_reference_queue_health(t);
 IF r->>'status'<>'overdue' OR (r->>'pending_total')::int<>1 OR (r->>'overdue_total')::int<>1 OR (r->>'oldest_pending_seconds')::int<>90000 THEN RAISE EXCEPTION 'old pending work hidden';END IF;
 UPDATE ff_private.ff360_supplier_sync_requests SET status='expired',finished_at=t WHERE id=q;
 INSERT INTO ff_private.ff360_supplier_sync_requests(id,status,created_at,claimed_at,finished_at) VALUES(bad,'success',t-interval '30 seconds',t-interval '10 seconds',t-interval '20 seconds');
 r:=ff_private.ff360_reference_queue_health(t);
 IF r->>'status'<>'inconsistent' OR (r->>'invalid_timing_rows')::int<>1 OR (r->>'successful_duration_samples_24h')::int<>2 THEN RAISE EXCEPTION 'invalid timing not isolated';END IF;
 DELETE FROM ff_private.ff360_supplier_sync_requests WHERE id=bad;
 INSERT INTO ff_private.ff360_supplier_sync_requests(status,created_at,claimed_at,finished_at) VALUES('success',t-interval '5 minutes',t-interval '5 minutes'+interval '1 second',t-interval '5 minutes'+interval '3 seconds');
 INSERT INTO ff_private.ff360_supplier_sync_requests(status,created_at) VALUES('queued',t-interval '30 seconds');
 r:=ff_private.ff360_reference_queue_health(t);
 IF r->>'status'<>'pending' OR (r->>'consecutive_failed_or_expired_24h')::int<>0 OR (r->>'pending_total')::int<>1 OR (r->>'overdue_total')::int<>0 OR (r->>'oldest_pending_seconds')::int<>30 THEN RAISE EXCEPTION 'recovered worker or fresh pending mismatch';END IF;
 IF ff_private.ff360_reference_sync_health(NULL) IS NOT NULL OR ff_private.ff360_reference_sync_health(gen_random_uuid()) IS NOT NULL THEN RAISE EXCEPTION 'unauthorized aggregate exposed';END IF;
 IF EXISTS(SELECT 1 FROM pg_roles WHERE rolname IN ('anon','authenticated','service_role') AND has_function_privilege(oid,'ff_private.ff360_reference_queue_health(timestamptz)','EXECUTE')) THEN RAISE EXCEPTION 'unexpected grant';END IF;
END $qa$;
ROLLBACK;
