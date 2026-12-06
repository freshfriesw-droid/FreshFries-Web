BEGIN;
DO $qa$
DECLARE d jsonb;u uuid:=gen_random_uuid();sid uuid:=gen_random_uuid();bid uuid;
BEGIN
 IF auth.uid() IS NOT NULL THEN RAISE EXCEPTION 'unbound QA required';END IF;
 d:=ff_private.ff360_integration_service_reference_data();
 IF d IS NULL OR jsonb_array_length(d->'services')<>28 OR d->>'source'<>'decision_132' OR d->>'scope'<>'global_manager_only' OR d->>'connection_verified'<>'false' OR d->>'activation_authorized'<>'false' THEN RAISE EXCEPTION 'reference envelope invalid';END IF;
 IF (SELECT count(distinct r->>'service_key') FROM jsonb_array_elements(d->'services') r)<>28
 OR (SELECT count(*) FROM jsonb_array_elements(d->'services') r WHERE r->>'category'='core')<>4
 OR (SELECT count(*) FROM jsonb_array_elements(d->'services') r WHERE r->>'category'='digital')<>7
 OR (SELECT count(*) FROM jsonb_array_elements(d->'services') r WHERE r->>'category'='future' AND r->>'reference_state'='future')<>17
 OR EXISTS(SELECT 1 FROM jsonb_array_elements(d->'services') r WHERE (SELECT count(*) FROM jsonb_object_keys(r))<>5)
 OR (SELECT count(*) FROM ff_private.ff360_integration_registry)<>12
 OR EXISTS(SELECT 1 FROM ff_private.ff360_integration_registry WHERE shell_enabled) THEN RAISE EXCEPTION 'reference grouping mismatch';END IF;
 IF EXISTS(SELECT 1 FROM (VALUES ('anon'),('authenticated'),('service_role')) roles(role_name) CROSS JOIN (VALUES ('ff_private.ff360_integration_service_reference_data()'),('ff_private.ff360_integration_service_reference(uuid)')) f(sig) WHERE has_function_privilege(roles.role_name,f.sig,'EXECUTE')) THEN RAISE EXCEPTION 'private reference executable externally';END IF;
 IF ff_private.ff360_integration_service_reference(NULL) IS NOT NULL THEN RAISE EXCEPTION 'unbound access';END IF;
 SELECT id INTO STRICT bid FROM public.ff_branches WHERE code='cairo' AND ff_private.ff360_is_operating_branch(id);
 INSERT INTO auth.users(id,email) VALUES(u,'ff360-qa-'||u::text||'@example.invalid');
 INSERT INTO public.ff_profiles(user_id,display_name,role,active) VALUES(u,'QA isolated','customer_service',true);
 INSERT INTO auth.sessions(id,user_id,created_at,updated_at,not_after) VALUES(sid,u,statement_timestamp()-interval '1 hour',statement_timestamp(),statement_timestamp()+interval '1 hour');
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',u,'role','authenticated','session_id',sid)::text,true);
 IF public.ff_step12_session_valid() IS DISTINCT FROM true OR ff_private.ff360_integration_service_reference(NULL) IS NOT NULL OR ff_private.ff360_integration_service_reference(bid) IS NOT NULL THEN RAISE EXCEPTION 'scope denial failed';END IF;
 SET LOCAL ROLE authenticated;
 BEGIN PERFORM ff_private.ff360_integration_service_reference_data();RAISE EXCEPTION 'direct private read accepted';EXCEPTION WHEN insufficient_privilege THEN NULL;END;
 BEGIN PERFORM ff_private.ff360_integration_service_reference(NULL);RAISE EXCEPTION 'direct wrapper accepted';EXCEPTION WHEN insufficient_privilege THEN NULL;END;
 RESET ROLE;
 PERFORM set_config('request.jwt.claims','{}',true);
END $qa$;
ROLLBACK;
