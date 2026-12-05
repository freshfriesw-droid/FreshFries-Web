-- Development-only offer review contract QA; all fixtures rolled back.
BEGIN;
SET LOCAL lock_timeout='5s';
DO $qa$
DECLARE t timestamptz:='2026-01-01T00:00:00Z'; o jsonb; r jsonb; p jsonb; s jsonb; n int; v jsonb; item_digest text; offer_digest text;
BEGIN
 IF current_user<>'postgres' OR auth.uid() IS NOT NULL THEN RAISE EXCEPTION 'Administrative QA context required';END IF;
 o:=jsonb_build_object('id','ofr_FF-OFR-999','sku','FF-OFR-999','name','QA fixture','price',100,'startsAt','2026-01-01T00:00:00Z','endsAt','2026-01-02T00:00:00Z','imagePath','offers/fixture.webp','branches',jsonb_build_array('شارع القاهرة'),'items',jsonb_build_array(jsonb_build_object('name','QA item','qty',1,'sku','FF-MN-001')));
 r:=ff_private.ff360_offer_review(jsonb_build_array(o),t);
 IF r->>'ready_for_mapping'<>'1' OR r#>>'{rows,0,status}'<>'requires_mapping' OR r#>>'{rows,0,branch_codes,0}'<>'cairo' THEN RAISE EXCEPTION 'valid source fixture failed'; END IF;
 r:=ff_private.ff360_offer_review(jsonb_build_array(o),t+interval '1 day');
 IF r->>'blocked'<>'1' OR NOT (r#>'{rows,0,reasons}' ? 'outside_window') THEN RAISE EXCEPTION 'exclusive expiry failed';END IF;
 r:=ff_private.ff360_offer_review(jsonb_build_array(o),t-interval '1 second');
 IF NOT (r#>'{rows,0,reasons}' ? 'outside_window') THEN RAISE EXCEPTION 'future offer accepted';END IF;
 r:=ff_private.ff360_offer_review(jsonb_build_array(o,o),t);
 IF r->>'blocked'<>'2' OR NOT (r#>'{rows,1,reasons}' ? 'duplicate_identity') THEN RAISE EXCEPTION 'duplicate check failed';END IF;
 r:=ff_private.ff360_offer_review(jsonb_build_array(o||jsonb_build_object('branches',jsonb_build_array('سام مول','شارع الخمسين'))),t);
 IF r#>'{rows,0,branch_codes}' IS DISTINCT FROM '["sam_mall","khamseen"]'::jsonb OR r->>'ready_for_mapping'<>'1' THEN RAISE EXCEPTION 'other branch mapping failed';END IF;
 FOR v IN SELECT value FROM jsonb_array_elements('[["شارع القاهرة","شارع القاهرة"],["QA unknown"],[],[null]]'::jsonb) LOOP
  r:=ff_private.ff360_offer_review(jsonb_build_array(o||jsonb_build_object('branches',v)),t);
  IF NOT (r#>'{rows,0,reasons}' ? 'invalid_branches') THEN RAISE EXCEPTION 'invalid branch accepted';END IF;
 END LOOP;
 r:=ff_private.ff360_offer_review(jsonb_build_array(o||jsonb_build_object('items',jsonb_build_array(jsonb_build_object('name','partner fixture','qty',1,'sku',null,'partner','QA partner')))),t);
 IF r#>>'{rows,0,partner_components}'<>'1' OR NOT (r#>'{rows,0,reasons}' ? 'partner_component_requires_review') THEN RAISE EXCEPTION 'partner mapping guessed';END IF;
 r:=ff_private.ff360_offer_review(jsonb_build_array(o||jsonb_build_object('items',jsonb_build_array(jsonb_build_object('name','unknown fixture','qty',1,'sku','FF-MN-999')))),t);
 IF r#>>'{rows,0,unmapped_components}'<>'1' OR NOT (r#>'{rows,0,reasons}' ? 'unmapped_component') THEN RAISE EXCEPTION 'unknown sku accepted';END IF;
 r:=ff_private.ff360_offer_review(jsonb_build_array(o||jsonb_build_object('imagePath','../fixture.webp','price',0,'startsAt','bad')),t);
 IF NOT (r#>'{rows,0,reasons}' ?& array['invalid_image','invalid_price','invalid_window']) THEN RAISE EXCEPTION 'malformed source accepted';END IF;
 r:=ff_private.ff360_offer_review(jsonb_build_array(o||jsonb_build_object('startsAt','2026-13-01T00:00:00Z')),t);
 IF NOT (r#>'{rows,0,reasons}' ? 'invalid_window') THEN RAISE EXCEPTION 'invalid calendar accepted';END IF;
 r:=ff_private.ff360_offer_review(jsonb_build_array(null,jsonb_build_object('qa_fixture',true)),t);
 IF r->>'blocked'<>'2' OR r#>>'{rows,1,id}' IS NOT NULL THEN RAISE EXCEPTION 'invalid identity escaped';END IF;
 SELECT jsonb_agg(o) INTO v FROM generate_series(1,101);
 r:=ff_private.ff360_offer_review(v,t);
 IF r->>'status'<>'invalid_count' OR r->>'blocked'<>'101' OR jsonb_array_length(r->'rows')<>0 THEN RAISE EXCEPTION 'unbounded review';END IF;
 SELECT snapshot INTO s FROM ff_private.ff360_menu_sync_state WHERE singleton FOR UPDATE;
 SELECT md5(coalesce(jsonb_agg(to_jsonb(i) ORDER BY id)::text,'[]')) INTO item_digest FROM public.ff_menu_items i;
 SELECT md5(coalesce(jsonb_agg(to_jsonb(x) ORDER BY id)::text,'[]')) INTO offer_digest FROM public.ff_offers x;
 p:=s||jsonb_build_object('allergyStatus','hidden','serverNow',clock_timestamp(),'offers',jsonb_build_array(jsonb_build_object('qa_fixture',true)));
 n:=ff_private.ff360_menu_accept(p);
 SELECT offer_review INTO v FROM ff_private.ff360_menu_sync_state WHERE singleton;
 IF n<>0 OR v->>'blocked'<>'1' OR v->>'total'<>'1' THEN RAISE EXCEPTION 'review integration failed';END IF;
 n:=ff_private.ff360_menu_accept(p||jsonb_build_object('serverNow',clock_timestamp(),'offers','[]'::jsonb));
 SELECT offer_review INTO v FROM ff_private.ff360_menu_sync_state WHERE singleton;
 IF n<>0 OR v->>'status'<>'empty' OR v->>'total'<>'0' THEN RAISE EXCEPTION 'empty recovery failed';END IF;
 IF (SELECT md5(coalesce(jsonb_agg(to_jsonb(i) ORDER BY id)::text,'[]')) FROM public.ff_menu_items i) IS DISTINCT FROM item_digest
 OR (SELECT md5(coalesce(jsonb_agg(to_jsonb(x) ORDER BY id)::text,'[]')) FROM public.ff_offers x) IS DISTINCT FROM offer_digest THEN RAISE EXCEPTION 'catalog or offer mutated';END IF;
 IF has_function_privilege('anon','ff_private.ff360_offer_review(jsonb,timestamptz)','EXECUTE') OR has_function_privilege('authenticated','ff_private.ff360_offer_review(jsonb,timestamptz)','EXECUTE') OR has_function_privilege('service_role','ff_private.ff360_offer_review(jsonb,timestamptz)','EXECUTE') THEN RAISE EXCEPTION 'review access widened';END IF;
END $qa$;
ROLLBACK;
-- This is diagnostic validation only. No approved sale, inventory allocation or real-session acceptance.
