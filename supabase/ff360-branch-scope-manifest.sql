BEGIN;
-- D126: server-authoritative branch scope contract, private and fail closed.
DO $baseline$
BEGIN
 IF md5(pg_get_functiondef('ff_private.ff360_is_operating_branch(uuid)'::regprocedure))<>'fa469e5e9a7aafd2bf328da7f77db588' OR to_regprocedure('ff_private.ff360_branch_scope_manifest(uuid)') IS NOT NULL THEN RAISE EXCEPTION 'scope baseline changed';END IF;
END $baseline$;
CREATE FUNCTION ff_private.ff360_branch_scope_manifest(p_branch uuid)
 RETURNS jsonb LANGUAGE sql STABLE SET search_path TO ''
AS $function$
 SELECT CASE WHEN count(*)>0 AND bool_and(ff_private.ff360_is_operating_branch(r.branch_id))
 THEN jsonb_agg(jsonb_build_object('branch_id',r.branch_id,'branch_code',r.reference_code) ORDER BY r.reference_code)
 ELSE NULL END
 FROM ff_private.ff360_operating_branch_refs r WHERE p_branch IS NULL OR r.branch_id=p_branch
$function$;
REVOKE ALL ON FUNCTION ff_private.ff360_branch_scope_manifest(uuid) FROM PUBLIC,anon,authenticated,service_role;
DO $guard$
DECLARE f record; d text; updated text; old_acl aclitem[]; old_owner oid; old_vol "char"; old_def boolean; old_config text[];
BEGIN
 FOR f IN SELECT * FROM (VALUES
 ('ff_private.ff360_center_envelope(uuid,jsonb)','5b426d3fa7233d151fb9bfc44e48d8c8'),
 ('ff_private.ff360_dashboard_read(uuid)','6b997401dd94f04745ecf89d815d9581'),
 ('ff_private.ff360_dashboard_snapshot_internal(uuid)','47ccbe1ab0268ec7bb0da85e5c194b8f')
 ) AS v(signature,digest) LOOP
 SELECT pg_get_functiondef(p.oid),p.proacl,p.proowner,p.provolatile,p.prosecdef,p.proconfig INTO d,old_acl,old_owner,old_vol,old_def,old_config FROM pg_proc p WHERE p.oid=to_regprocedure(f.signature);
 IF d IS NULL OR md5(d)<>f.digest THEN RAISE EXCEPTION 'unexpected baseline: %',f.signature;END IF;
 updated:=d;
 IF f.signature='ff_private.ff360_center_envelope(uuid,jsonb)' THEN
  updated:=replace(updated,'expected int:=case when p_branch is null then 3 else 1 end;','expected int; scope_manifest jsonb;');
  updated:=replace(updated,' if p_source->>''role''',' scope_manifest:=ff_private.ff360_branch_scope_manifest(p_branch);' || chr(10) || ' expected:=jsonb_array_length(scope_manifest);' || chr(10) || ' if expected is null or expected<1 or (p_branch is not null and expected<>1) then return null;end if;' || chr(10) || ' if p_source->>''role''');
  updated:=replace(updated,'''branch_count'',n,''branches'',items','''branch_count'',n,''branch_scope'',scope_manifest,''branches'',items');
 ELSE
  updated:=replace(updated,'if n<>(case when p_branch is null then 3 else 1 end)','if n<1 or n is distinct from jsonb_array_length(ff_private.ff360_branch_scope_manifest(p_branch))');
 END IF;
 IF updated=d OR updated LIKE '%when p_branch is null then 3 else 1 end%' THEN RAISE EXCEPTION 'scope replacement failed: %',f.signature;END IF;
 IF f.signature='ff_private.ff360_center_envelope(uuid,jsonb)' AND (position('branch_scope' in updated)=0 OR position('expected:=jsonb_array_length(scope_manifest)' in updated)=0) THEN RAISE EXCEPTION 'manifest replacement failed';END IF;
 EXECUTE updated;
 IF NOT EXISTS(SELECT 1 FROM pg_proc p WHERE p.oid=to_regprocedure(f.signature) AND ROW(p.proacl,p.proowner,p.provolatile,p.prosecdef,p.proconfig) IS NOT DISTINCT FROM ROW(old_acl,old_owner,old_vol,old_def,old_config)) THEN RAISE EXCEPTION 'routine attributes changed: %',f.signature;END IF;
 END LOOP;
END $guard$;
COMMIT;
