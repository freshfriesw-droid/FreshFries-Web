-- F10 narrow source-side release review queue for decision 61 descriptions.
-- Content approval is not permission to write to an external platform. No worker/network/grants.
BEGIN;
CREATE TABLE kh.ff360_sync_release_review(
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),request_id uuid NOT NULL UNIQUE,
 source_record bigint NOT NULL REFERENCES kh."البنود_والمعلومات"("معرف_البند"),
 source_version bigint NOT NULL REFERENCES kh."سجل_تعديلات_البنود"("معرف_النسخة"),
 content_decision bigint NOT NULL REFERENCES kh."القرارات_والاعتمادات"("معرف_القرار"),
 source_hash text NOT NULL CHECK(source_hash ~ '^[0-9a-f]{64}$'),
 destination text NOT NULL CHECK(destination IN ('digital_menu','google_business')),
 destination_scope text NOT NULL CHECK(destination_scope IN ('all_menu','cairo','sam_mall','khamseen')),
 field_key text NOT NULL CHECK(field_key='marketing_description'),
 state text NOT NULL DEFAULT 'blocked_destination_approval' CHECK(state='blocked_destination_approval'),
 created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 CHECK((destination='digital_menu' AND destination_scope='all_menu') OR (destination='google_business' AND destination_scope IN ('cairo','sam_mall','khamseen'))),
 UNIQUE(source_version,destination,destination_scope,field_key));
ALTER TABLE kh.ff360_sync_release_review ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON kh.ff360_sync_release_review FROM PUBLIC,anon,authenticated,service_role;
CREATE FUNCTION kh.ff360_enqueue_description_review(p_request uuid,p_version bigint,p_destination text,p_scope text,p_field text)
RETURNS uuid LANGUAGE plpgsql SET search_path TO '' AS $fn$
DECLARE latest_version bigint; snapshot jsonb; current_content jsonb; current_state text; old kh.ff360_sync_release_review%ROWTYPE; key_id uuid; digest_value text;
BEGIN
 IF p_request IS NULL OR p_version IS NULL OR p_field IS DISTINCT FROM 'marketing_description' OR NOT coalesce((p_destination='digital_menu' AND p_scope='all_menu') OR (p_destination='google_business' AND p_scope IN ('cairo','sam_mall','khamseen')),false) THEN RAISE EXCEPTION 'release review scope not allowed' USING ERRCODE='22023';END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended('ff360-release-review:'||p_request::text,0));
 SELECT "المحتوى","الحالة" INTO STRICT current_content,current_state FROM kh."البنود_والمعلومات" WHERE "معرف_البند"=190 FOR SHARE;
 SELECT "معرف_النسخة","لقطة_البيانات" INTO STRICT latest_version,snapshot FROM kh."سجل_تعديلات_البنود" WHERE "معرف_البند"=190 ORDER BY "معرف_النسخة" DESC LIMIT 1;
 IF p_version<>latest_version OR snapshot->'المحتوى' IS DISTINCT FROM current_content OR current_state IS DISTINCT FROM 'معتمد' OR current_content->>'status' IS DISTINCT FROM 'approved' OR NOT EXISTS(SELECT 1 FROM kh."القرارات_والاعتمادات" WHERE "معرف_القرار"=61 AND "الحالة"='معتمد') THEN RAISE EXCEPTION 'approved current source version required' USING ERRCODE='22023';END IF;
 digest_value:=encode(extensions.digest(snapshot::text,'sha256'),'hex');
 SELECT * INTO old FROM kh.ff360_sync_release_review WHERE request_id=p_request;
 IF FOUND THEN
 IF ROW(old.source_version,old.destination,old.destination_scope,old.field_key,old.source_hash) IS DISTINCT FROM ROW(p_version,p_destination,p_scope,p_field,digest_value) THEN RAISE EXCEPTION 'release request conflict' USING ERRCODE='23505';END IF;
 RETURN old.id;END IF;
 INSERT INTO kh.ff360_sync_release_review(request_id,source_record,source_version,content_decision,source_hash,destination,destination_scope,field_key)
 VALUES(p_request,190,p_version,61,digest_value,p_destination,p_scope,p_field)
 ON CONFLICT(source_version,destination,destination_scope,field_key) DO NOTHING RETURNING id INTO key_id;
 IF key_id IS NULL THEN SELECT id INTO STRICT key_id FROM kh.ff360_sync_release_review WHERE source_version=p_version AND destination=p_destination AND destination_scope=p_scope AND field_key=p_field AND source_hash=digest_value;END IF;
 RETURN key_id;
