BEGIN;
-- D126/D127: reuse the approved operating-branch predicate in remaining generic previews.
DO $guard$
DECLARE f record; d text; replacement text; old_acl aclitem[]; old_owner oid; old_vol "char"; old_def boolean; old_config text[];
BEGIN
 IF md5(pg_get_functiondef('ff_private.ff360_is_operating_branch(uuid)'::regprocedure))<>'fa469e5e9a7aafd2bf328da7f77db588' THEN RAISE EXCEPTION 'branch predicate baseline changed';END IF;
 FOR f IN SELECT * FROM (VALUES
 ('ff_private.ff360_center_auxiliary(uuid)','cb41349330103296641282a28fa17cd3','br.active and br.code in (''cairo'',''sam_mall'',''khamseen'')','ff_private.ff360_is_operating_branch(br.id)'),
 ('ff_private.ff360_gl_opening_import_preview(jsonb)','805cac06a9dd41bc4394f1b025632da0','b.active AND b.code IN (''cairo'',''sam_mall'',''khamseen'')','ff_private.ff360_is_operating_branch(b.id)'),
 ('ff_private.ff360_inventory_opening_import_preview(jsonb)','59ca1bc1b4534f470911c5341ef286cd','b.active AND b.code IN (''cairo'',''sam_mall'',''khamseen'')','ff_private.ff360_is_operating_branch(b.id)'),
 ('ff_private.ff360_structural_master_intake_preview(text,jsonb)','388f657f7d514d7291713f3cb055c0da','i->>''scope_code'' NOT IN (''central'',''cairo'',''sam_mall'',''khamseen'')','(i->>''scope_code'' <> ''central'' AND NOT EXISTS(SELECT 1 FROM public.ff_branches b WHERE b.code=i->>''scope_code'' AND ff_private.ff360_is_operating_branch(b.id)))')
 ) v(signature,digest,old_text,new_text) LOOP
  SELECT pg_get_functiondef(p.oid),p.proacl,p.proowner,p.provolatile,p.prosecdef,p.proconfig INTO d,old_acl,old_owner,old_vol,old_def,old_config FROM pg_proc p WHERE p.oid=to_regprocedure(f.signature);
  IF d IS NULL OR md5(d)<>f.digest OR (length(d)-length(replace(d,f.old_text,'')))/length(f.old_text)<>1 THEN RAISE EXCEPTION 'unexpected baseline: %',f.signature;END IF;
  replacement:=replace(d,f.old_text,f.new_text);
  IF f.signature='ff_private.ff360_structural_master_intake_preview(text,jsonb)' THEN
   IF (length(replacement)-length(replace(replacement,'b.code=scope AND b.active','')))/length('b.code=scope AND b.active')<>1 THEN RAISE EXCEPTION 'warehouse scope lookup changed';END IF;
   replacement:=replace(replacement,'b.code=scope AND b.active','b.code=scope AND ff_private.ff360_is_operating_branch(b.id)');
  END IF;
  EXECUTE replacement;
  IF NOT EXISTS(SELECT 1 FROM pg_proc p WHERE p.oid=to_regprocedure(f.signature) AND ROW(p.proacl,p.proowner,p.provolatile,p.prosecdef,p.proconfig) IS NOT DISTINCT FROM ROW(old_acl,old_owner,old_vol,old_def,old_config)) THEN RAISE EXCEPTION 'routine attributes changed: %',f.signature;END IF;
 END LOOP;
END $guard$;
COMMIT;
