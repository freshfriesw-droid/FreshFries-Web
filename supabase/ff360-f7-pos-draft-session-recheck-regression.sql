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
DO $qa$
DECLARE f text;g text;expr text;row record;actual boolean;
BEGIN
 IF auth.uid() IS NOT NULL THEN RAISE EXCEPTION 'unbound QA required';END IF;
 f:=pg_get_functiondef('ff_private.ff360_financial_dev_status(uuid)'::regprocedure);g:=pg_get_functiondef('ff_private.ff360_cashbox_opening_draft_insert_guard()'::regprocedure);
 IF position('JOIN public.ff_profiles p ON p.user_id=a.user_id JOIN public.ff_user_branches ub ON ub.user_id=a.user_id AND ub.branch_id=d.branch_id WHERE a.desk_code=d.code AND p.active AND p.role=''cashier''' in f)=0 OR position('JOIN public.ff_profiles p ON p.user_id=a.user_id JOIN public.ff_user_branches ub ON ub.user_id=a.user_id AND ub.branch_id=d.branch_id WHERE d.code=NEW.desk_code' in g)=0 THEN RAISE EXCEPTION 'branch membership guard absent';END IF;
 -- Extract the actual assignment predicate and evaluate it on fixtures without any writes.
 expr:=substring(f FROM '(EXISTS\(SELECT 1 FROM public\.ff_luxe_cashier_staff_desks a[^\n]+\)) assigned');
 IF expr IS NULL THEN RAISE EXCEPTION 'assignment predicate missing';END IF;
 expr:=replace(replace(replace(expr,'public.ff_luxe_cashier_staff_desks','assignments'),'public.ff_profiles','profiles'),'public.ff_user_branches','memberships');
 FOR row IN SELECT * FROM (VALUES (true,'cashier',true,true),(true,'cashier',false,false),(false,'cashier',true,false),(true,'customer_service',true,false),(false,'customer_service',false,false)) x(active,role,member,expected) LOOP
 EXECUTE 'WITH assignments(user_id,desk_code) AS (VALUES (1,''desk'')), profiles(user_id,active,role) AS (VALUES (1,$1,$2)), memberships(user_id,branch_id) AS (VALUES (1,CASE WHEN $3 THEN ''branch'' ELSE ''other'' END)), desks(code,branch_id) AS (VALUES (''desk'',''branch'')) SELECT '||expr||' FROM desks d' INTO actual USING row.active,row.role,row.member;
 IF actual IS DISTINCT FROM row.expected THEN RAISE EXCEPTION 'assignment predicate mismatch';END IF;
 END LOOP;
 IF ff_private.ff360_financial_dev_status(NULL) IS NOT NULL THEN RAISE EXCEPTION 'manager status leaked without scope';END IF;
END $qa$;
ROLLBACK;