END $fn$;
CREATE FUNCTION kh.ff360_sync_response_disposition(p_http_status integer,p_attempt integer,p_retry_after_seconds integer DEFAULT NULL)
RETURNS text LANGUAGE plpgsql IMMUTABLE SET search_path TO '' AS $fn$
BEGIN
 IF p_http_status IS NULL OR p_http_status NOT BETWEEN 100 AND 599 OR p_attempt IS NULL OR p_attempt NOT BETWEEN 1 AND 10 OR p_retry_after_seconds<0 THEN RAISE EXCEPTION 'invalid response metadata' USING ERRCODE='22023';END IF;
 IF p_http_status BETWEEN 200 AND 299 THEN RETURN 'independent_verification_required';END IF;
 IF p_http_status IN (401,403) THEN RETURN 'blocked_authorization';END IF;
 IF p_http_status=409 OR p_http_status=412 THEN RETURN 'blocked_conflict';END IF;
 IF p_http_status=429 THEN RETURN CASE WHEN p_attempt>=5 THEN 'manual_review_retry_limit' WHEN p_retry_after_seconds IS NULL THEN 'retry_backoff_required' ELSE 'retry_after_required' END;END IF;
 IF p_http_status BETWEEN 500 AND 599 OR p_http_status=408 THEN RETURN CASE WHEN p_attempt>=5 THEN 'manual_review_retry_limit' ELSE 'retry_backoff_required' END;END IF;
 RETURN 'manual_review';
END $fn$;
REVOKE ALL ON FUNCTION kh.ff360_enqueue_description_review(uuid,bigint,text,text,text),kh.ff360_sync_response_disposition(integer,integer,integer) FROM PUBLIC,anon,authenticated,service_role;
DO $qa$
DECLARE version_key bigint; old_version bigint; request_key uuid:=gen_random_uuid(); x uuid;y uuid;n bigint;
BEGIN
 SELECT count(*) INTO n FROM kh.ff360_sync_release_review;
 SELECT max("معرف_النسخة"),min("معرف_النسخة") INTO version_key,old_version FROM kh."سجل_تعديلات_البنود" WHERE "معرف_البند"=190;
 IF version_key=old_version THEN RAISE EXCEPTION 'version fixture unavailable';END IF;
 BEGIN
 x:=kh.ff360_enqueue_description_review(request_key,version_key,'google_business','cairo','marketing_description');
 y:=kh.ff360_enqueue_description_review(request_key,version_key,'google_business','cairo','marketing_description');
 IF x IS DISTINCT FROM y OR x IS DISTINCT FROM kh.ff360_enqueue_description_review(gen_random_uuid(),version_key,'google_business','cairo','marketing_description') THEN RAISE EXCEPTION 'queue idempotency failure';END IF;
 IF NOT EXISTS(SELECT 1 FROM kh.ff360_sync_release_review WHERE id=x AND state='blocked_destination_approval') THEN RAISE EXCEPTION 'external approval gate not blocked';END IF;
 BEGIN PERFORM kh.ff360_enqueue_description_review(request_key,version_key,'google_business','khamseen','marketing_description');RAISE EXCEPTION 'request reuse accepted';EXCEPTION WHEN unique_violation THEN NULL;END;
 BEGIN PERFORM kh.ff360_enqueue_description_review(gen_random_uuid(),old_version,'google_business','cairo','marketing_description');RAISE EXCEPTION 'stale source accepted';EXCEPTION WHEN SQLSTATE '22023' THEN NULL;END;
 BEGIN PERFORM kh.ff360_enqueue_description_review(gen_random_uuid(),version_key,'google_business','old_suspended','marketing_description');RAISE EXCEPTION 'excluded location accepted';EXCEPTION WHEN SQLSTATE '22023' THEN NULL;END;
 BEGIN PERFORM kh.ff360_enqueue_description_review(gen_random_uuid(),version_key,'digital_menu','all_menu','allergens');RAISE EXCEPTION 'private field accepted';EXCEPTION WHEN SQLSTATE '22023' THEN NULL;END;
 IF kh.ff360_sync_response_disposition(401,1,NULL)<>'blocked_authorization' OR kh.ff360_sync_response_disposition(403,1,NULL)<>'blocked_authorization' OR kh.ff360_sync_response_disposition(429,1,30)<>'retry_after_required' OR kh.ff360_sync_response_disposition(429,5,30)<>'manual_review_retry_limit' OR kh.ff360_sync_response_disposition(412,1,NULL)<>'blocked_conflict' OR kh.ff360_sync_response_disposition(503,2,NULL)<>'retry_backoff_required' OR kh.ff360_sync_response_disposition(200,1,NULL)<>'independent_verification_required' THEN RAISE EXCEPTION 'response disposition mismatch';END IF;
 RAISE EXCEPTION USING ERRCODE='ZX001',MESSAGE='rollback queue QA';
 EXCEPTION WHEN SQLSTATE 'ZX001' THEN NULL;END;
 IF (SELECT count(*) FROM kh.ff360_sync_release_review)<>n THEN RAISE EXCEPTION 'queue fixture residue';END IF;
 IF EXISTS(SELECT 1 FROM unnest(ARRAY['anon','authenticated','service_role']) AS roles(role_name) WHERE has_table_privilege(roles.role_name,'kh.ff360_sync_release_review','SELECT') OR has_function_privilege(roles.role_name,'kh.ff360_enqueue_description_review(uuid,bigint,text,text,text)','EXECUTE')) THEN RAISE EXCEPTION 'queue exposed';END IF;
END $qa$;
COMMIT;