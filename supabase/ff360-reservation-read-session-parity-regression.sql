BEGIN;
-- Isolated cashier with no branch assignment; six denial scenarios and no business records.
DO $qa$
DECLARE u uuid:=gen_random_uuid(); sid uuid:=gen_random_uuid(); claim jsonb; variant text; n int:=0; msg text; v jsonb;
BEGIN
 IF auth.uid() IS NOT NULL THEN RAISE EXCEPTION 'QA requires unbound connection'; END IF;
 INSERT INTO auth.users(id,email) VALUES(u,'ff360-qa-'||u::text||'@example.invalid');
 INSERT INTO public.ff_profiles(user_id,display_name,role,active) VALUES(u,'QA isolated','cashier',true);
 INSERT INTO auth.sessions(id,user_id,created_at,updated_at,not_after) VALUES(sid,u,statement_timestamp()-interval '1 hour',statement_timestamp(),statement_timestamp()+interval '1 hour');
 FOREACH variant IN ARRAY ARRAY['missing','malformed','forged','expired','cutoff','banned'] LOOP
  claim:=jsonb_build_object('sub',u,'role','authenticated');
  IF variant='malformed' THEN claim:=claim||jsonb_build_object('session_id','bad');
  ELSIF variant='forged' THEN claim:=claim||jsonb_build_object('session_id',gen_random_uuid());
  ELSIF variant IN ('expired','cutoff','banned') THEN claim:=claim||jsonb_build_object('session_id',sid);END IF;
  IF variant='expired' THEN UPDATE auth.sessions SET not_after=statement_timestamp()-interval '1 second' WHERE id=sid;END IF;
  IF variant='cutoff' THEN UPDATE auth.sessions SET not_after=statement_timestamp()+interval '1 hour' WHERE id=sid;INSERT INTO ff_private.step12_staff_session_cutoffs(user_id,not_before) VALUES(u,statement_timestamp());END IF;
  IF variant='banned' THEN DELETE FROM ff_private.step12_staff_session_cutoffs WHERE user_id=u;UPDATE auth.users SET banned_until=statement_timestamp()+interval '1 hour' WHERE id=u;END IF;
  PERFORM set_config('request.jwt.claims',claim::text,true);
  IF public.ff_step12_session_valid() IS DISTINCT FROM false THEN RAISE EXCEPTION 'fixture invalid: %',variant;END IF;
  BEGIN PERFORM public.ff49_reservations_list(1);RAISE EXCEPTION 'reservation read accepted invalid session';EXCEPTION WHEN insufficient_privilege THEN GET STACKED DIAGNOSTICS msg=MESSAGE_TEXT;IF msg<>'جلسة غير صالحة' THEN RAISE EXCEPTION 'wrong denial: %',variant;END IF;n:=n+1;END;
 END LOOP;
 UPDATE auth.users SET banned_until=NULL WHERE id=u;
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',u,'role','authenticated','session_id',sid)::text,true);
 IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION 'valid fixture rejected';END IF;
 v:=public.ff49_reservations_list(1);IF v IS DISTINCT FROM '[]'::jsonb THEN RAISE EXCEPTION 'unassigned cashier received reservation';END IF;
 IF n<>6 THEN RAISE EXCEPTION 'denial count mismatch';END IF;
 PERFORM set_config('request.jwt.claims','{}',true);
END $qa$;
ROLLBACK;
