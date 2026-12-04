-- Rollback-only F4 category mismatch regression test. No transaction data is retained.
DO $qa$
DECLARE item_id uuid; correct_category uuid; wrong_category uuid; result jsonb; source_payload jsonb; original_hash text; v text;
BEGIN
 PERFORM 1 FROM ff_private.ff360_menu_sync_state WHERE singleton FOR UPDATE;
 SELECT snapshot_hash,snapshot||jsonb_build_object('serverNow',clock_timestamp(),'offers','[]'::jsonb,'allergyStatus','hidden') INTO STRICT original_hash,source_payload FROM ff_private.ff360_menu_sync_state WHERE singleton AND unmapped_offers=0;
 SELECT i.id,i.category_id INTO STRICT item_id,correct_category FROM public.ff_menu_items i JOIN ff_private.ff360_menu_sync_map m ON m.luxe_item_id=i.id WHERE m.option_id='m1';
 SELECT id INTO STRICT wrong_category FROM public.ff_menu_categories WHERE name='المشروبات' AND active;
 IF correct_category=wrong_category OR ff_private.ff360_menu_consistency()->>'consistent' IS DISTINCT FROM 'true' THEN RAISE EXCEPTION 'invalid baseline';END IF;
 BEGIN
  PERFORM ff_private.ff360_menu_accept(source_payload);
  RAISE EXCEPTION USING ERRCODE='ZX001',MESSAGE='rollback baseline ingestion';
 EXCEPTION WHEN SQLSTATE 'ZX001' THEN NULL; END;
 BEGIN
  UPDATE public.ff_menu_items SET category_id=wrong_category WHERE id=item_id;
  result:=ff_private.ff360_menu_consistency();
  IF result->>'consistent' IS DISTINCT FROM 'false' OR result->>'category_drift' IS DISTINCT FROM '1' THEN RAISE EXCEPTION 'wrong active category not detected';END IF;
  BEGIN
   PERFORM ff_private.ff360_menu_accept(source_payload);
   RAISE EXCEPTION 'wrong active category accepted';
  EXCEPTION WHEN SQLSTATE '22023' THEN
   GET STACKED DIAGNOSTICS v=MESSAGE_TEXT;
   IF v IS DISTINCT FROM 'mapping, category or rule mismatch' THEN RAISE EXCEPTION 'unexpected rejection: %',v;END IF;
  END;
  RAISE EXCEPTION USING ERRCODE='ZX001',MESSAGE='rollback wrong-category fixture';
 EXCEPTION WHEN SQLSTATE 'ZX001' THEN NULL; END;
 IF (SELECT category_id FROM public.ff_menu_items WHERE id=item_id) IS DISTINCT FROM correct_category OR (SELECT snapshot_hash FROM ff_private.ff360_menu_sync_state WHERE singleton) IS DISTINCT FROM original_hash OR ff_private.ff360_menu_consistency()->>'consistent' IS DISTINCT FROM 'true' THEN RAISE EXCEPTION 'rollback not clean';END IF;
END $qa$;
select ff_private.ff360_menu_consistency() as after_rollback, (select count(*) from public.ff_orders) as orders;
