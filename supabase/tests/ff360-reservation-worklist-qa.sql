BEGIN;
DO $qa$
DECLARE manager uuid:=gen_random_uuid();cashier uuid:=gen_random_uuid();driver uuid:=gen_random_uuid();sm uuid:=gen_random_uuid();sc uuid:=gen_random_uuid();sd uuid:=gen_random_uuid();b1 uuid:=gen_random_uuid();b2 uuid:=gen_random_uuid();old_open uuid:=gen_random_uuid();future_open uuid:=gen_random_uuid();other_open uuid:=gen_random_uuid();recent_done uuid:=gen_random_uuid();old_done uuid:=gen_random_uuid();r jsonb;ids jsonb;
BEGIN
 INSERT INTO auth.users(id) VALUES(manager),(cashier),(driver);
 INSERT INTO auth.sessions VALUES(sm,manager,now(),now()+interval '1 hour'),(sc,cashier,now(),now()+interval '1 hour'),(sd,driver,now(),now()+interval '1 hour');
 INSERT INTO public.ff_profiles VALUES(manager,'manager',true),(cashier,'cashier',true),(driver,'driver',true);
 INSERT INTO public.ff_branches VALUES(b1,true),(b2,true);
 INSERT INTO public.ff_user_branches VALUES(cashier,b1),(driver,b1);
 INSERT INTO public.ff49_reservations(id,branch_id,customer_name,customer_phone,pickup_at,pickup_unspecified,items,notes,created_by,status) VALUES
 (old_open,b1,'QA unresolved','000000000',now()-interval '7 days',false,'[]','',manager,'preparing'),
 (future_open,b1,'QA future','000000000',now()+interval '2 days',false,'[]','',manager,'new'),
 (other_open,b2,'QA other branch','000000000',now()+interval '1 day',false,'[]','',manager,'confirmed'),
 (recent_done,b1,'QA closed recent','000000000',now()-interval '2 days',false,'[]','',manager,'collected'),
 (old_done,b1,'QA closed old','000000000',now()-interval '4 days',false,'[]','',manager,'cancelled');
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',manager,'session_id',sm,'role','authenticated')::text,true);
 r:=public.ff49_reservations_list(3);
 SELECT jsonb_agg(v->'id' ORDER BY ord) INTO ids FROM jsonb_array_elements(r) WITH ORDINALITY x(v,ord);
 IF ids IS DISTINCT FROM jsonb_build_array(old_open,other_open,future_open) THEN RAISE EXCEPTION 'global actionable priority mismatch';END IF;
 r:=public.ff49_reservations_list(80);
 SELECT jsonb_agg(v->'id' ORDER BY ord) INTO ids FROM jsonb_array_elements(r) WITH ORDINALITY x(v,ord);
 IF ids IS DISTINCT FROM jsonb_build_array(old_open,other_open,future_open,recent_done) THEN RAISE EXCEPTION 'global history window mismatch';END IF;
 IF jsonb_array_length(public.ff49_reservations_list(0))<>1 THEN RAISE EXCEPTION 'limit normalization changed';END IF;
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',cashier,'session_id',sc,'role','authenticated')::text,true);
 r:=public.ff49_reservations_list(2);
 SELECT jsonb_agg(v->'id' ORDER BY ord) INTO ids FROM jsonb_array_elements(r) WITH ORDINALITY x(v,ord);
 IF ids IS DISTINCT FROM jsonb_build_array(old_open,future_open) THEN RAISE EXCEPTION 'cashier branch or actionable priority mismatch';END IF;
 r:=public.ff49_reservations_list(80);
 SELECT jsonb_agg(v->'id' ORDER BY ord) INTO ids FROM jsonb_array_elements(r) WITH ORDINALITY x(v,ord);
 IF ids IS DISTINCT FROM jsonb_build_array(old_open,future_open,recent_done) THEN RAISE EXCEPTION 'cashier history scope mismatch';END IF;
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',driver,'session_id',sd,'role','authenticated')::text,true);
 BEGIN PERFORM public.ff49_reservations_list(80);RAISE EXCEPTION 'driver read allowed';EXCEPTION WHEN insufficient_privilege THEN NULL;END;
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',manager,'session_id',sm,'role','authenticated')::text,true);
 UPDATE auth.sessions SET not_after=now()-interval '1 second' WHERE id=sm;
 BEGIN PERFORM public.ff49_reservations_list(80);RAISE EXCEPTION 'expired session allowed';EXCEPTION WHEN insufficient_privilege THEN NULL;END;
 IF (SELECT count(*) FROM public.ff49_reservations)<>5 OR EXISTS(SELECT FROM public.ff49_reservation_events) OR EXISTS(SELECT FROM public.ff70_atomic_requests) THEN RAISE EXCEPTION 'read unexpectedly mutated';END IF;
 RAISE NOTICE 'PASS unresolved reservation visibility, actionable priority before history, unchanged terminal history window, exact branch/role/session denial, no writes';
END $qa$;
ROLLBACK;
