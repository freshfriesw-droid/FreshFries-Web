-- Applied Knowledge Hub migration 20261204084239
-- F10: deterministic retry planning for a future authorized destination adapter.
-- Reuse existing response disposition; this is not an outbox dispatcher or a grant.
-- Retry candidates require independent destination verification and revalidation of approval.
CREATE FUNCTION kh.ff360_sync_retry_plan(p_http_status integer,p_attempt integer,p_observed_at timestamptz,p_retry_after_seconds integer DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql STABLE SET search_path TO '' AS $fn$
DECLARE disposition text;delay_seconds integer;not_before timestamptz;action text;next_attempt integer;
BEGIN
 IF p_attempt IS NULL OR p_attempt NOT BETWEEN 1 AND 10 OR p_observed_at IS NULL OR NOT isfinite(p_observed_at) OR p_retry_after_seconds<0 OR (p_http_status IS NULL AND p_retry_after_seconds IS NOT NULL) THEN RAISE EXCEPTION 'invalid synchronization retry metadata' USING ERRCODE='22023';END IF;
 IF p_http_status IS NULL THEN
  disposition:=CASE WHEN p_attempt>=5 THEN 'manual_review_retry_limit' ELSE 'retry_backoff_required' END;
 ELSE
  disposition:=kh.ff360_sync_response_disposition(p_http_status,p_attempt,p_retry_after_seconds);
 END IF;
 IF disposition IN ('retry_after_required','retry_backoff_required') THEN
  delay_seconds:=greatest(30*(1<<(p_attempt-1)),coalesce(p_retry_after_seconds,0));
  not_before:=p_observed_at+make_interval(secs=>delay_seconds::double precision);
  next_attempt:=p_attempt+1;
  action:='verify_destination_before_retry';
 ELSIF disposition='independent_verification_required' THEN action:='verify_result';
 ELSIF disposition='blocked_authorization' THEN action:='reauthorization_required';
 ELSIF disposition='blocked_conflict' THEN action:='reconcile_source_destination';
 ELSE action:='manual_review';END IF;
 RETURN jsonb_build_object('schema_version',1,'mode','development_retry_plan_only','disposition',disposition,'next_action',action,'delay_seconds',delay_seconds,'not_before',not_before,'next_attempt',next_attempt,'attempt_limit',5,'dispatch_allowed',false,'requires_current_authorization',true,'requires_independent_verification',true,'transport_outcome_unknown',p_http_status IS NULL OR p_http_status=408 OR p_http_status BETWEEN 500 AND 599);
END $fn$;
REVOKE ALL ON FUNCTION kh.ff360_sync_retry_plan(integer,integer,timestamptz,integer) FROM PUBLIC,anon,authenticated,service_role;
DO $qa$
DECLARE t timestamptz:='2026-12-04T08:00:00Z';r jsonb;hits integer:=0;rejected boolean;
BEGIN
 r:=kh.ff360_sync_retry_plan(429,1,t,120);
 IF r->>'next_action'<>'verify_destination_before_retry' OR (r->>'not_before')::timestamptz<>t+interval '120 seconds' OR (r->>'delay_seconds')::integer<>120 OR (r->>'next_attempt')::integer<>2 THEN RAISE EXCEPTION 'Retry-After not honored';END IF;hits:=hits+1;
 r:=kh.ff360_sync_retry_plan(429,2,t,1);
 IF (r->>'delay_seconds')::integer<>60 OR (r->>'not_before')::timestamptz<>t+interval '60 seconds' THEN RAISE EXCEPTION 'backoff floor not honored';END IF;hits:=hits+1;
 r:=kh.ff360_sync_retry_plan(429,1,t,172800);
 IF (r->>'not_before')::timestamptz<>t+interval '2 days' THEN RAISE EXCEPTION 'long server delay truncated';END IF;hits:=hits+1;
 r:=kh.ff360_sync_retry_plan(503,3,t,600);
 IF (r->>'delay_seconds')::integer<>600 OR r->>'transport_outcome_unknown'<>'true' THEN RAISE EXCEPTION 'server error retry or uncertainty lost';END IF;hits:=hits+1;
 r:=kh.ff360_sync_retry_plan(NULL,1,t,NULL);
 IF r->>'next_action'<>'verify_destination_before_retry' OR r->>'transport_outcome_unknown'<>'true' OR (r->>'delay_seconds')::integer<>30 THEN RAISE EXCEPTION 'transport ambiguity treated as safe send';END IF;hits:=hits+1;
 r:=kh.ff360_sync_retry_plan(408,4,t,NULL);
 IF (r->>'delay_seconds')::integer<>240 OR (r->>'next_attempt')::integer<>5 OR r->>'transport_outcome_unknown'<>'true' THEN RAISE EXCEPTION 'fourth attempt backoff mismatch';END IF;hits:=hits+1;
 FOR r IN SELECT kh.ff360_sync_retry_plan(x,5,t,CASE WHEN x IS NULL THEN NULL ELSE 30 END) FROM unnest(ARRAY[429,503,408,NULL]::integer[]) x LOOP
 IF r->>'disposition'<>'manual_review_retry_limit' OR r->>'next_action'<>'manual_review' OR r->'not_before'<>'null'::jsonb OR r->'next_attempt'<>'null'::jsonb THEN RAISE EXCEPTION 'retry limit bypassed';END IF;END LOOP;hits:=hits+1;
 FOR r IN SELECT kh.ff360_sync_retry_plan(x,1,t,NULL) FROM unnest(ARRAY[200,201,204]) x LOOP
 IF r->>'next_action'<>'verify_result' OR r->'next_attempt'<>'null'::jsonb THEN RAISE EXCEPTION 'HTTP success treated as verified publication';END IF;END LOOP;hits:=hits+1;
 FOR r IN SELECT kh.ff360_sync_retry_plan(x,1,t,NULL) FROM unnest(ARRAY[401,403]) x LOOP
 IF r->>'next_action'<>'reauthorization_required' OR r->'not_before'<>'null'::jsonb THEN RAISE EXCEPTION 'authorization failure retried';END IF;END LOOP;hits:=hits+1;
 FOR r IN SELECT kh.ff360_sync_retry_plan(x,1,t,NULL) FROM unnest(ARRAY[409,412]) x LOOP
 IF r->>'next_action'<>'reconcile_source_destination' OR r->'next_attempt'<>'null'::jsonb THEN RAISE EXCEPTION 'conflict retried';END IF;END LOOP;hits:=hits+1;
 FOR r IN SELECT kh.ff360_sync_retry_plan(x,1,t,NULL) FROM unnest(ARRAY[301,302,400,404]) x LOOP
 IF r->>'next_action'<>'manual_review' THEN RAISE EXCEPTION 'redirect or permanent error retried';END IF;END LOOP;hits:=hits+1;
 rejected:=false;BEGIN PERFORM kh.ff360_sync_retry_plan(429,0,t,0);EXCEPTION WHEN invalid_parameter_value THEN rejected:=true;END;IF NOT rejected THEN RAISE EXCEPTION 'invalid attempt accepted';END IF;hits:=hits+1;
 rejected:=false;BEGIN PERFORM kh.ff360_sync_retry_plan(NULL,1,t,120);EXCEPTION WHEN invalid_parameter_value THEN rejected:=true;END;IF NOT rejected THEN RAISE EXCEPTION 'Retry-After without response accepted';END IF;hits:=hits+1;
 rejected:=false;BEGIN PERFORM kh.ff360_sync_retry_plan(429,1,t,-1);EXCEPTION WHEN invalid_parameter_value THEN rejected:=true;END;IF NOT rejected THEN RAISE EXCEPTION 'negative delay accepted';END IF;hits:=hits+1;
 FOR r IN SELECT kh.ff360_sync_retry_plan(x,1,t,NULL) FROM unnest(ARRAY[200,301,401,403,409,412,429,500,408,NULL]::integer[]) x LOOP
 IF r->>'dispatch_allowed'<>'false' OR r->>'requires_current_authorization'<>'true' OR r->>'requires_independent_verification'<>'true' THEN RAISE EXCEPTION 'retry plan authorizes dispatch';END IF;END LOOP;hits:=hits+1;
 IF EXISTS(SELECT 1 FROM unnest(ARRAY['anon','authenticated','service_role']) x WHERE has_function_privilege(x,'kh.ff360_sync_retry_plan(integer,integer,timestamptz,integer)','EXECUTE')) THEN RAISE EXCEPTION 'unexpected client grant';END IF;hits:=hits+1;
 IF hits<>16 THEN RAISE EXCEPTION 'QA count mismatch';END IF;
END $qa$;

