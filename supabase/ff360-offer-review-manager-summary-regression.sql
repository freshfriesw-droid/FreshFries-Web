-- Development-only regression; no operational changes or real actor impersonation.
BEGIN;
DO $qa$
DECLARE p jsonb:='{"schema_version":1,"status":"review_required","total":2,"ready_for_mapping":1,"blocked":1,"rows":[{"id":"QA private detail"}]}'::jsonb; r jsonb; br uuid;
BEGIN
 IF current_user<>'postgres' OR auth.uid() IS NOT NULL THEN RAISE EXCEPTION 'Administrative QA context required';END IF;
 r:=ff_private.ff360_offer_review_summary(p,2);
 IF r IS DISTINCT FROM '{"schema_version":1,"scope":"global_manager_only","mode":"mapping_review_only","status":"review_required","total":2,"ready_for_mapping":1,"blocked":1}'::jsonb THEN RAISE EXCEPTION 'Projection mismatch';END IF;
 IF ff_private.ff360_offer_review_summary(p,1) IS NOT NULL OR ff_private.ff360_offer_review_summary(p||'{"blocked":2}'::jsonb,2) IS NOT NULL OR ff_private.ff360_offer_review_summary(p||'{"total":"2"}'::jsonb,2) IS NOT NULL THEN RAISE EXCEPTION 'Malformed counts accepted';END IF;
 IF ff_private.ff360_offer_review_summary('{"schema_version":1,"status":"empty","total":0,"ready_for_mapping":0,"blocked":0}'::jsonb,0)->>'status' IS DISTINCT FROM 'empty' THEN RAISE EXCEPTION 'Empty projection failed';END IF;
 IF ff_private.ff360_offer_review_summary('{"schema_version":1,"status":"invalid_count","total":101,"ready_for_mapping":0,"blocked":101}'::jsonb,101)->>'blocked' IS DISTINCT FROM '101' THEN RAISE EXCEPTION 'Oversize projection failed';END IF;
 IF ff_private.ff360_center_auxiliary(NULL) IS NOT NULL THEN RAISE EXCEPTION 'Unbound actor exposed center';END IF;
 SELECT id INTO br FROM public.ff_branches WHERE active AND code='cairo';
 IF br IS NULL OR ff_private.ff360_center_auxiliary(br) IS NOT NULL THEN RAISE EXCEPTION 'Unbound branch actor exposed center';END IF;
 IF has_function_privilege('anon','ff_private.ff360_offer_review_summary(jsonb,integer)','EXECUTE') OR has_function_privilege('authenticated','ff_private.ff360_offer_review_summary(jsonb,integer)','EXECUTE') OR has_function_privilege('service_role','ff_private.ff360_offer_review_summary(jsonb,integer)','EXECUTE') THEN RAISE EXCEPTION 'Unexpected grant';END IF;
END $qa$;
ROLLBACK;
