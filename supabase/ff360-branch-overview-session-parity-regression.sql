BEGIN;
-- Rollback-only synthetic cashier, duty reference and session; no real staff, rights or business rows changed.
DO $qa$
DECLARE u uuid:=gen_random_uuid();sid uuid:=gen_random_uuid();bid uuid; employee text;variant text;claim jsonb;v jsonb;n int:=0;
BEGIN
 IF auth.uid() IS NOT NULL THEN RAISE EXCEPTION 'unbound QA connection required';END IF;
 SELECT id INTO STRICT bid FROM public.ff_branches WHERE code='sam_mall' AND ff_private.ff360_is_operating_branch(id);
 SELECT 'FF-EMP-'||lpad(i::text,4,'0') INTO employee FROM generate_series(9999,9900,-1) i WHERE NOT EXISTS(SELECT 1 FROM ff_private.ff360_employee_master_refs e WHERE e.employee_code='FF-EMP-'||lpad(i::text,4,'0')) ORDER BY i DESC LIMIT 1;
 IF employee IS NULL THEN RAISE EXCEPTION 'no unused synthetic identifier';END IF;
 INSERT INTO auth.users(id,email) VALUES(u,'ff360-qa-'||u::text||'@example.invalid');
 INSERT INTO public.ff_profiles(user_id,display_name,role,active) VALUES(u,'QA isolated','cashier',true);
 INSERT INTO public.ff_user_branches(user_id,branch_id) VALUES(u,bid);
 INSERT INTO ff_private.ff360_employee_master_refs(employee_code,master_data,source_revision,source_present) VALUES(employee,jsonb_build_object('name','QA isolated','branch','سام مول','duties','مدير فرع سام مول'),1,true);
 INSERT INTO ff_private.ff360_employee_duty_roles(employee_code,duty_role,branch_id,profile_user_id,approval_ref) VALUES(employee,'branch_manager',bid,u,'QA rollback fixture only');
 INSERT INTO auth.sessions(id,user_id,created_at,updated_at,not_after) VALUES(sid,u,statement_timestamp()-interval '1 hour',statement_timestamp(),statement_timestamp()+interval '1 hour');
 claim:=jsonb_build_object('sub',u,'role','authenticated','session_id',sid);
 PERFORM set_config('request.jwt.claims',claim::text,true);
 IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION 'invalid positive fixture';END IF;
 v:=public.ff360_branch_manager_overview();
 IF v->>'scope' IS DISTINCT FROM 'assigned_branch_only' OR v->>'branch_id' IS DISTINCT FROM bid::text OR v->>'schema_version' IS DISTINCT FROM '1' THEN RAISE EXCEPTION 'positive branch overview failed';END IF;
 FOREACH variant IN ARRAY ARRAY['missing','malformed','forged','expired','cutoff','banned'] LOOP
  claim:=jsonb_build_object('sub',u,'role','authenticated');
  IF variant='malformed' THEN claim:=claim||jsonb_build_object('session_id','bad');
  ELSIF variant='forged' THEN claim:=claim||jsonb_build_object('session_id',gen_random_uuid());
  ELSIF variant IN ('expired','cutoff','banned') THEN claim:=claim||jsonb_build_object('session_id',sid);END IF;
  IF variant='expired' THEN UPDATE auth.sessions SET not_after=statement_timestamp()-interval '1 second' WHERE id=sid;END IF;
  IF variant='cutoff' THEN UPDATE auth.sessions SET not_after=statement_timestamp()+interval '1 hour' WHERE id=sid;INSERT INTO ff_private.step12_staff_session_cutoffs(user_id,not_before) VALUES(u,statement_timestamp());END IF;
  IF variant='banned' THEN DELETE FROM ff_private.step12_staff_session_cutoffs WHERE user_id=u;UPDATE auth.users SET banned_until=statement_timestamp()+interval '1 hour' WHERE id=u;END IF;
  PERFORM set_config('request.jwt.claims',claim::text,true);
  IF public.ff_step12_session_valid() IS DISTINCT FROM false OR public.ff360_branch_manager_overview() IS NOT NULL THEN RAISE EXCEPTION 'invalid session not denied: %',variant;END IF;
  n:=n+1;
 END LOOP;
 UPDATE auth.users SET banned_until=NULL WHERE id=u;
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',u,'role','authenticated','session_id',sid)::text,true);
 IF public.ff360_branch_manager_overview()->>'branch_id' IS DISTINCT FROM bid::text THEN RAISE EXCEPTION 'valid session not restored';END IF;
 DELETE FROM public.ff_user_branches WHERE user_id=u AND branch_id=bid;
 IF public.ff360_branch_manager_overview() IS NOT NULL THEN RAISE EXCEPTION 'unassigned branch manager admitted';END IF;
 IF n<>6 THEN RAISE EXCEPTION 'invalid session count';END IF;
 PERFORM set_config('request.jwt.claims','{}',true);
END $qa$;
ROLLBACK;
