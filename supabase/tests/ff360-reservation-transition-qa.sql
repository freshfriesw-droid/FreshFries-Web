BEGIN;
CREATE FUNCTION ff_private.qa_transition_corrupt() RETURNS trigger LANGUAGE plpgsql AS $fn$
BEGIN IF current_setting('qa.transition',true)='yes' THEN NEW.items:='[{"name":"corrupt"}]'::jsonb;END IF;RETURN NEW;END $fn$;
CREATE TRIGGER qa_transition_corrupt BEFORE UPDATE ON public.ff49_reservations FOR EACH ROW EXECUTE FUNCTION ff_private.qa_transition_corrupt();
CREATE FUNCTION ff_private.qa_transition_event_corrupt() RETURNS trigger LANGUAGE plpgsql AS $fn$
BEGIN IF current_setting('qa.event',true)='yes' THEN NEW.note:='corrupt';END IF;RETURN NEW;END $fn$;
CREATE TRIGGER qa_transition_event_corrupt BEFORE INSERT ON public.ff49_reservation_events FOR EACH ROW EXECUTE FUNCTION ff_private.qa_transition_event_corrupt();
DO $qa$
DECLARE a uuid:=gen_random_uuid();s uuid:=gen_random_uuid();b uuid:=gen_random_uuid();b2 uuid:=gen_random_uuid();c uuid:=gen_random_uuid();sc uuid:=gen_random_uuid();rid uuid:=gen_random_uuid();other uuid:=gen_random_uuid();step text;rev int:=1; r jsonb;old jsonb;
BEGIN
 INSERT INTO auth.users(id) VALUES(a),(c);INSERT INTO auth.sessions VALUES(s,a,now(),now()+interval '1 hour'),(sc,c,now(),now()+interval '1 hour');
 INSERT INTO public.ff_profiles VALUES(a,'manager',true),(c,'cashier',true);INSERT INTO public.ff_branches VALUES(b,true),(b2,true);INSERT INTO public.ff_user_branches VALUES(c,b);
 INSERT INTO public.ff49_reservations(id,branch_id,customer_name,customer_phone,pickup_at,pickup_unspecified,items,notes,created_by,status) VALUES(rid,b,'QA','000000000',now(),true,'[{"name":"QA","qty":1,"price":100}]','',a,'new'),(other,b2,'QA other','000000000',now(),true,'[]','',a,'new');
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',a,'session_id',s,'role','authenticated')::text,true);
 SELECT to_jsonb(q) INTO old FROM public.ff49_reservations q WHERE id=rid;
 FOREACH step IN ARRAY ARRAY['qa.transition','qa.event'] LOOP
  PERFORM set_config(step,'yes',true);
  BEGIN PERFORM public.ff49_reservation_transition(rid,'reviewed','QA');RAISE EXCEPTION 'corruption accepted';EXCEPTION WHEN invalid_parameter_value THEN NULL;END;
  PERFORM set_config(step,'no',true);
  IF (SELECT to_jsonb(q) FROM public.ff49_reservations q WHERE id=rid) IS DISTINCT FROM old OR EXISTS(SELECT FROM public.ff49_reservation_events) THEN RAISE EXCEPTION 'rollback failed';END IF;
 END LOOP;
 FOREACH step IN ARRAY ARRAY['reviewed','confirmed','preparing','ready','collected'] LOOP
  r:=public.ff49_reservation_transition(rid,step,'QA');rev:=rev+1;
  IF r IS DISTINCT FROM jsonb_build_object('reservation_id',rid,'status',step) OR NOT EXISTS(SELECT FROM public.ff49_reservations WHERE id=rid AND status=step AND revision=rev AND updated_by=a) THEN RAISE EXCEPTION 'transition mismatch';END IF;
 END LOOP;
 IF (SELECT count(*) FROM public.ff49_reservation_events WHERE reservation_id=rid)<>5 THEN RAISE EXCEPTION 'event count mismatch';END IF;
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',c,'session_id',sc,'role','authenticated')::text,true);
 BEGIN PERFORM public.ff49_reservation_transition(other,'reviewed','QA');RAISE EXCEPTION 'cross branch accepted';EXCEPTION WHEN insufficient_privilege THEN NULL;END;
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',a,'session_id',s,'role','authenticated')::text,true);
 BEGIN PERFORM public.ff49_reservation_transition(other,NULL,'QA');RAISE EXCEPTION 'null transition accepted' USING ERRCODE='XX000';EXCEPTION WHEN raise_exception THEN NULL;END;
 BEGIN PERFORM public.ff49_reservation_transition(rid,'cancelled','QA reason');RAISE EXCEPTION 'terminal change accepted' USING ERRCODE='XX000';EXCEPTION WHEN raise_exception THEN NULL;END;
 BEGIN PERFORM public.ff49_reservation_transition(other,'cancelled','x');RAISE EXCEPTION 'missing reason accepted' USING ERRCODE='XX000';EXCEPTION WHEN raise_exception THEN NULL;END;
 r:=public.ff49_reservation_transition(other,'cancelled','QA reason');IF r->>'status'<>'cancelled' THEN RAISE EXCEPTION 'cancel failed';END IF;
 IF (SELECT count(*) FROM public.ff49_reservation_events)<>6 THEN RAISE EXCEPTION 'unexpected event writes';END IF;
 RAISE NOTICE 'PASS five authorized transitions, cancellation, immutable reservation fields, exact audit and corruption rollback, terminal/null and branch denial';
END $qa$;
ROLLBACK;
