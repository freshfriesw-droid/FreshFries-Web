-- F10 Knowledge Hub only. Exact binding for decision 61 and verified description snapshot 236.
-- Applied migration 20261204045827; no external dispatch or destination authorization.
-- Acceptance: 9/9 transactional test; zero residual review rows; unchanged private ACL.
BEGIN;
CREATE OR REPLACE FUNCTION kh.ff360_enqueue_description_review(p_request uuid, p_version bigint, p_destination text, p_scope text, p_field text)
 RETURNS uuid
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
DECLARE latest_version bigint; snapshot jsonb; current_content jsonb; current_state text; old kh.ff360_sync_release_review%ROWTYPE; key_id uuid; digest_value text;
BEGIN
 IF p_request IS NULL OR p_version IS NULL OR p_field IS DISTINCT FROM 'marketing_description' OR NOT coalesce((p_destination='digital_menu' AND p_scope='all_menu') OR (p_destination='google_business' AND p_scope IN ('cairo','sam_mall','khamseen')),false) THEN RAISE EXCEPTION 'release review scope not allowed' USING ERRCODE='22023';END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended('ff360-release-review:'||p_request::text,0));
 SELECT "المحتوى","الحالة" INTO STRICT current_content,current_state FROM kh."البنود_والمعلومات" WHERE "معرف_البند"=190 FOR SHARE;
 SELECT "معرف_النسخة","لقطة_البيانات" INTO STRICT latest_version,snapshot FROM kh."سجل_تعديلات_البنود" WHERE "معرف_البند"=190 ORDER BY "معرف_النسخة" DESC LIMIT 1;
 IF p_version<>latest_version OR snapshot->'المحتوى' IS DISTINCT FROM current_content OR current_state IS DISTINCT FROM 'معتمد' OR current_content->>'status' IS DISTINCT FROM 'approved' OR NOT EXISTS(SELECT 1 FROM kh."القرارات_والاعتمادات" WHERE "معرف_القرار"=61 AND "الحالة"='معتمد') THEN RAISE EXCEPTION 'approved current source version required' USING ERRCODE='22023';END IF;
 digest_value:=encode(extensions.digest(snapshot::text,'sha256'),'hex');
 -- Decision 61 approves only the verified snapshot of the 26 descriptions.
 -- A future approved version requires an explicit new decision/version binding.
 IF p_version IS DISTINCT FROM 236::bigint OR digest_value IS DISTINCT FROM '9532c06178bb2542d7ce4c4572ef67813ade861445034550fcfb41e78027d656' THEN
  RAISE EXCEPTION 'description decision/version binding required' USING ERRCODE='22023';
 END IF;
 SELECT * INTO old FROM kh.ff360_sync_release_review WHERE request_id=p_request;
 IF FOUND THEN
 IF ROW(old.source_version,old.destination,old.destination_scope,old.field_key,old.source_hash) IS DISTINCT FROM ROW(p_version,p_destination,p_scope,p_field,digest_value) THEN RAISE EXCEPTION 'release request conflict' USING ERRCODE='23505';END IF;
 RETURN old.id;END IF;
 INSERT INTO kh.ff360_sync_release_review(request_id,source_record,source_version,content_decision,source_hash,destination,destination_scope,field_key)
 VALUES(p_request,190,p_version,61,digest_value,p_destination,p_scope,p_field)
 ON CONFLICT(source_version,destination,destination_scope,field_key) DO NOTHING RETURNING id INTO key_id;
 IF key_id IS NULL THEN SELECT id INTO STRICT key_id FROM kh.ff360_sync_release_review WHERE source_version=p_version AND destination=p_destination AND destination_scope=p_scope AND field_key=p_field AND source_hash=digest_value;END IF;
 RETURN key_id;
END $function$;
COMMIT;
