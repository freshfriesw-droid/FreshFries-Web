-- Development-only, rollback-safe canonical offer mapping preview QA.
BEGIN;
SET LOCAL lock_timeout='5s';
DO $qa$
DECLARE t timestamptz:='2026-01-01T00:00:00Z'; o jsonb; r jsonb; v jsonb; s jsonb; n int; expected uuid; before_items text; before_offers text;
BEGIN
 IF current_user<>'postgres' OR auth.uid() IS NOT NULL THEN RAISE EXCEPTION 'Administrative QA context required';END IF;
 o:=jsonb_build_object('id','ofr_FF-OFR-999','sku','FF-OFR-999','name','QA fixture','price',100,'startsAt','2026-01-01T00:00:00Z','endsAt','2026-01-02T00:00:00Z','imagePath','offers/fixture.webp','branches',jsonb_build_array('شارع القاهرة'),'items',jsonb_build_array(jsonb_build_object('name','QA item','qty',2,'sku','FF-MN-001')));
 SELECT luxe_item_id INTO expected FROM ff_private.ff360_menu_sync_map WHERE sku='FF-MN-001' LIMIT 1;
 r:=ff_private.ff360_offer_mapping_preview(jsonb_build_array(o),ff_private.ff360_offer_review(jsonb_build_array(o),t),t);
 v:=r#>'{mapping_preview,rows,0}';
 IF r#>>'{mapping_preview,total}'<>'1' OR v->>'activation_authorized'<>'false' OR v->>'status'<>'requires_review' OR v#>>'{components,0,catalog_id}' IS DISTINCT FROM expected::text OR v#>>'{components,0,qty}'<>'2' OR v#>>'{branch_codes,0}'<>'cairo' OR NOT (v->'reasons' ?& array['activation_not_authorized','addon_contract_missing']) THEN RAISE EXCEPTION 'valid preview failed';END IF;
 o:=o||jsonb_build_object('items',jsonb_build_array(jsonb_build_object('name','QA addon','qty',1,'sku','FF-ADD-001')));
 r:=ff_private.ff360_offer_mapping_preview(jsonb_build_array(o),ff_private.ff360_offer_review(jsonb_build_array(o),t),t);
 IF NOT (r#>'{mapping_preview,rows,0,reasons}' ? 'component_requires_meal') THEN RAISE EXCEPTION 'meal-only addon not flagged';END IF;
 o:=o||jsonb_build_object('items',jsonb_build_array(jsonb_build_object('name','QA addon','qty',1,'sku','FF-ADD-004'),jsonb_build_object('name','QA addon','qty',1,'sku','FF-ADD-004')));
 r:=ff_private.ff360_offer_mapping_preview(jsonb_build_array(o),ff_private.ff360_offer_review(jsonb_build_array(o),t),t);
 IF NOT (r#>'{mapping_preview,rows,0,reasons}' ?& array['component_option_requires_review','duplicate_component_sku']) THEN RAISE EXCEPTION 'ambiguous option or duplicate not flagged';END IF;
 r:=ff_private.ff360_offer_mapping_preview(jsonb_build_array(o),ff_private.ff360_offer_review(jsonb_build_array(o),t+interval '1 day'),t+interval '1 day');
 IF r#>>'{mapping_preview,total}'<>'0' THEN RAISE EXCEPTION 'expired candidate staged';END IF;
 o:=o||jsonb_build_object('items',jsonb_build_array(jsonb_build_object('name','QA partner','qty',1,'sku',null,'partner','QA')));
 r:=ff_private.ff360_offer_mapping_preview(jsonb_build_array(o),ff_private.ff360_offer_review(jsonb_build_array(o),t),t);
 IF r#>>'{mapping_preview,total}'<>'0' THEN RAISE EXCEPTION 'unmapped partner staged';END IF;
 SELECT snapshot INTO s FROM ff_private.ff360_menu_sync_state WHERE singleton FOR UPDATE;
 SELECT md5(coalesce(jsonb_agg(to_jsonb(x) ORDER BY id)::text,'[]')) INTO before_items FROM public.ff_menu_items x;
 SELECT md5(coalesce(jsonb_agg(to_jsonb(x) ORDER BY id)::text,'[]')) INTO before_offers FROM public.ff_offers x;
 -- Exercise nonempty accepted input through the real sync function, not only helper fixtures.
 o:=o||jsonb_build_object('startsAt',to_char((clock_timestamp()-interval '1 minute') AT TIME ZONE 'UTC','YYYY-MM-DD"T"HH24:MI:SS"Z"'),'endsAt',to_char((clock_timestamp()+interval '1 hour') AT TIME ZONE 'UTC','YYYY-MM-DD"T"HH24:MI:SS"Z"'),'items',jsonb_build_array(jsonb_build_object('name','QA item','qty',2,'sku','FF-MN-001')));
 n:=ff_private.ff360_menu_accept(s||jsonb_build_object('allergyStatus','hidden','serverNow',clock_timestamp(),'offers',jsonb_build_array(o)));
 SELECT offer_review INTO r FROM ff_private.ff360_menu_sync_state WHERE singleton;
 IF n<>0 OR r#>>'{mapping_preview,total}'<>'1' OR r#>>'{mapping_preview,rows,0,components,0,catalog_id}' IS DISTINCT FROM expected::text OR r#>>'{mapping_preview,activation_authorized}'<>'false' THEN RAISE EXCEPTION 'nonempty sync preview failed';END IF;
 v:=ff_private.ff360_offer_review_summary(r,1);
 IF v IS DISTINCT FROM '{"schema_version":1,"scope":"global_manager_only","mode":"mapping_review_only","status":"review_required","total":1,"ready_for_mapping":1,"blocked":0}'::jsonb THEN RAISE EXCEPTION 'private preview leaked or changed summary';END IF;
 n:=ff_private.ff360_menu_accept(s||jsonb_build_object('allergyStatus','hidden','serverNow',clock_timestamp(),'offers','[]'::jsonb));
 SELECT offer_review INTO r FROM ff_private.ff360_menu_sync_state WHERE singleton;
 IF n<>0 OR r#>>'{mapping_preview,total}'<>'0' OR r#>>'{mapping_preview,activation_authorized}'<>'false' OR ff_private.ff360_offer_review_summary(r,0)->>'status'<>'empty' THEN RAISE EXCEPTION 'sync integration failed';END IF;
 IF (SELECT md5(coalesce(jsonb_agg(to_jsonb(x) ORDER BY id)::text,'[]')) FROM public.ff_menu_items x) IS DISTINCT FROM before_items OR (SELECT md5(coalesce(jsonb_agg(to_jsonb(x) ORDER BY id)::text,'[]')) FROM public.ff_offers x) IS DISTINCT FROM before_offers THEN RAISE EXCEPTION 'unexpected catalog mutation';END IF;
 IF has_function_privilege('anon','ff_private.ff360_offer_mapping_preview(jsonb,jsonb,timestamptz)','EXECUTE') OR has_function_privilege('authenticated','ff_private.ff360_offer_mapping_preview(jsonb,jsonb,timestamptz)','EXECUTE') OR has_function_privilege('service_role','ff_private.ff360_offer_mapping_preview(jsonb,jsonb,timestamptz)','EXECUTE') THEN RAISE EXCEPTION 'preview access widened';END IF;
END $qa$;
ROLLBACK;
-- PASS is preview validation only; no actual offer authorization or field acceptance.
