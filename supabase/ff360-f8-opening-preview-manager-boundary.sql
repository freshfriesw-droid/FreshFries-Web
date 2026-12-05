-- F8: private server-side manager boundary for non-posting opening previews.
-- Trusted server must validate bearer token and derive actor/session from that token.
-- No client EXECUTE, no new grants, no posting, no storage or external calls.
CREATE FUNCTION ff_private.ff360_opening_preview_manager(p_actor uuid,p_session uuid,p_domain text,p_payload jsonb)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY INVOKER SET search_path TO ''
AS $fn$
DECLARE result jsonb;
BEGIN
 IF ff_private.ff360_master_editor_authorized(p_actor,p_session) IS DISTINCT FROM true THEN
  RAISE EXCEPTION 'manager session required' USING ERRCODE='42501';
 END IF;
 IF p_domain IS NULL OR p_domain NOT IN ('gl','inventory') OR jsonb_typeof(p_payload) IS DISTINCT FROM 'object' OR octet_length(p_payload::text)>100000 THEN
  RAISE EXCEPTION 'invalid opening preview request' USING ERRCODE='22023';
 END IF;
 IF p_domain='gl' THEN result:=ff_private.ff360_gl_opening_import_preview(p_payload);
 ELSE result:=ff_private.ff360_inventory_opening_import_preview(p_payload); END IF;
 IF jsonb_typeof(result) IS DISTINCT FROM 'object' OR result->'posting_allowed' IS DISTINCT FROM 'false'::jsonb THEN
  RAISE EXCEPTION 'opening preview contract violation' USING ERRCODE='55000';
 END IF;
 RETURN jsonb_build_object('domain',p_domain,'mode','preview_only','result',result);
END; $fn$;
REVOKE ALL ON FUNCTION ff_private.ff360_opening_preview_manager(uuid,uuid,text,jsonb) FROM PUBLIC, anon, authenticated, service_role;
DO $verify$
BEGIN
 IF has_function_privilege('anon','ff_private.ff360_opening_preview_manager(uuid,uuid,text,jsonb)','EXECUTE') OR has_function_privilege('authenticated','ff_private.ff360_opening_preview_manager(uuid,uuid,text,jsonb)','EXECUTE') OR has_function_privilege('service_role','ff_private.ff360_opening_preview_manager(uuid,uuid,text,jsonb)','EXECUTE') THEN RAISE EXCEPTION 'manager boundary exposed'; END IF;
END; $verify$;
