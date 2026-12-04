-- F10/F11: verify actual local reference content, not only accepted revision and count.
-- No network, source write, grant, worker change, personal fields or digest in report.
-- Original health definition in migration 20261204083814 (f2d4de3).
DO $pre$
BEGIN
 IF md5(pg_get_functiondef('ff_private.ff360_reference_sync_health(uuid)'::regprocedure)) <> '9909c82d2b6cc546f1e14b23e98965bf'
 THEN RAISE EXCEPTION 'Health function changed; reconcile before migration'; END IF;
 IF to_regprocedure('ff_private.ff360_reference_content_status(text,text)') IS NOT NULL OR
    to_regprocedure('ff_private.ff360_reference_local_content_integrity()') IS NOT NULL
 THEN RAISE EXCEPTION 'Content integrity functions already exist; review'; END IF;
END $pre$;
CREATE FUNCTION ff_private.ff360_reference_content_status(expected text, actual text)
RETURNS text LANGUAGE sql IMMUTABLE SECURITY INVOKER SET search_path TO '' AS $fn$
 SELECT CASE WHEN expected IS NULL OR actual IS NULL OR expected !~ '^[0-9a-f]{64}$' OR actual !~ '^[0-9a-f]{64}$' THEN 'unavailable'
 WHEN expected=actual THEN 'matched' ELSE 'inconsistent' END
$fn$;
CREATE FUNCTION ff_private.ff360_reference_local_content_integrity()
RETURNS jsonb LANGUAGE sql STABLE SECURITY INVOKER SET search_path TO '' AS $fn$
 WITH supplier AS (
  SELECT coalesce(jsonb_agg(jsonb_build_object('supplier_id',supplier_id)||master_data ORDER BY supplier_id),'[]'::jsonb) AS rows
  FROM ff_private.ff360_purchase_supplier_refs WHERE source_present AND source_revision IS NOT NULL
 ), employee AS (
  SELECT coalesce(jsonb_agg(jsonb_build_object('employee_code',employee_code,'master',master_data,'salary_reference',salary_reference) ORDER BY employee_code),'[]'::jsonb) AS rows
  FROM ff_private.ff360_employee_master_refs WHERE source_present
 )
 SELECT jsonb_build_object(
  'supplier',ff_private.ff360_reference_content_status(s.snapshot_hash,encode(extensions.digest(supplier.rows::text,'sha256'),'hex')),
  'employee',ff_private.ff360_reference_content_status(e.snapshot_hash,encode(extensions.digest(employee.rows::text,'sha256'),'hex')))
 FROM supplier,employee,ff_private.ff360_supplier_sync_state s,ff_private.ff360_employee_sync_state e WHERE s.singleton AND e.singleton
