-- Preserve the existing private manager boundary, recheck scope and actual expiry before response.
BEGIN;
DO $guard$
DECLARE p record; saved jsonb;
BEGIN
 IF md5(pg_get_functiondef('ff_private.ff360_master_editor_authorized(uuid,uuid)'::regprocedure))<>'da9a5bda91a016f7e53961b51a66a6ee' THEN RAISE EXCEPTION 'ff360_master_editor_authorized baseline changed';END IF;
 IF md5(pg_get_functiondef('ff_private.ff360_material_master_intake_manager(uuid,uuid,text,jsonb)'::regprocedure))<>'8b59fa815b3fefadecc0834442df6642' THEN RAISE EXCEPTION 'ff360_material_master_intake_manager baseline changed';END IF;
 IF md5(pg_get_functiondef('ff_private.ff360_opening_preview_manager(uuid,uuid,text,jsonb)'::regprocedure))<>'007b83f31f3373ed42192cbc03628aa8' THEN RAISE EXCEPTION 'ff360_opening_preview_manager baseline changed';END IF;
 IF md5(pg_get_functiondef('ff_private.ff360_pos_linked_preview_manager(uuid,uuid,uuid,text,uuid)'::regprocedure))<>'67299fabc600c4cb2a72d122cb3637eb' THEN RAISE EXCEPTION 'ff360_pos_linked_preview_manager baseline changed';END IF;
 IF md5(pg_get_functiondef('ff_private.ff360_pos_preview_manager(uuid,uuid,uuid,jsonb,jsonb)'::regprocedure))<>'e97d3b947da34b8f12641672452f164f' THEN RAISE EXCEPTION 'ff360_pos_preview_manager baseline changed';END IF;
 IF md5(pg_get_functiondef('ff_private.ff360_structural_master_intake_manager(uuid,uuid,text,jsonb)'::regprocedure))<>'43fc894386a720da845dc3600782f705' THEN RAISE EXCEPTION 'ff360_structural_master_intake_manager baseline changed';END IF;
 CREATE TEMP TABLE ff360_manager_preview_guard_before ON COMMIT DROP AS SELECT oid,proacl,proowner,prosecdef,proconfig,proparallel,prorettype,proargtypes FROM pg_proc WHERE oid IN ('ff_private.ff360_master_editor_authorized(uuid,uuid)'::regprocedure,'ff_private.ff360_material_master_intake_manager(uuid,uuid,text,jsonb)'::regprocedure,'ff_private.ff360_opening_preview_manager(uuid,uuid,text,jsonb)'::regprocedure,'ff_private.ff360_pos_linked_preview_manager(uuid,uuid,uuid,text,uuid)'::regprocedure,'ff_private.ff360_pos_preview_manager(uuid,uuid,uuid,jsonb,jsonb)'::regprocedure,'ff_private.ff360_structural_master_intake_manager(uuid,uuid,text,jsonb)'::regprocedure);
END $guard$;
CREATE OR REPLACE FUNCTION ff_private.ff360_master_editor_authorized(p_actor uuid, p_session uuid)
 RETURNS boolean
 LANGUAGE sql
 VOLATILE
 SET search_path TO ''
AS $function$
 SELECT p_actor IS NOT NULL AND p_session IS NOT NULL AND EXISTS(
   SELECT 1 FROM public.ff_profiles p
   JOIN auth.sessions s ON s.user_id=p.user_id
   JOIN auth.users u ON u.id=p.user_id
   WHERE p.user_id=p_actor AND p.active AND p.role='manager' AND s.id=p_session
   AND u.deleted_at IS NULL
   AND (u.banned_until IS NULL OR u.banned_until<=clock_timestamp())
   AND (s.not_after IS NULL OR s.not_after>clock_timestamp())
   AND NOT EXISTS(
     SELECT 1 FROM ff_private.step12_staff_session_cutoffs c
     WHERE c.user_id=p_actor AND (s.created_at IS NULL OR s.created_at<c.not_before)
   )
 );
