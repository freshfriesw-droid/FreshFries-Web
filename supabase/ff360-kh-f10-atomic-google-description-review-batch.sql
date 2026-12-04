-- F10: atomic review-only bundle for the three approved Google branch scopes.
-- Decision 61 and exact source 190/version 236 remain the existing immutable binding.
-- No HTTP, external publication, destination authorization, dispatch, scheduling or new grants.
DO $pre$
BEGIN
 IF md5(pg_get_functiondef('kh.ff360_enqueue_description_review(uuid,bigint,text,text,text)'::regprocedure)) <> 'd00d7a5156f09e5b1c55b8baf89ea9ac'
 OR md5(pg_get_functiondef('kh.ff360_description_review_source_guard()'::regprocedure)) <> 'd7da1f3f3de2fa324e27069ae05d073c'
 OR md5(pg_get_functiondef('kh.ff360_description_review_immutable()'::regprocedure)) <> 'ca437455271593036cc8433b36efbb5d'
 THEN RAISE EXCEPTION 'Review source changed; reconcile';END IF;
 IF to_regprocedure('kh.ff360_enqueue_google_description_review_batch(uuid,bigint)') IS NOT NULL THEN RAISE EXCEPTION 'Existing batch requires reconciliation';END IF;
END $pre$;
CREATE FUNCTION kh.ff360_enqueue_google_description_review_batch(p_request uuid,p_version bigint)
RETURNS jsonb LANGUAGE plpgsql SET search_path TO '' AS $fn$
DECLARE scope_key text; review_id uuid; per_target_request uuid; ids jsonb:='{}'::jsonb;
BEGIN
 IF p_request IS NULL OR p_version IS DISTINCT FROM 236::bigint THEN RAISE EXCEPTION 'Exact approved batch source required' USING ERRCODE='22023';END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended('ff360-google-description-review-batch-v1:'||p_request::text,0));
 -- Keep the existing decision stable, including replay paths.
 PERFORM 1 FROM kh."القرارات_والاعتمادات" WHERE "معرف_القرار"=61 AND "الحالة"='معتمد' FOR SHARE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Approved decision required' USING ERRCODE='22023';END IF;
 FOREACH scope_key IN ARRAY ARRAY['cairo','sam_mall','khamseen'] LOOP
   -- This digest is a deterministic request namespace, not an authentication secret.
   per_target_request:=md5('ff360-google-description-review-batch-v1:'||p_request::text||':'||scope_key)::uuid;
   review_id:=kh.ff360_enqueue_description_review(per_target_request,p_version,'google_business',scope_key,'marketing_description');
   IF NOT EXISTS(SELECT 1 FROM kh.ff360_sync_release_review r WHERE r.id=review_id AND r.source_record=190 AND r.source_version=p_version AND r.content_decision=61 AND r.destination='google_business' AND r.destination_scope=scope_key AND r.field_key='marketing_description' AND r.state='blocked_destination_approval')
   THEN RAISE EXCEPTION 'Review binding mismatch' USING ERRCODE='23514';END IF;
   ids:=ids||jsonb_build_object(scope_key,review_id);
 END LOOP;
 RETURN jsonb_build_object('schema_version',1,'source_record',190,'source_version',p_version,'content_decision',61,'destination','google_business','field_key','marketing_description','state','blocked_destination_approval','dispatch_allowed',false,'review_ids',ids);
