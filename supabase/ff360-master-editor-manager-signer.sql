-- Manager-only master editing gateway: validate actual account/session; sign typed commands.
BEGIN;
CREATE FUNCTION ff_private.ff360_master_editor_authorized(p_actor uuid,p_session uuid) RETURNS boolean LANGUAGE sql STABLE SET search_path TO '' AS $fn$
SELECT p_actor IS NOT NULL AND p_session IS NOT NULL AND EXISTS(SELECT 1 FROM public.ff_profiles p JOIN auth.sessions s ON s.user_id=p.user_id WHERE p.user_id=p_actor AND p.active AND p.role='manager' AND s.id=p_session AND (s.not_after IS NULL OR s.not_after>now()));
$fn$;
CREATE FUNCTION ff_private.ff360_master_editor_list(p_actor uuid,p_session uuid,p_domain text) RETURNS jsonb LANGUAGE plpgsql STABLE SET search_path TO '' AS $fn$
DECLARE rows jsonb;rev bigint;
BEGIN
 IF NOT ff_private.ff360_master_editor_authorized(p_actor,p_session) THEN RAISE EXCEPTION 'manager session required' USING ERRCODE='42501';END IF;
 IF p_domain='supplier' THEN
 SELECT revision INTO STRICT rev FROM ff_private.ff360_supplier_sync_state WHERE singleton;
 SELECT coalesce(jsonb_agg(jsonb_build_object('record_key',supplier_id,'data',master_data,'expected_hash',encode(extensions.digest(master_data::text,'sha256'),'hex')) ORDER BY master_data->>'name',supplier_id),'[]'::jsonb) INTO rows FROM ff_private.ff360_purchase_supplier_refs WHERE source_present AND master_data IS NOT NULL;
 ELSIF p_domain='employee' THEN
 SELECT revision INTO STRICT rev FROM ff_private.ff360_employee_sync_state WHERE singleton;
 SELECT coalesce(jsonb_agg(jsonb_build_object('record_key',employee_code,'data',master_data,'expected_hash',encode(extensions.digest(master_data::text,'sha256'),'hex')) ORDER BY employee_code),'[]'::jsonb) INTO rows FROM ff_private.ff360_employee_master_refs WHERE source_present;
 ELSE RAISE EXCEPTION 'invalid editor domain' USING ERRCODE='22023';END IF;
 RETURN jsonb_build_object('source','knowledge_hub_mirror','revision',rev,'rows',rows);
END $fn$;
CREATE FUNCTION ff_private.ff360_master_editor_sign(p_actor uuid,p_session uuid,p_request jsonb) RETURNS jsonb LANGUAGE plpgsql SET search_path TO '' AS $fn$
DECLARE payload jsonb;key_hash text;domain text;op text;req uuid;fields jsonb;
BEGIN
 IF NOT ff_private.ff360_master_editor_authorized(p_actor,p_session) THEN RAISE EXCEPTION 'manager session required' USING ERRCODE='42501';END IF;
 IF jsonb_typeof(p_request) IS DISTINCT FROM 'object' OR octet_length(p_request::text)>35000 OR NOT (p_request ?& ARRAY['request_id','domain','operation','record_key','expected_hash','fields']) OR (p_request-ARRAY['request_id','domain','operation','record_key','expected_hash','fields'])<>'{}'::jsonb THEN RAISE EXCEPTION 'invalid edit envelope' USING ERRCODE='22023';END IF;
 req:=(p_request->>'request_id')::uuid;domain:=p_request->>'domain';op:=p_request->>'operation';fields:=p_request->'fields';
 IF req IS NULL OR domain IS NULL OR domain NOT IN ('supplier','employee') OR op IS NULL OR op NOT IN ('create','update') OR jsonb_typeof(fields) IS DISTINCT FROM 'object' OR fields='{}'::jsonb THEN RAISE EXCEPTION 'invalid edit command' USING ERRCODE='22023';END IF;
 SELECT encode(extensions.digest(decrypted_secret,'sha256'),'hex') INTO STRICT key_hash FROM vault.decrypted_secrets WHERE name='ff360_master_edit_signing_seed';
 payload:=p_request||jsonb_build_object('actor_id',p_actor,'issued_at',floor(extract(epoch from clock_timestamp()))::bigint);
 RETURN jsonb_build_object('payload',payload,'signature',encode(extensions.hmac('ff360-master-edit-v1:'||payload::text,key_hash,'sha256'),'hex'));
END $fn$;
REVOKE ALL ON FUNCTION ff_private.ff360_master_editor_authorized(uuid,uuid),ff_private.ff360_master_editor_list(uuid,uuid,text),ff_private.ff360_master_editor_sign(uuid,uuid,jsonb) FROM PUBLIC,anon,authenticated,service_role;
DO $qa$
DECLARE m uuid;ms uuid;nonmanager uuid;nonmanager_session uuid;r jsonb;
BEGIN
 IF ff_private.ff360_master_editor_authorized(NULL,NULL) OR ff_private.ff360_master_editor_authorized(gen_random_uuid(),gen_random_uuid()) THEN RAISE EXCEPTION 'invalid session accepted';END IF;
 SELECT p.user_id,s.id INTO m,ms FROM public.ff_profiles p JOIN auth.sessions s ON s.user_id=p.user_id WHERE p.role='manager' AND p.active AND (s.not_after IS NULL OR s.not_after>now()) ORDER BY s.created_at DESC LIMIT 1;
 IF m IS NULL THEN RAISE EXCEPTION 'manager session fixture unavailable';END IF;
 r:=ff_private.ff360_master_editor_list(m,ms,'employee');
 IF jsonb_array_length(r->'rows')<>(SELECT count(*) FROM ff_private.ff360_employee_master_refs WHERE source_present) OR EXISTS(SELECT 1 FROM jsonb_array_elements(r->'rows') a(x) WHERE x ? 'salary_reference') THEN RAISE EXCEPTION 'editor read contract mismatch';END IF;
 SELECT p.user_id,s.id INTO nonmanager,nonmanager_session FROM public.ff_profiles p JOIN auth.sessions s ON s.user_id=p.user_id WHERE p.role<>'manager' AND p.active AND (s.not_after IS NULL OR s.not_after>now()) ORDER BY s.created_at DESC LIMIT 1;
 IF nonmanager IS NOT NULL AND ff_private.ff360_master_editor_authorized(nonmanager,nonmanager_session) THEN RAISE EXCEPTION 'nonmanager accepted';END IF;
 BEGIN PERFORM ff_private.ff360_master_editor_sign(m,gen_random_uuid(),'{}');RAISE EXCEPTION 'invalid session signing';EXCEPTION WHEN insufficient_privilege THEN NULL;END;
END $qa$;
COMMIT;