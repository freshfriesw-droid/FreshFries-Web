-- Existing development database only. Simulated claims are SQL fixtures, not browser login.
DO $qa$
DECLARE m uuid; ms uuid; id1 uuid; original numeric; s jsonb; v jsonb;
BEGIN
 IF (ff_private.ff360_menu_consistency()->>'consistent') IS DISTINCT FROM 'true' THEN RAISE EXCEPTION 'baseline mismatch';END IF;
 SELECT p.user_id,se.id INTO m,ms FROM public.ff_profiles p JOIN auth.sessions se ON se.user_id=p.user_id WHERE p.role='manager' AND p.active AND (se.not_after IS NULL OR se.not_after>now()) ORDER BY se.created_at DESC LIMIT 1;
 IF m IS NULL THEN RAISE EXCEPTION 'manager session fixture unavailable';END IF;
 SELECT i.id,i.price INTO id1,original FROM public.ff_menu_items i JOIN ff_private.ff360_menu_sync_map x ON x.luxe_item_id=i.id WHERE x.option_id='m1';
 IF id1 IS NULL THEN RAISE EXCEPTION 'mapped fixture unavailable';END IF;
 BEGIN
  UPDATE public.ff_menu_items SET price=original+100 WHERE id=id1;
  v:=ff_private.ff360_menu_consistency();
  IF v->>'consistent' IS DISTINCT FROM 'false' OR (v->>'price_drift')::integer<>1 THEN RAISE EXCEPTION 'price drift not detected';END IF;
  PERFORM set_config('request.jwt.claim.sub',m::text,true);
  PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',m,'session_id',ms,'role','authenticated')::text,true);
  s:=ff_private.ff360_center_auxiliary(NULL);
  IF s->'menu_sync'->>'status' IS DISTINCT FROM 'failed' THEN RAISE EXCEPTION 'drift incorrectly shown healthy';END IF;
  RAISE EXCEPTION USING ERRCODE='ZX001',MESSAGE='rollback fixture';
 EXCEPTION WHEN SQLSTATE 'ZX001' THEN NULL;END;
 BEGIN
  UPDATE ff_private.ff360_menu_sync_state SET snapshot_hash=repeat('0',64) WHERE singleton;
  v:=ff_private.ff360_menu_consistency();
  IF v->>'snapshot_valid' IS DISTINCT FROM 'false' OR v->>'consistent' IS DISTINCT FROM 'false' THEN RAISE EXCEPTION 'corrupt snapshot not detected';END IF;
  RAISE EXCEPTION USING ERRCODE='ZX001',MESSAGE='rollback fixture';
 EXCEPTION WHEN SQLSTATE 'ZX001' THEN NULL;END;
 BEGIN
  UPDATE public.ff_menu_items SET active=NOT active WHERE id=id1;
  v:=ff_private.ff360_menu_consistency();
  IF v->>'consistent' IS DISTINCT FROM 'false' OR (v->>'availability_drift')::integer<>1 THEN RAISE EXCEPTION 'availability drift not detected';END IF;
  RAISE EXCEPTION USING ERRCODE='ZX001',MESSAGE='rollback fixture';
 EXCEPTION WHEN SQLSTATE 'ZX001' THEN NULL;END;
 IF (ff_private.ff360_menu_consistency()->>'consistent') IS DISTINCT FROM 'true' OR (SELECT price FROM public.ff_menu_items WHERE id=id1) IS DISTINCT FROM original THEN RAISE EXCEPTION 'rollback not clean';END IF;
END $qa$;
