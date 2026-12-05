-- F8: fail-closed private manager boundary; synthetic identities rolled back.
-- Does not create a second manager, sign a JWT, or test live owner login.
DO $qa$
DECLARE actor uuid:=gen_random_uuid(); sid uuid:=gen_random_uuid(); bad uuid:=gen_random_uuid();
 p jsonb:='{}'::jsonb; t record; passed int:=0; before_counts jsonb; after_counts jsonb;
BEGIN
 SELECT jsonb_build_array((SELECT count(*) FROM auth.users),(SELECT count(*) FROM auth.sessions),(SELECT count(*) FROM public.ff_profiles),(SELECT count(*) FROM ff_private.ff360_gl_entries),(SELECT count(*) FROM ff_private.ff360_inventory_movements),(SELECT count(*) FROM ff_private.ff360_inventory_balances)) INTO before_counts;
 BEGIN
  INSERT INTO auth.users(id) VALUES(actor);
  INSERT INTO public.ff_profiles(user_id,display_name,role,active) VALUES(actor,'SYNTHETIC QA ONLY','supervisor',true);
  INSERT INTO auth.sessions(id,user_id,created_at,updated_at,not_after) VALUES(sid,actor,statement_timestamp(),statement_timestamp(),statement_timestamp()+interval '1 hour');
  IF ff_private.ff360_master_editor_authorized(actor,sid) IS DISTINCT FROM false THEN RAISE EXCEPTION 'nonmanager unexpectedly authorized'; END IF;
  passed:=passed+1;
  FOR t IN SELECT * FROM (VALUES
   (NULL::uuid,NULL::uuid,'gl'),(NULL::uuid,NULL::uuid,'inventory'),
   (bad,sid,'gl'),(actor,bad,'inventory'),
   (actor,sid,'gl'),(actor,sid,'inventory'),
   (actor,sid,'arbitrary'),(actor,sid,NULL::text)
  ) x(a,s,d) LOOP
   BEGIN
    PERFORM ff_private.ff360_opening_preview_manager(t.a,t.s,t.d,p);
    RAISE EXCEPTION 'unauthorized boundary accepted';
   EXCEPTION WHEN insufficient_privilege THEN passed:=passed+1;
   END;
  END LOOP;
  UPDATE auth.sessions SET not_after=statement_timestamp()-interval '1 second' WHERE id=sid AND user_id=actor;
  BEGIN
   PERFORM ff_private.ff360_opening_preview_manager(actor,sid,'gl',p);
   RAISE EXCEPTION 'expired session accepted';
  EXCEPTION WHEN insufficient_privilege THEN passed:=passed+1;
  END;
  RAISE EXCEPTION USING ERRCODE='PZ001',MESSAGE='intentional rollback of synthetic manager boundary fixtures';
 EXCEPTION WHEN SQLSTATE 'PZ001' THEN
  IF SQLERRM IS DISTINCT FROM 'intentional rollback of synthetic manager boundary fixtures' OR passed<>10 THEN RAISE EXCEPTION 'unexpected rollback marker or count'; END IF;
 END;
 SELECT jsonb_build_array((SELECT count(*) FROM auth.users),(SELECT count(*) FROM auth.sessions),(SELECT count(*) FROM public.ff_profiles),(SELECT count(*) FROM ff_private.ff360_gl_entries),(SELECT count(*) FROM ff_private.ff360_inventory_movements),(SELECT count(*) FROM ff_private.ff360_inventory_balances)) INTO after_counts;
 IF before_counts IS DISTINCT FROM after_counts OR EXISTS(SELECT 1 FROM auth.users WHERE id=actor) OR EXISTS(SELECT 1 FROM auth.sessions WHERE id=sid) THEN RAISE EXCEPTION 'fixture residue'; END IF;
 IF has_function_privilege('anon','ff_private.ff360_opening_preview_manager(uuid,uuid,text,jsonb)','EXECUTE') OR has_function_privilege('authenticated','ff_private.ff360_opening_preview_manager(uuid,uuid,text,jsonb)','EXECUTE') OR has_function_privilege('service_role','ff_private.ff360_opening_preview_manager(uuid,uuid,text,jsonb)','EXECUTE') THEN RAISE EXCEPTION 'unexpected privilege'; END IF;
 IF EXISTS(SELECT 1 FROM ff_private.ff360_financial_dev_gate WHERE enabled) OR EXISTS(SELECT 1 FROM ff_private.ff360_gl_dev_gate WHERE enabled) OR EXISTS(SELECT 1 FROM ff_private.ff360_inventory_dev_gate WHERE enabled) THEN RAISE EXCEPTION 'gate changed'; END IF;
END; $qa$;
SELECT 'PASS' result,10 fixture_checks,(SELECT count(*) FROM ff_private.ff360_gl_entries) entries,(SELECT count(*) FROM ff_private.ff360_inventory_movements) movements;
