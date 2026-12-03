-- Run only in the existing development database as postgres. All fixtures roll back.
DO $qa$
DECLARE p jsonb; v jsonb; n int; baseline_hash text; baseline_price numeric; item uuid;
BEGIN
 SELECT snapshot||jsonb_build_object('serverNow',clock_timestamp(),'offers','[]'::jsonb,'allergyStatus','hidden'),snapshot_hash INTO p,baseline_hash
 FROM ff_private.ff360_menu_sync_state WHERE singleton AND unmapped_offers=0 AND last_status='known_products_synced';
 IF p IS NULL OR jsonb_typeof(p->'options')<>'object' OR p->'options' ? 'z999' THEN RAISE EXCEPTION 'fixture prerequisites unavailable';END IF;
 SELECT i.id,i.price INTO item,baseline_price FROM public.ff_menu_items i JOIN ff_private.ff360_menu_sync_map m ON m.luxe_item_id=i.id WHERE m.option_id='m1';
 IF item IS NULL THEN RAISE EXCEPTION 'mapped fixture unavailable'; END IF;
 BEGIN
  n:=ff_private.ff360_menu_accept(p);
  IF n<>0 THEN RAISE EXCEPTION 'baseline catalog drift';END IF;
  v:=jsonb_set(p,'{rules,m1}',(p->'rules'->'m1')||jsonb_build_array(p->'rules'->'m1'->0));
  BEGIN PERFORM ff_private.ff360_menu_accept(v);RAISE EXCEPTION 'duplicate rule accepted';EXCEPTION WHEN invalid_parameter_value THEN IF SQLERRM<>'addon identity or duplicate rule mismatch' THEN RAISE;END IF;END;
  v:=jsonb_set(p,'{addonSkus,ketchup}',to_jsonb('FF-ADD-005'::text));
  BEGIN PERFORM ff_private.ff360_menu_accept(v);RAISE EXCEPTION 'reassigned add-on accepted';EXCEPTION WHEN invalid_parameter_value THEN IF SQLERRM<>'addon identity or duplicate rule mismatch' THEN RAISE;END IF;END;
  v:=p #- '{addonSkus,cheddar_slice_double}';
  BEGIN PERFORM ff_private.ff360_menu_accept(v);RAISE EXCEPTION 'missing add-on accepted';EXCEPTION WHEN invalid_parameter_value THEN NULL;END;
  v:=jsonb_set(p,'{addonSkus,white_bread}',to_jsonb('FF-ADD-009'::text));
  BEGIN PERFORM ff_private.ff360_menu_accept(v);RAISE EXCEPTION 'wrong bread accepted';EXCEPTION WHEN invalid_parameter_value THEN NULL;END;
  v:=jsonb_set(p,'{options,z999}',p->'options'->'m1');
  BEGIN PERFORM ff_private.ff360_menu_accept(v);RAISE EXCEPTION 'unreviewed option accepted';EXCEPTION WHEN invalid_parameter_value THEN IF SQLERRM<>'mapping coverage mismatch' THEN RAISE;END IF;END;
  INSERT INTO ff_private.ff360_menu_sync_map(option_id,sku,luxe_item_id,requires_meal,linked_addons) SELECT 'z999',sku,luxe_item_id,requires_meal,linked_addons FROM ff_private.ff360_menu_sync_map WHERE option_id='m1';
  n:=ff_private.ff360_menu_accept(v);
  IF n<>0 OR (SELECT count(*) FROM ff_private.ff360_menu_sync_state s CROSS JOIN LATERAL jsonb_object_keys(s.snapshot->'options'))<>(SELECT count(*) FROM ff_private.ff360_menu_sync_map) THEN RAISE EXCEPTION 'reviewed extension not synchronized';END IF;
  RAISE EXCEPTION USING ERRCODE='ZX001',MESSAGE='rollback fixture';
 EXCEPTION WHEN SQLSTATE 'ZX001' THEN NULL;END;
 IF EXISTS(SELECT 1 FROM ff_private.ff360_menu_sync_map WHERE option_id='z999') OR (SELECT price FROM public.ff_menu_items WHERE id=item)<>baseline_price OR (SELECT snapshot_hash FROM ff_private.ff360_menu_sync_state WHERE singleton) IS DISTINCT FROM baseline_hash THEN RAISE EXCEPTION 'test rollback failed';END IF;
END $qa$;
