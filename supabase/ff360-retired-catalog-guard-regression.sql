-- Development-only regression for the approved retired catalog identities.
-- No private IDs or operational data are embedded. Every attempted mutation rolls back.
BEGIN;
SET LOCAL lock_timeout='5s';
DO $qa$
DECLARE row_id uuid; mapped_id uuid; check_op text; denied integer:=0;
 fake_actor uuid:='00000000-0000-4000-8000-00000000f501';
 c jsonb;
BEGIN
 IF auth.uid() IS NOT NULL OR EXISTS(SELECT 1 FROM public.ff_profiles WHERE user_id=fake_actor)
 THEN RAISE EXCEPTION 'Unexpected synthetic test context';END IF;
 IF (SELECT count(*) FROM public.ff_menu_items WHERE extra->>'ff360_retired_reference'='D71' AND NOT active)<>6
 OR EXISTS(SELECT 1 FROM public.ff_menu_items WHERE active AND extra ? 'ff360_retired_reference')
 THEN RAISE EXCEPTION 'Expected six inactive approved retirement markers';END IF;
 PERFORM set_config('request.jwt.claim.sub',fake_actor::text,true);
 IF auth.uid() IS DISTINCT FROM fake_actor THEN RAISE EXCEPTION 'Synthetic context unavailable';END IF;
 FOR row_id IN SELECT id FROM public.ff_menu_items WHERE extra->>'ff360_retired_reference'='D71' LOOP
  FOREACH check_op IN ARRAY ARRAY['reactivate','marker_remove','price','name','delete'] LOOP
   BEGIN
    CASE check_op
     WHEN 'reactivate' THEN UPDATE public.ff_menu_items SET active=true WHERE id=row_id;
     WHEN 'marker_remove' THEN UPDATE public.ff_menu_items SET extra=extra-'ff360_retired_reference' WHERE id=row_id;
     WHEN 'price' THEN UPDATE public.ff_menu_items SET price=price+1 WHERE id=row_id;
     WHEN 'name' THEN UPDATE public.ff_menu_items SET name=name||' test' WHERE id=row_id;
     WHEN 'delete' THEN DELETE FROM public.ff_menu_items WHERE id=row_id;
    END CASE;
    RAISE EXCEPTION 'Retirement guard unexpectedly allowed %',check_op;
   EXCEPTION WHEN insufficient_privilege THEN
    IF SQLERRM<>'سجل تاريخي غير متاح؛ التعديل من المصدر المعتمد' THEN RAISE;END IF;
    denied:=denied+1;
   END;
  END LOOP;
 END LOOP;
 IF denied<>30 THEN RAISE EXCEPTION 'Expected 30 retired row denials';END IF;
 SELECT luxe_item_id INTO mapped_id FROM ff_private.ff360_menu_sync_map ORDER BY option_id LIMIT 1;
 IF mapped_id IS NULL THEN RAISE EXCEPTION 'No mapped catalog fixture';END IF;
 BEGIN
  UPDATE public.ff_menu_items SET price=price+1 WHERE id=mapped_id;
  RAISE EXCEPTION 'Mapped price protection regressed';
 EXCEPTION WHEN insufficient_privilege THEN
  IF SQLERRM<>'الصنف مرتبط بالمنيو المركزي؛ التعديل من المصدر المعتمد' THEN RAISE;END IF;
 END;
 BEGIN
  UPDATE public.ff_menu_items SET extra=extra||jsonb_build_object('ff360_retired_reference','D71') WHERE id=mapped_id;
  RAISE EXCEPTION 'Unauthorized retirement marker accepted';
 EXCEPTION WHEN insufficient_privilege THEN
  IF SQLERRM<>'وسم الأرشفة خاص بالمصدر المعتمد' THEN RAISE;END IF;
 END;
 PERFORM set_config('request.jwt.claim.sub','',true);
 IF auth.uid() IS NOT NULL THEN RAISE EXCEPTION 'Synthetic context not restored';END IF;
 c:=ff_private.ff360_menu_consistency();
 IF c->>'consistent'<>'true' OR (c->>'unmapped_active_items')::int<>0
 THEN RAISE EXCEPTION 'Catalog consistency regression';END IF;
 IF (SELECT proacl::text FROM pg_proc WHERE oid='ff_private.ff360_guard_canonical_catalog()'::regprocedure)<>'{postgres=X/postgres}'
 THEN RAISE EXCEPTION 'Guard ACL changed';END IF;
END $qa$;
ROLLBACK;
-- PASS means SQL guard regression only, not real JWT or end-to-end field acceptance.
