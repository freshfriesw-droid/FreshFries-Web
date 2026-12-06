BEGIN;
-- Isolated synthetic non-owner session; no live identity, token or business records.
DO $qa$
DECLARE u uuid:=gen_random_uuid(); sid uuid:=gen_random_uuid(); unknown_branch uuid:=gen_random_uuid(); claim jsonb; variant text; n int:=0; error_text text; v jsonb;
BEGIN
 IF auth.uid() IS NOT NULL THEN RAISE EXCEPTION 'QA requires unbound connection'; END IF;
 INSERT INTO auth.users(id,email) VALUES(u,'ff360-qa-'||u::text||'@example.invalid');
 INSERT INTO public.ff_profiles(user_id,display_name,role,active) VALUES(u,'QA synthetic','customer_service',true);
 INSERT INTO auth.sessions(id,user_id,created_at,updated_at,not_after) VALUES(sid,u,statement_timestamp()-interval '1 hour',statement_timestamp(),statement_timestamp()+interval '1 hour');
 FOREACH variant IN ARRAY ARRAY['missing','malformed','forged','expired','cutoff','banned'] LOOP
  claim:=jsonb_build_object('sub',u,'role','authenticated');
  IF variant='malformed' THEN claim:=claim||jsonb_build_object('session_id','bad');
  ELSIF variant='forged' THEN claim:=claim||jsonb_build_object('session_id',gen_random_uuid());
  ELSIF variant IN ('expired','cutoff','banned') THEN claim:=claim||jsonb_build_object('session_id',sid);
  END IF;
  IF variant='expired' THEN UPDATE auth.sessions SET not_after=statement_timestamp()-interval '1 second' WHERE id=sid;END IF;
  IF variant='cutoff' THEN UPDATE auth.sessions SET not_after=statement_timestamp()+interval '1 hour' WHERE id=sid;INSERT INTO ff_private.step12_staff_session_cutoffs(user_id,not_before) VALUES(u,statement_timestamp());END IF;
  IF variant='banned' THEN DELETE FROM ff_private.step12_staff_session_cutoffs WHERE user_id=u;UPDATE auth.users SET banned_until=statement_timestamp()+interval '1 hour' WHERE id=u;END IF;
  PERFORM set_config('request.jwt.claims',claim::text,true);
  IF public.ff_step12_session_valid() IS DISTINCT FROM false THEN RAISE EXCEPTION 'fixture invalid: %',variant;END IF;
  BEGIN PERFORM public.ff40_operations_alerts(unknown_branch);RAISE EXCEPTION 'alerts accepted invalid session';EXCEPTION WHEN insufficient_privilege THEN GET STACKED DIAGNOSTICS error_text=MESSAGE_TEXT;IF error_text<>'جلسة غير صالحة' THEN RAISE EXCEPTION 'wrong alerts denial: %',variant;END IF;n:=n+1;END;
  BEGIN PERFORM public.ff_luxe_dispatch_preview(unknown_branch,'QA');RAISE EXCEPTION 'dispatch accepted invalid session';EXCEPTION WHEN insufficient_privilege THEN GET STACKED DIAGNOSTICS error_text=MESSAGE_TEXT;IF error_text<>'جلسة غير صالحة' THEN RAISE EXCEPTION 'wrong dispatch denial: %',variant;END IF;n:=n+1;END;
 END LOOP;
 UPDATE auth.users SET banned_until=NULL WHERE id=u;
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',u,'role','authenticated','session_id',sid)::text,true);
 IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION 'valid synthetic session rejected';END IF;
 v:=public.ff_luxe_dispatch_preview(unknown_branch,'QA');IF v IS DISTINCT FROM '{"state":"invalid_branch"}'::jsonb THEN RAISE EXCEPTION 'dispatch branch contract changed';END IF;
 BEGIN PERFORM public.ff40_operations_alerts(unknown_branch);RAISE EXCEPTION 'invalid branch accepted';EXCEPTION WHEN insufficient_privilege THEN GET STACKED DIAGNOSTICS error_text=MESSAGE_TEXT;IF error_text<>'الفرع غير مصرح به' THEN RAISE EXCEPTION 'alerts branch guard changed';END IF;END;
 IF n<>12 THEN RAISE EXCEPTION 'denial count mismatch';END IF;
 IF EXISTS (SELECT 1 FROM pg_proc WHERE oid IN ('public.ff40_operations_alerts(uuid)'::regprocedure,'public.ff_luxe_dispatch_preview(uuid,text)'::regprocedure) AND (proacl::text IS DISTINCT FROM '{postgres=X/postgres,authenticated=X/postgres,service_role=X/postgres}' OR NOT prosecdef OR provolatile<>'s')) THEN RAISE EXCEPTION 'ACL or routine properties changed';END IF;
 PERFORM set_config('request.jwt.claims','{}',true);
END $qa$;
ROLLBACK;
