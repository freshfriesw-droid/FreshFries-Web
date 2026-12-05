-- F5 development-only regression: unmapped temporary offers stay outside the operating catalog.
-- All test changes are rolled back. No external calls, real offer, order, private ID or grant.
BEGIN;
SET LOCAL lock_timeout='5s';
DO $qa$
DECLARE s jsonb; p jsonb; n int; c jsonb; b_items text; b_offers text; b_history text;
 state_after record; base_at timestamptz; fail_count int:=0;
 fake_actor uuid:='00000000-0000-4000-8000-00000000f502';
BEGIN
 IF auth.uid() IS NOT NULL OR current_user<>'postgres' OR EXISTS(SELECT 1 FROM public.ff_profiles WHERE user_id=fake_actor) THEN RAISE EXCEPTION 'Administrative QA context required'; END IF;
 SELECT snapshot,source_at INTO s,base_at FROM ff_private.ff360_menu_sync_state WHERE singleton FOR UPDATE;
 IF s IS NULL OR base_at IS NULL OR s->>'version'<>'V14' THEN RAISE EXCEPTION 'No valid baseline'; END IF;
 c:=ff_private.ff360_menu_consistency();
 IF c->>'consistent'<>'true' OR (c->>'unmapped_active_items')::int<>0 THEN RAISE EXCEPTION 'Baseline not reconciled'; END IF;
 SELECT md5(coalesce(jsonb_agg(to_jsonb(i) ORDER BY id)::text,'[]')) INTO b_items FROM public.ff_menu_items i;
 SELECT md5(coalesce(jsonb_agg(to_jsonb(o) ORDER BY id)::text,'[]')) INTO b_offers FROM public.ff_offers o;
 SELECT md5(coalesce(jsonb_agg(to_jsonb(h) ORDER BY id)::text,'[]')) INTO b_history FROM ff_private.a05_catalog_prices h;
 p:=s||jsonb_build_object('allergyStatus','hidden','serverNow',clock_timestamp(),'offers',jsonb_build_array(jsonb_build_object('qa_fixture',true)));
 n:=ff_private.ff360_menu_accept(p);
 SELECT last_status,unmapped_offers,updated_items,snapshot INTO state_after FROM ff_private.ff360_menu_sync_state WHERE singleton;
 IF n<>0 OR state_after.last_status<>'known_products_synced_offers_need_mapping' OR state_after.unmapped_offers<>1 OR state_after.updated_items<>0 OR state_after.snapshot->>'unmapped_offer_count'<>'1' OR state_after.snapshot ? 'offers' THEN RAISE EXCEPTION 'Unmapped offer isolation failed'; END IF;
 IF state_after.snapshot-'unmapped_offer_count' IS DISTINCT FROM s-'unmapped_offer_count' THEN RAISE EXCEPTION 'Product snapshot changed'; END IF;
 BEGIN
  PERFORM ff_private.ff360_menu_accept(p||jsonb_build_object('offers',jsonb_build_object('invalid',true)));
  RAISE EXCEPTION 'Nonarray offer payload accepted';
 EXCEPTION WHEN invalid_parameter_value THEN
  IF SQLERRM<>'catalog schema or privacy mismatch' THEN RAISE; END IF;
  fail_count:=fail_count+1;
 END;
 BEGIN
  PERFORM ff_private.ff360_menu_accept(p||jsonb_build_object('serverNow',clock_timestamp()-interval '1 hour'));
  RAISE EXCEPTION 'Stale source accepted';
 EXCEPTION WHEN invalid_parameter_value THEN
  IF SQLERRM<>'source time invalid' THEN RAISE; END IF;
  fail_count:=fail_count+1;
 END;
 PERFORM set_config('request.jwt.claim.sub',fake_actor::text,true);
 IF auth.uid() IS DISTINCT FROM fake_actor THEN RAISE EXCEPTION 'Synthetic context unavailable';END IF;
 BEGIN
  PERFORM public.ff51_offer_save(NULL,'QA fixture',1,true);
  RAISE EXCEPTION 'Unbound actor activated offer';
 EXCEPTION WHEN insufficient_privilege THEN
  IF SQLERRM<>'للمدير فقط' THEN RAISE; END IF;
  fail_count:=fail_count+1;
 END;
 PERFORM set_config('request.jwt.claim.sub','',true);
 IF auth.uid() IS NOT NULL OR fail_count<>3 THEN RAISE EXCEPTION 'Expected three denials and restored context';END IF;
 n:=ff_private.ff360_menu_accept(p||jsonb_build_object('serverNow',clock_timestamp(),'offers','[]'::jsonb));
 SELECT last_status,unmapped_offers,updated_items,snapshot INTO state_after FROM ff_private.ff360_menu_sync_state WHERE singleton;
 IF n<>0 OR state_after.last_status<>'known_products_synced' OR state_after.unmapped_offers<>0 OR state_after.updated_items<>0 OR state_after.snapshot->>'unmapped_offer_count'<>'0' THEN RAISE EXCEPTION 'Empty offer recovery failed'; END IF;
 IF (SELECT md5(coalesce(jsonb_agg(to_jsonb(i) ORDER BY id)::text,'[]')) FROM public.ff_menu_items i) IS DISTINCT FROM b_items
 OR (SELECT md5(coalesce(jsonb_agg(to_jsonb(o) ORDER BY id)::text,'[]')) FROM public.ff_offers o) IS DISTINCT FROM b_offers
 OR (SELECT md5(coalesce(jsonb_agg(to_jsonb(h) ORDER BY id)::text,'[]')) FROM ff_private.a05_catalog_prices h) IS DISTINCT FROM b_history THEN RAISE EXCEPTION 'Unexpected product/offer/audit mutation'; END IF;
END $qa$;
ROLLBACK;
-- PASS is scoped SQL isolation evidence, not authenticated field acceptance or end-to-end offer activation/expiry.