END $fn$;
REVOKE ALL ON FUNCTION kh.ff360_enqueue_google_description_review_batch(uuid,bigint) FROM PUBLIC,anon,authenticated,service_role;
DO $qa$
DECLARE req uuid:=gen_random_uuid(); req2 uuid:=gen_random_uuid(); conflict_req uuid:=gen_random_uuid(); a jsonb; b jsonb; c jsonb; conflict_id uuid; caught boolean:=false;
BEGIN
 -- Test in rolled-back subtransactions only. No persisted review or external request.
 LOCK TABLE kh.ff360_sync_release_review IN SHARE ROW EXCLUSIVE MODE;
 IF EXISTS(SELECT 1 FROM kh.ff360_sync_release_review) THEN RAISE EXCEPTION 'Use isolated empty review environment for fixture QA'; END IF;
 BEGIN
  PERFORM kh.ff360_enqueue_google_description_review_batch(NULL,236);RAISE EXCEPTION 'Null request accepted';
 EXCEPTION WHEN invalid_parameter_value THEN NULL;END;
 BEGIN
  PERFORM kh.ff360_enqueue_google_description_review_batch(req,235);RAISE EXCEPTION 'Stale version accepted';
 EXCEPTION WHEN invalid_parameter_value THEN NULL;END;
 BEGIN
  conflict_id:=kh.ff360_enqueue_description_review(md5('ff360-google-description-review-batch-v1:'||conflict_req::text||':khamseen')::uuid,236,'digital_menu','all_menu','marketing_description');
  BEGIN
   PERFORM kh.ff360_enqueue_google_description_review_batch(conflict_req,236);RAISE EXCEPTION 'Conflicting last request accepted';
  EXCEPTION WHEN unique_violation THEN IF SQLERRM<>'release request conflict' THEN RAISE;END IF;END;
  IF (SELECT count(*) FROM kh.ff360_sync_release_review)<>1 OR NOT EXISTS(SELECT 1 FROM kh.ff360_sync_release_review WHERE id=conflict_id AND destination='digital_menu') THEN RAISE EXCEPTION 'Partial Google bundle leaked';END IF;
  RAISE EXCEPTION USING ERRCODE='P0Q01',MESSAGE='rollback conflict fixture';
 EXCEPTION WHEN SQLSTATE 'P0Q01' THEN caught:=true;END;
 IF NOT caught OR EXISTS(SELECT 1 FROM kh.ff360_sync_release_review) THEN RAISE EXCEPTION 'Conflict fixture residue';END IF;
 caught:=false;
 BEGIN
  a:=kh.ff360_enqueue_google_description_review_batch(req,236);
  b:=kh.ff360_enqueue_google_description_review_batch(req,236);
  c:=kh.ff360_enqueue_google_description_review_batch(req2,236);
  IF a IS DISTINCT FROM b OR a IS DISTINCT FROM c THEN RAISE EXCEPTION 'Replay or cross-request dedup mismatch';END IF;
  IF a->>'state'<>'blocked_destination_approval' OR a->'dispatch_allowed' IS DISTINCT FROM 'false'::jsonb OR (SELECT count(*) FROM jsonb_each(a->'review_ids'))<>3 OR NOT (a->'review_ids' ?& ARRAY['cairo','sam_mall','khamseen']) THEN RAISE EXCEPTION 'Unexpected bundle result';END IF;
  IF (SELECT count(*) FROM kh.ff360_sync_release_review)<>3 OR (SELECT count(DISTINCT destination_scope) FROM kh.ff360_sync_release_review WHERE destination='google_business' AND destination_scope IN ('cairo','sam_mall','khamseen') AND state='blocked_destination_approval' AND source_version=236 AND field_key='marketing_description')<>3 THEN RAISE EXCEPTION 'Incorrect review rows';END IF;
  RAISE EXCEPTION USING ERRCODE='P0Q01',MESSAGE='rollback positive fixture';
 EXCEPTION WHEN SQLSTATE 'P0Q01' THEN caught:=true;END;
 IF NOT caught OR EXISTS(SELECT 1 FROM kh.ff360_sync_release_review) THEN RAISE EXCEPTION 'Positive fixture residue';END IF;
 IF EXISTS(SELECT 1 FROM pg_roles WHERE rolname IN ('anon','authenticated','service_role') AND has_function_privilege(rolname,'kh.ff360_enqueue_google_description_review_batch(uuid,bigint)','EXECUTE')) THEN RAISE EXCEPTION 'Unexpected direct execute grant';END IF;
END $qa$;
