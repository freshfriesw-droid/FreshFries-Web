BEGIN;
-- D132: documented service-level projection of decision 132, not runtime connection evidence.
-- Preserve existing 12 destination groups, manager envelope, grants and all integration gates.
DO $baseline$
BEGIN
 IF md5(pg_get_functiondef('ff_private.ff360_center_auxiliary(uuid)'::regprocedure))<>'72b4d14245a9e4eae457d836a6feaf9e'
 OR md5(pg_get_functiondef('ff_private.ff360_integration_catalog(uuid)'::regprocedure))<>'3977f16e9f056b987e76fed1be0d6061'
 OR md5(pg_get_functiondef('ff_private.ff360_manager_context(uuid)'::regprocedure))<>'441ef8fc5e10efcfb9d6eb44ffdff820'
 OR (SELECT count(*) FROM ff_private.ff360_integration_registry)<>12
 OR EXISTS(SELECT 1 FROM ff_private.ff360_integration_registry WHERE shell_enabled)
 OR to_regprocedure('ff_private.ff360_integration_service_reference_data()') IS NOT NULL
 OR to_regprocedure('ff_private.ff360_integration_service_reference(uuid)') IS NOT NULL
 THEN RAISE EXCEPTION 'D132 baseline changed';END IF;
END $baseline$;
CREATE FUNCTION ff_private.ff360_integration_service_reference_data()
RETURNS jsonb LANGUAGE sql STABLE SET search_path TO '' AS $fn$
 WITH data AS (SELECT $rows$[{"service_key":"supabase","title":"Supabase","category":"core","reference_state":"recorded_existing","destination_key":null},{"service_key":"github","title":"GitHub","category":"core","reference_state":"recorded_existing","destination_key":"github"},{"service_key":"cloudflare","title":"Cloudflare","category":"core","reference_state":"partial","destination_key":null},{"service_key":"google_cloud","title":"Google Cloud","category":"core","reference_state":"pending","destination_key":"google_cloud_services"},{"service_key":"google_business","title":"Google Business Profile","category":"digital","reference_state":"pending","destination_key":"google_business"},{"service_key":"google_maps","title":"Google Maps Platform","category":"digital","reference_state":"roadmap","destination_key":"google_maps"},{"service_key":"whatsapp_business","title":"WhatsApp Business","category":"digital","reference_state":"unverified","destination_key":"whatsapp_business"},{"service_key":"instagram","title":"Instagram","category":"digital","reference_state":"planned","destination_key":"meta_social"},{"service_key":"facebook","title":"Facebook","category":"digital","reference_state":"planned","destination_key":"meta_social"},{"service_key":"canva","title":"Canva","category":"digital","reference_state":"roadmap","destination_key":"canva"},{"service_key":"windsor","title":"Windsor.ai","category":"digital","reference_state":"roadmap","destination_key":"windsor"},{"service_key":"google_analytics","title":"Google Analytics","category":"future","reference_state":"future","destination_key":"google_analytics_search"},{"service_key":"google_search_console","title":"Google Search Console","category":"future","reference_state":"future","destination_key":"google_analytics_search"},{"service_key":"firebase_cloud_messaging","title":"Firebase Cloud Messaging","category":"future","reference_state":"future","destination_key":"google_cloud_services"},{"service_key":"google_ads","title":"Google Ads","category":"future","reference_state":"future","destination_key":"google_cloud_services"},{"service_key":"google_drive","title":"Google Drive","category":"future","reference_state":"future","destination_key":"google_workspace"},{"service_key":"google_sheets","title":"Google Sheets","category":"future","reference_state":"future","destination_key":"google_workspace"},{"service_key":"google_docs","title":"Google Docs","category":"future","reference_state":"future","destination_key":"google_workspace"},{"service_key":"gmail","title":"Gmail","category":"future","reference_state":"future","destination_key":"google_workspace"},{"service_key":"google_calendar","title":"Google Calendar","category":"future","reference_state":"future","destination_key":"google_workspace"},{"service_key":"google_cloud_storage","title":"Google Cloud Storage","category":"future","reference_state":"future","destination_key":"google_cloud_services"},{"service_key":"google_cloud_run","title":"Google Cloud Run","category":"future","reference_state":"future","destination_key":"google_cloud_services"},{"service_key":"google_cloud_vision","title":"Google Cloud Vision","category":"future","reference_state":"future","destination_key":"google_cloud_services"},{"service_key":"bigquery","title":"BigQuery","category":"future","reference_state":"future","destination_key":"google_cloud_services"},{"service_key":"vertex_ai","title":"Vertex AI","category":"future","reference_state":"future","destination_key":"google_cloud_services"},{"service_key":"openai_api","title":"OpenAI API","category":"future","reference_state":"future","destination_key":null},{"service_key":"youtube_data_api","title":"YouTube Data API","category":"future","reference_state":"future","destination_key":"google_cloud_services"},{"service_key":"telegram","title":"Telegram","category":"future","reference_state":"future","destination_key":"telegram"}]$rows$::jsonb AS rows)
 SELECT CASE WHEN EXISTS (
  SELECT 1 FROM jsonb_array_elements(data.rows) r
  WHERE r->>'destination_key' IS NOT NULL AND NOT EXISTS (SELECT 1 FROM ff_private.ff360_integration_registry i WHERE i.destination_key=r->>'destination_key')
 ) THEN NULL ELSE jsonb_build_object('schema_version',1,'source','decision_132','scope','global_manager_only','mode','documented_reference_only','branch_id',NULL,'connection_verified',false,'activation_authorized',false,'services',data.rows) END FROM data
$fn$;
CREATE FUNCTION ff_private.ff360_integration_service_reference(p_branch uuid)
RETURNS jsonb LANGUAGE sql STABLE SET search_path TO '' AS $fn$
 SELECT CASE WHEN p_branch IS NULL AND ff_private.ff360_manager_context(NULL::uuid) THEN ff_private.ff360_integration_service_reference_data() ELSE NULL END
$fn$;
REVOKE ALL ON FUNCTION ff_private.ff360_integration_service_reference_data(),ff_private.ff360_integration_service_reference(uuid) FROM PUBLIC,anon,authenticated,service_role;
DO $patch$
DECLARE d text;patched text;old_acl aclitem[];old_owner oid;old_vol "char";old_def boolean;old_config text[];anchor constant text:=$a$'development_progress',ff_private.ff360_progress_dashboard(p_branch))$a$;
BEGIN
 SELECT pg_get_functiondef(p.oid),p.proacl,p.proowner,p.provolatile,p.prosecdef,p.proconfig INTO d,old_acl,old_owner,old_vol,old_def,old_config FROM pg_proc p WHERE p.oid='ff_private.ff360_center_auxiliary(uuid)'::regprocedure;
 IF (length(d)-length(replace(d,anchor,'')))/length(anchor)<>1 THEN RAISE EXCEPTION 'auxiliary anchor changed';END IF;
 patched:=replace(d,anchor,$a$'development_progress',ff_private.ff360_progress_dashboard(p_branch),'integration_service_reference',ff_private.ff360_integration_service_reference(p_branch))$a$);
 EXECUTE patched;
 IF NOT EXISTS(SELECT 1 FROM pg_proc p WHERE p.oid='ff_private.ff360_center_auxiliary(uuid)'::regprocedure AND ROW(p.proacl,p.proowner,p.provolatile,p.prosecdef,p.proconfig) IS NOT DISTINCT FROM ROW(old_acl,old_owner,old_vol,old_def,old_config)) THEN RAISE EXCEPTION 'auxiliary attributes changed';END IF;
END $patch$;
COMMIT;
