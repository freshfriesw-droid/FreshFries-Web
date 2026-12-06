BEGIN;
-- D129: aggregate the EXISTING worker history. No dispatch, retry, schedule, credentials or row writes.
CREATE FUNCTION ff_private.ff360_reference_queue_health(p_now timestamptz)
RETURNS jsonb LANGUAGE sql STABLE SET search_path TO '' AS $fn$
WITH rows AS MATERIALIZED (
 SELECT id,status,created_at,claimed_at,finished_at,
 CASE WHEN status='queued' THEN claimed_at IS NOT NULL OR finished_at IS NOT NULL
 WHEN status='claimed' THEN claimed_at IS NULL OR claimed_at<created_at OR claimed_at>p_now OR finished_at IS NOT NULL
 WHEN status IN ('success','failed') THEN claimed_at IS NULL OR finished_at IS NULL OR claimed_at<created_at OR finished_at<claimed_at OR finished_at>p_now
 WHEN status='expired' THEN finished_at IS NULL OR finished_at<created_at OR finished_at>p_now OR (claimed_at IS NOT NULL AND (claimed_at<created_at OR claimed_at>finished_at))
 ELSE true END AS invalid
 FROM ff_private.ff360_supplier_sync_requests
 WHERE created_at<=p_now AND (created_at>=p_now-interval '24 hours' OR status IN ('queued','claimed'))
), counts AS (
 SELECT count(*) FILTER(WHERE status IN ('queued','claimed')) pending,
 count(*) FILTER(WHERE status IN ('queued','claimed') AND created_at<=p_now-interval '3 minutes') overdue,
 floor(extract(epoch FROM p_now-min(created_at) FILTER(WHERE status IN ('queued','claimed'))))::bigint oldest,
 count(*) FILTER(WHERE created_at>=p_now-interval '24 hours' AND status IN ('failed','expired')) failures,
 count(*) FILTER(WHERE created_at>=p_now-interval '24 hours' AND status='success' AND NOT invalid) valid_success,
 round(avg(extract(epoch FROM finished_at-created_at)*1000) FILTER(WHERE created_at>=p_now-interval '24 hours' AND status='success' AND NOT invalid))::bigint avg_ms,
 round(max(extract(epoch FROM finished_at-created_at)*1000) FILTER(WHERE created_at>=p_now-interval '24 hours' AND status='success' AND NOT invalid))::bigint max_ms,
 count(*) FILTER(WHERE invalid) invalid
 FROM rows
), terminal AS (
 SELECT status,sum(CASE WHEN status='success' THEN 1 ELSE 0 END) OVER (ORDER BY created_at DESC,id DESC ROWS UNBOUNDED PRECEDING) AS successes_seen
 FROM rows WHERE created_at>=p_now-interval '24 hours' AND status IN ('success','failed','expired')
), tail AS (SELECT count(*) FILTER(WHERE successes_seen=0) consecutive FROM terminal)
SELECT CASE WHEN p_now IS NULL OR NOT isfinite(p_now) THEN NULL
 ELSE jsonb_build_object('schema_version',1,'mode','existing_worker_history_read_only','pending_total',pending,'overdue_total',overdue,
 'oldest_pending_seconds',oldest,'failed_or_expired_24h',failures,'consecutive_failed_or_expired_24h',consecutive,
 'successful_duration_samples_24h',valid_success,'avg_success_duration_ms_24h',avg_ms,'max_success_duration_ms_24h',max_ms,
 'invalid_timing_rows',invalid,'status',CASE WHEN invalid>0 THEN 'inconsistent' WHEN overdue>0 THEN 'overdue' WHEN consecutive>0 THEN 'review_required' WHEN pending>0 THEN 'pending' WHEN valid_success>0 THEN 'observed' ELSE 'no_evidence' END) END
FROM counts CROSS JOIN tail
$fn$;
REVOKE ALL ON FUNCTION ff_private.ff360_reference_queue_health(timestamptz) FROM PUBLIC,anon,authenticated,service_role;
DO $guard$
DECLARE d text; patched text; old_acl aclitem[]; old_owner oid; old_vol "char"; old_def boolean; old_config text[];
BEGIN
 SELECT pg_get_functiondef(p.oid),p.proacl,p.proowner,p.provolatile,p.prosecdef,p.proconfig INTO d,old_acl,old_owner,old_vol,old_def,old_config FROM pg_proc p WHERE p.oid='ff_private.ff360_reference_sync_health(uuid)'::regprocedure;
 IF md5(d)<>'4dca7c4a3dcd6646d843c02230a45e9a' OR (length(d)-length(replace(d,'''attempts'',attempts,','')))/length('''attempts'',attempts,')<>1 THEN RAISE EXCEPTION 'reference health baseline changed';END IF;
 patched:=replace(d,'''attempts'',attempts,','''attempts'',attempts,''queue_health'',ff_private.ff360_reference_queue_health(t),');
 EXECUTE patched;
 IF NOT EXISTS(SELECT 1 FROM pg_proc p WHERE p.oid='ff_private.ff360_reference_sync_health(uuid)'::regprocedure AND ROW(p.proacl,p.proowner,p.provolatile,p.prosecdef,p.proconfig) IS NOT DISTINCT FROM ROW(old_acl,old_owner,old_vol,old_def,old_config)) THEN RAISE EXCEPTION 'routine attributes changed';END IF;
END $guard$;
COMMIT;
