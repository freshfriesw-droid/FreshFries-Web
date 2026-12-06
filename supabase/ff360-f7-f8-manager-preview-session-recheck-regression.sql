BEGIN;
DO $qa$
DECLARE u uuid:=gen_random_uuid();sid uuid:=gen_random_uuid();b uuid;r record;calls text[];sql text;denied int:=0;f record;
BEGIN
 IF current_user<>'postgres' OR auth.uid() IS NOT NULL THEN RAISE EXCEPTION 'unbound QA required';END IF;
 SELECT id INTO STRICT b FROM public.ff_branches WHERE code='cairo' AND active;
 INSERT INTO auth.users(id,email) VALUES(u,'ff360-qa-'||u::text||'@example.invalid');
 INSERT INTO public.ff_profiles(user_id,display_name,role,active) VALUES(u,'QA isolated','customer_service',true);
 INSERT INTO auth.sessions(id,user_id,created_at,updated_at,not_after) VALUES(sid,u,now(),now(),now()+interval '1 hour');
 FOR f IN SELECT * FROM (VALUES (NULL::uuid,NULL::uuid),(u,sid),(u,gen_random_uuid())) q(actor,session) LOOP
 IF ff_private.ff360_master_editor_authorized(f.actor,f.session) IS DISTINCT FROM false THEN RAISE EXCEPTION 'unauthorized manager context accepted';END IF;
 BEGIN PERFORM ff_private.ff360_pos_preview_manager(f.actor,f.session,b,'[]','{}');RAISE EXCEPTION 'pos accepted';EXCEPTION WHEN insufficient_privilege THEN denied:=denied+1;END;
 BEGIN PERFORM ff_private.ff360_pos_linked_preview_manager(f.actor,f.session,b,'delivery',gen_random_uuid());RAISE EXCEPTION 'linked accepted';EXCEPTION WHEN insufficient_privilege THEN denied:=denied+1;END;
 BEGIN PERFORM ff_private.ff360_opening_preview_manager(f.actor,f.session,'gl','{}');RAISE EXCEPTION 'opening accepted';EXCEPTION WHEN insufficient_privilege THEN denied:=denied+1;END;
 BEGIN PERFORM ff_private.ff360_material_master_intake_manager(f.actor,f.session,'bad','[]');RAISE EXCEPTION 'material accepted';EXCEPTION WHEN insufficient_privilege THEN denied:=denied+1;END;
 BEGIN PERFORM ff_private.ff360_structural_master_intake_manager(f.actor,f.session,'bad','[]');RAISE EXCEPTION 'structural accepted';EXCEPTION WHEN insufficient_privilege THEN denied:=denied+1;END;
 END LOOP;
 IF denied<>15 THEN RAISE EXCEPTION 'denial count mismatch';END IF;
 FOR r IN SELECT proname,pg_get_functiondef(oid) d,oid,provolatile FROM pg_proc WHERE oid IN ('ff_private.ff360_master_editor_authorized(uuid,uuid)'::regprocedure,'ff_private.ff360_material_master_intake_manager(uuid,uuid,text,jsonb)'::regprocedure,'ff_private.ff360_opening_preview_manager(uuid,uuid,text,jsonb)'::regprocedure,'ff_private.ff360_pos_linked_preview_manager(uuid,uuid,uuid,text,uuid)'::regprocedure,'ff_private.ff360_pos_preview_manager(uuid,uuid,uuid,jsonb,jsonb)'::regprocedure,'ff_private.ff360_structural_master_intake_manager(uuid,uuid,text,jsonb)'::regprocedure) LOOP
 IF r.provolatile<>'v' OR has_function_privilege('anon',r.oid,'EXECUTE') OR has_function_privilege('authenticated',r.oid,'EXECUTE') OR has_function_privilege('service_role',r.oid,'EXECUTE') THEN RAISE EXCEPTION 'private ACL/volatility mismatch: %',r.proname;END IF;
 IF r.proname='ff360_master_editor_authorized' THEN
  IF position('s.not_after>clock_timestamp()' in r.d)=0 OR position('u.banned_until<=clock_timestamp()' in r.d)=0 THEN RAISE EXCEPTION 'actual clock missing';END IF;
 ELSE
  IF (length(r.d)-length(replace(r.d,'ff_private.ff360_master_editor_authorized(p_actor,p_session)','')))/length('ff_private.ff360_master_editor_authorized(p_actor,p_session)')<>2 THEN RAISE EXCEPTION 'scope recheck missing';END IF;
 END IF;
 END LOOP;
END $qa$;
ROLLBACK;