$fn$;
REVOKE ALL ON FUNCTION ff_private.ff360_reference_content_status(text,text) FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION ff_private.ff360_reference_local_content_integrity() FROM PUBLIC,anon,authenticated,service_role;
CREATE OR REPLACE FUNCTION ff_private.ff360_reference_sync_health(p_branch uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
 SET search_path TO ''
AS $function$
DECLARE t timestamptz:=statement_timestamp(); s ff_private.ff360_supplier_sync_state%ROWTYPE; e ff_private.ff360_employee_sync_state%ROWTYPE; active boolean; worker text; target_revision bigint; sc bigint; ec bigint; sm bigint; em bigint; attempts jsonb; integrity jsonb;
BEGIN
 IF p_branch IS NOT NULL OR NOT ff_private.ff360_manager_context(NULL) THEN RETURN NULL;END IF;
 SELECT * INTO s FROM ff_private.ff360_supplier_sync_state WHERE singleton;
 IF NOT FOUND THEN RETURN NULL;END IF;
 SELECT * INTO e FROM ff_private.ff360_employee_sync_state WHERE singleton;
 IF NOT FOUND THEN RETURN NULL;END IF;
 active:=EXISTS(SELECT 1 FROM cron.job WHERE jobname='ff360_supplier_master_sync_v1' AND cron.job.active);
 SELECT status INTO worker FROM ff_private.ff360_supplier_sync_requests ORDER BY created_at DESC,id DESC LIMIT 1;
 worker:=coalesce(worker,'none');
 target_revision:=greatest(s.revision,s.requested_revision);
 integrity:=ff_private.ff360_reference_local_content_integrity();
 SELECT count(*),count(*) FILTER(WHERE source_revision IS DISTINCT FROM s.revision) INTO sc,sm FROM ff_private.ff360_purchase_supplier_refs WHERE source_present AND source_revision IS NOT NULL;
 SELECT count(*),count(*) FILTER(WHERE source_revision IS DISTINCT FROM e.revision) INTO ec,em FROM ff_private.ff360_employee_master_refs WHERE source_present;
 SELECT jsonb_build_object('total',count(*),'success',count(*) FILTER(WHERE status='success'),'failed',count(*) FILTER(WHERE status='failed'),'expired',count(*) FILTER(WHERE status='expired'),'queued',count(*) FILTER(WHERE status='queued'),'claimed',count(*) FILTER(WHERE status='claimed')) INTO attempts FROM ff_private.ff360_supplier_sync_requests WHERE created_at>=t-interval '24 hours' AND created_at<=t;
 RETURN jsonb_build_object('schema_version',1,'source','ff360_reference_sync_health','scope','global_reference_sync_only','branch_id',NULL,'mode','existing_read_only','as_of',t,'window_start',t-interval '24 hours','job_active',active,'latest_worker_status',worker,'attempts',attempts,
 'supplier',jsonb_build_object('status',CASE WHEN integrity->>'supplier'='matched' THEN ff_private.ff360_reference_sync_status(t,active,s.revision,target_revision,s.row_count,sc,sm,s.last_success_at,s.checked_at,worker) ELSE coalesce(integrity->>'supplier','unavailable') END,'content_integrity',coalesce(integrity->>'supplier','unavailable'),'revision',s.revision,'requested_revision',target_revision,'source_count',s.row_count,'local_count',sc,'revision_mismatches',sm,'last_success_at',s.last_success_at,'checked_at',s.checked_at),
 'employee',jsonb_build_object('status',CASE WHEN integrity->>'employee'='matched' THEN ff_private.ff360_reference_sync_status(t,active,e.revision,target_revision,e.row_count,ec,em,e.last_success_at,e.last_success_at,worker) ELSE coalesce(integrity->>'employee','unavailable') END,'content_integrity',coalesce(integrity->>'employee','unavailable'),'revision',e.revision,'requested_revision',target_revision,'source_count',e.row_count,'local_count',ec,'revision_mismatches',em,'last_success_at',e.last_success_at,'checked_at',e.last_success_at));
END $function$;
DO $qa$
DECLARE a text:=repeat('a',64);b text:=repeat('b',64); v jsonb;
BEGIN
 IF ff_private.ff360_reference_content_status(a,a)<>'matched' THEN RAISE EXCEPTION 'equal'; END IF;
 IF ff_private.ff360_reference_content_status(a,b)<>'inconsistent' THEN RAISE EXCEPTION 'changed'; END IF;
 IF ff_private.ff360_reference_content_status(NULL,a)<>'unavailable' THEN RAISE EXCEPTION 'missing expected'; END IF;
 IF ff_private.ff360_reference_content_status(a,NULL)<>'unavailable' THEN RAISE EXCEPTION 'missing actual'; END IF;
 IF ff_private.ff360_reference_content_status('bad','bad')<>'unavailable' THEN RAISE EXCEPTION 'invalid digest'; END IF;
 IF ff_private.ff360_reference_content_status(a,upper(a))<>'unavailable' THEN RAISE EXCEPTION 'noncanonical digest'; END IF;
 IF ff_private.ff360_reference_content_status(
  encode(extensions.digest('[{"value":1}]'::jsonb::text,'sha256'),'hex'),
  encode(extensions.digest('[{"value":2}]'::jsonb::text,'sha256'),'hex'))<>'inconsistent' THEN RAISE EXCEPTION 'same row count changed content'; END IF;
 v:=ff_private.ff360_reference_local_content_integrity();
 IF v IS DISTINCT FROM '{"supplier":"matched","employee":"matched"}'::jsonb THEN RAISE EXCEPTION 'current local source integrity requires review'; END IF;
 IF ff_private.ff360_reference_sync_health(NULL) IS NOT NULL OR ff_private.ff360_reference_sync_health('00000000-0000-0000-0000-000000000001'::uuid) IS NOT NULL THEN RAISE EXCEPTION 'unbound or branch scope exposed'; END IF;
 IF EXISTS(SELECT 1 FROM pg_roles r CROSS JOIN pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace WHERE r.rolname IN ('anon','authenticated','service_role') AND n.nspname='ff_private' AND p.proname IN ('ff360_reference_content_status','ff360_reference_local_content_integrity','ff360_reference_sync_health') AND has_function_privilege(r.rolname,p.oid,'EXECUTE')) THEN RAISE EXCEPTION 'direct client grant'; END IF;
END $qa$;
