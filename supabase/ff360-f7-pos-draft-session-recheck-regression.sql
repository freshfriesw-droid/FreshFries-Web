BEGIN;
DO $qa$
DECLARE u uuid:=gen_random_uuid();sid uuid:=gen_random_uuid();b uuid;f record;n int:=0;baseline bigint;expected int;
BEGIN
 IF auth.uid() IS NOT NULL OR current_user<>'postgres' THEN RAISE EXCEPTION 'unbound QA required';END IF;
 SELECT id INTO STRICT b FROM public.ff_branches WHERE code='cairo' AND active;
 SELECT count(*) INTO baseline FROM ff_private.ff360_pos_drafts;
 INSERT INTO auth.users(id,email) VALUES(u,'ff360-qa-'||u::text||'@example.invalid');
 INSERT INTO public.ff_profiles(user_id,display_name,role,active) VALUES(u,'QA isolated','customer_service',true);
 INSERT INTO auth.sessions(id,user_id,created_at,updated_at,not_after) VALUES(sid,u,now(),now(),now()+interval '1 hour');
 FOR f IN SELECT * FROM (VALUES ('{}'::jsonb),(jsonb_build_object('sub',u,'role','authenticated')),(jsonb_build_object('sub',u,'role','authenticated','session_id','bad')),(jsonb_build_object('sub',u,'role','authenticated','session_id',gen_random_uuid())),(jsonb_build_object('sub',u,'role','authenticated','session_id',sid))) v(c) LOOP
 PERFORM set_config('request.jwt.claims',f.c::text,true);
 IF ff_private.ff360_pos_draft_scope_current(b) IS DISTINCT FROM false THEN RAISE EXCEPTION 'invalid manager scope accepted';END IF;
 BEGIN PERFORM ff_private.ff360_pos_create_local_draft(gen_random_uuid(),b,'[]');RAISE EXCEPTION 'local denial expected';EXCEPTION WHEN insufficient_privilege THEN n:=n+1;END;
 BEGIN PERFORM ff_private.ff360_pos_create_linked_draft(gen_random_uuid(),b,'delivery',gen_random_uuid());RAISE EXCEPTION 'linked denial expected';EXCEPTION WHEN insufficient_privilege THEN n:=n+1;END;
 END LOOP;
 PERFORM set_config('request.jwt.claims','{}',true);
 IF n<>10 OR (SELECT count(*) FROM ff_private.ff360_pos_drafts)<>baseline THEN RAISE EXCEPTION 'unexpected draft outcome';END IF;
 FOR f IN SELECT proname,oid,pg_get_functiondef(oid) def FROM pg_proc WHERE oid IN ('ff_private.ff360_pos_draft_scope_current(uuid)'::regprocedure,'ff_private.ff360_pos_create_linked_draft(uuid,uuid,text,uuid)'::regprocedure,'ff_private.ff360_pos_create_local_draft(uuid,uuid,jsonb)'::regprocedure,'ff_private.ff360_pos_draft_insert_guard()'::regprocedure) LOOP
 IF has_function_privilege('authenticated',f.oid,'EXECUTE') OR has_function_privilege('anon',f.oid,'EXECUTE') OR has_function_privilege('service_role',f.oid,'EXECUTE') THEN RAISE EXCEPTION 'draft direct grant changed';END IF;
 IF f.proname<>'ff360_pos_draft_scope_current' THEN
 expected:=CASE f.proname WHEN 'ff360_pos_create_local_draft' THEN 5 WHEN 'ff360_pos_create_linked_draft' THEN 4 ELSE 2 END;
 IF (length(f.def)-length(replace(f.def,'ff_private.ff360_pos_draft_scope_current(','')))/length('ff_private.ff360_pos_draft_scope_current(')<>expected THEN RAISE EXCEPTION 'draft scope checks missing';END IF;
 END IF;
 END LOOP;
END $qa$;
ROLLBACK;