$function$
;
CREATE OR REPLACE FUNCTION ff_private.ff360_material_master_intake_manager(p_actor uuid, p_session uuid, p_source_hash text, p_items jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 VOLATILE
 SET search_path TO ''
AS $function$
DECLARE result jsonb;
BEGIN
 IF ff_private.ff360_master_editor_authorized(p_actor,p_session) IS DISTINCT FROM true THEN
  RAISE EXCEPTION 'manager session required' USING ERRCODE='42501';
 END IF;
 result:=ff_private.ff360_material_master_intake_preview(p_source_hash,p_items);
 IF jsonb_typeof(result) IS DISTINCT FROM 'object' OR result->>'mode' IS DISTINCT FROM 'reference_intake_preview_only' OR result->'registration_allowed' IS DISTINCT FROM 'false'::jsonb OR result->'activation_allowed' IS DISTINCT FROM 'false'::jsonb OR result->'posting_allowed' IS DISTINCT FROM 'false'::jsonb OR result->'requires_operating_approval' IS DISTINCT FROM 'true'::jsonb THEN
  RAISE EXCEPTION 'material intake contract violation' USING ERRCODE='55000';
 END IF;
 IF ff_private.ff360_master_editor_authorized(p_actor,p_session) IS DISTINCT FROM true THEN RAISE EXCEPTION 'manager session required' USING ERRCODE='42501';END IF;
 RETURN result;
END $function$
;
CREATE OR REPLACE FUNCTION ff_private.ff360_opening_preview_manager(p_actor uuid, p_session uuid, p_domain text, p_payload jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 VOLATILE
 SET search_path TO ''
AS $function$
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
 IF ff_private.ff360_master_editor_authorized(p_actor,p_session) IS DISTINCT FROM true THEN RAISE EXCEPTION 'manager session required' USING ERRCODE='42501';END IF;
 RETURN jsonb_build_object('domain',p_domain,'mode','preview_only','result',result);
END; $function$
;
CREATE OR REPLACE FUNCTION ff_private.ff360_pos_linked_preview_manager(p_actor uuid, p_session uuid, p_branch uuid, p_channel text, p_source uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
DECLARE result jsonb;
BEGIN
 IF current_user<>'postgres' OR ff_private.ff360_master_editor_authorized(p_actor,p_session) IS DISTINCT FROM true OR ff_private.ff360_is_operating_branch(p_branch) IS DISTINCT FROM true THEN RAISE EXCEPTION 'manager branch session required' USING ERRCODE='42501';END IF;
 result:=ff_private.ff360_pos_linked_preview_projection(p_branch,p_channel,p_source);
 IF ff_private.ff360_master_editor_authorized(p_actor,p_session) IS DISTINCT FROM true THEN RAISE EXCEPTION 'manager session required' USING ERRCODE='42501';END IF;
 IF ff_private.ff360_is_operating_branch(p_branch) IS DISTINCT FROM true THEN RAISE EXCEPTION 'manager branch session required' USING ERRCODE='42501';END IF;
 RETURN result;
END $function$
;
CREATE OR REPLACE FUNCTION ff_private.ff360_pos_preview_manager(p_actor uuid, p_session uuid, p_branch uuid, p_rows jsonb, p_proposed jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
DECLARE result jsonb; day date:=public.ff_business_date(statement_timestamp());
BEGIN
 IF current_user<>'postgres' OR ff_private.ff360_master_editor_authorized(p_actor,p_session) IS DISTINCT FROM true OR ff_private.ff360_is_operating_branch(p_branch) IS DISTINCT FROM true THEN RAISE EXCEPTION 'manager branch session required' USING ERRCODE='42501';END IF;
 result:=ff_private.ff360_pos_preview_totals(p_rows,p_proposed);
 IF ff_private.ff360_master_editor_authorized(p_actor,p_session) IS DISTINCT FROM true THEN RAISE EXCEPTION 'manager session required' USING ERRCODE='42501';END IF;
 IF ff_private.ff360_is_operating_branch(p_branch) IS DISTINCT FROM true THEN RAISE EXCEPTION 'manager branch session required' USING ERRCODE='42501';END IF;
 IF day IS DISTINCT FROM public.ff_business_date(clock_timestamp()) THEN RAISE EXCEPTION 'business day changed' USING ERRCODE='22023';END IF;
 RETURN result||jsonb_build_object('branch_id',p_branch,'business_day',day);
END $function$
;
CREATE OR REPLACE FUNCTION ff_private.ff360_structural_master_intake_manager(p_actor uuid, p_session uuid, p_domain text, p_items jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 VOLATILE
 SET search_path TO ''
AS $function$
DECLARE result jsonb;
BEGIN
 IF ff_private.ff360_master_editor_authorized(p_actor,p_session) IS DISTINCT FROM true THEN RAISE EXCEPTION 'manager session required' USING ERRCODE='42501';END IF;
 result:=ff_private.ff360_structural_master_intake_preview(p_domain,p_items);
 IF jsonb_typeof(result) IS DISTINCT FROM 'object' OR result->>'mode' IS DISTINCT FROM 'structural_master_preview_only' OR result->>'domain' IS DISTINCT FROM p_domain OR result->'registration_allowed' IS DISTINCT FROM 'false'::jsonb OR result->'activation_allowed' IS DISTINCT FROM 'false'::jsonb OR result->'posting_allowed' IS DISTINCT FROM 'false'::jsonb OR result->'requires_operating_approval' IS DISTINCT FROM 'true'::jsonb THEN RAISE EXCEPTION 'structural master preview contract violation' USING ERRCODE='55000';END IF;
 IF ff_private.ff360_master_editor_authorized(p_actor,p_session) IS DISTINCT FROM true THEN RAISE EXCEPTION 'manager session required' USING ERRCODE='42501';END IF;
 RETURN result;
END $function$
;
DO $guard$ BEGIN
 IF EXISTS(SELECT FROM pg_temp.ff360_manager_preview_guard_before b LEFT JOIN pg_proc p USING(oid) WHERE p.oid IS NULL OR ROW(p.proacl,p.proowner,p.prosecdef,p.proconfig,p.proparallel,p.prorettype,p.proargtypes) IS DISTINCT FROM ROW(b.proacl,b.proowner,b.prosecdef,b.proconfig,b.proparallel,b.prorettype,b.proargtypes) OR p.provolatile<>'v') THEN RAISE EXCEPTION 'manager preview attributes changed';END IF;
END $guard$;
COMMIT;
