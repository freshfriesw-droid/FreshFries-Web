BEGIN;
DO $qa$
DECLARE u uuid:=gen_random_uuid();sid uuid:=gen_random_uuid();b uuid;qid uuid:=gen_random_uuid();f record;n int:=0;before_counts bigint;
BEGIN
 IF current_user<>'postgres' OR auth.uid() IS NOT NULL THEN RAISE EXCEPTION 'unbound QA required';END IF;
 SELECT br.id INTO STRICT b FROM public.ff_branches br WHERE br.code='cairo' AND br.active;
 SELECT count(*) INTO before_counts FROM ff_private.ff360_hr_day_reviews;
 INSERT INTO auth.users(id,email) VALUES(u,'ff360-qa-'||u::text||'@example.invalid');
 INSERT INTO public.ff_profiles(user_id,display_name,role,active) VALUES(u,'QA isolated','customer_service',true);
 INSERT INTO auth.sessions(id,user_id,created_at,updated_at,not_after) VALUES(sid,u,now(),now(),now()+interval '1 hour');
 FOR f IN SELECT * FROM (VALUES ('{}'::jsonb),(jsonb_build_object('sub',u,'role','authenticated')),(jsonb_build_object('sub',u,'role','authenticated','session_id','bad')),(jsonb_build_object('sub',u,'role','authenticated','session_id',gen_random_uuid())),(jsonb_build_object('sub',u,'role','authenticated','session_id',sid))) v(c) LOOP
 PERFORM set_config('request.jwt.claims',f.c::text,true);
 BEGIN PERFORM ff_private.ff360_hr_review_day_dev(qid,b,'QA-ISOLATED',current_date,'present','QA evidence','QA approval',NULL);RAISE EXCEPTION 'review denial expected';EXCEPTION WHEN insufficient_privilege THEN n:=n+1;END;
 BEGIN PERFORM ff_private.ff360_hr_review_day_dev(qid,NULL,'QA-ISOLATED',current_date,'present','QA evidence','QA approval',NULL);RAISE EXCEPTION 'null branch denial expected';EXCEPTION WHEN insufficient_privilege THEN n:=n+1;END;
 BEGIN
 INSERT INTO ff_private.ff360_hr_day_reviews(request_id,request_hash,employee_code,staff_id,branch_id,work_day,day_status,evidence_ref,approval_ref,reviewed_by,supersedes) VALUES(qid,repeat('a',64),'QA-ISOLATED',qid,b,current_date,'present','QA evidence','QA approval',u,NULL);
 RAISE EXCEPTION 'trigger denial expected';
 EXCEPTION WHEN insufficient_privilege THEN n:=n+1;END;
 END LOOP;
 PERFORM set_config('request.jwt.claims','{}',true);
 IF n<>15 OR (SELECT count(*) FROM ff_private.ff360_hr_day_reviews)<>before_counts THEN RAISE EXCEPTION 'HR denial or row count mismatch';END IF;
 FOR f IN SELECT oid,proname,pg_get_functiondef(oid) d FROM pg_proc WHERE oid IN ('ff_private.ff360_hr_day_review_guard()'::regprocedure,'ff_private.ff360_hr_review_day_dev(uuid,uuid,text,date,text,text,text,uuid)'::regprocedure) LOOP
 IF has_function_privilege('anon',f.oid,'EXECUTE') OR has_function_privilege('authenticated',f.oid,'EXECUTE') OR has_function_privilege('service_role',f.oid,'EXECUTE') THEN RAISE EXCEPTION 'direct HR grant changed';END IF;
 IF (length(f.d)-length(replace(f.d,'ff_private.ff360_pos_draft_scope_current(','')))/length('ff_private.ff360_pos_draft_scope_current(')<>(CASE WHEN f.proname='ff360_hr_day_review_guard' THEN 3 ELSE 5 END) THEN RAISE EXCEPTION 'HR recheck count mismatch';END IF;
 END LOOP;
END $qa$;
ROLLBACK;
