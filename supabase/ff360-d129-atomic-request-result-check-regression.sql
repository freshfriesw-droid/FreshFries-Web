BEGIN;
-- Synthetic receipts/rows only. Explicit negative order number, delivered status and normal-hours
-- timestamp prevent sequence consumption and creation/anomaly push notifications. Roll back everything.
DO $qa$
DECLARE u uuid:=gen_random_uuid();other_u uuid:=gen_random_uuid();cashier_u uuid:=gen_random_uuid();sid uuid:=gen_random_uuid();other_sid uuid:=gen_random_uuid();cashier_sid uuid:=gen_random_uuid();bid uuid;oid_test uuid:=gen_random_uuid();rid uuid:=gen_random_uuid();q_delivery uuid:=gen_random_uuid();q_reservation uuid:=gen_random_uuid();q_missing uuid:=gen_random_uuid();q_unavailable uuid:=gen_random_uuid();payload jsonb;res_delivery jsonb;res_reservation jsonb;v jsonb;claim jsonb;variant text;mode text;n int:=0;num bigint:=-7000000000000;changed jsonb;before_requests bigint;
BEGIN
 IF auth.uid() IS NOT NULL THEN RAISE EXCEPTION 'unbound QA required';END IF;
 SELECT id INTO STRICT bid FROM public.ff_branches WHERE code='cairo' AND ff_private.ff360_is_operating_branch(id);
 WHILE EXISTS(SELECT 1 FROM public.ff_orders WHERE order_number=num) LOOP num:=num-1;END LOOP;
 INSERT INTO auth.users(id,email) VALUES(u,'ff360-qa-'||u::text||'@example.invalid'),(other_u,'ff360-qa-'||other_u::text||'@example.invalid'),(cashier_u,'ff360-qa-'||cashier_u::text||'@example.invalid');
 INSERT INTO public.ff_profiles(user_id,display_name,role,active) VALUES(u,'QA isolated','customer_service',true),(other_u,'QA isolated','customer_service',true),(cashier_u,'QA isolated','cashier',true);
 INSERT INTO auth.sessions(id,user_id,created_at,updated_at,not_after) VALUES(sid,u,statement_timestamp()-interval '1 hour',statement_timestamp(),statement_timestamp()+interval '1 hour'),(other_sid,other_u,statement_timestamp()-interval '1 hour',statement_timestamp(),statement_timestamp()+interval '1 hour'),(cashier_sid,cashier_u,statement_timestamp()-interval '1 hour',statement_timestamp(),statement_timestamp()+interval '1 hour');
 payload:=jsonb_build_object('p_branch',bid,'p_items',jsonb_build_array(jsonb_build_object('name','QA isolated item','qty',1,'price',1)),'p_delivery_fee',0,'p_notes','QA isolated');
 changed:=payload||jsonb_build_object('p_notes','QA conflict');
 INSERT INTO public.ff_orders(id,order_number,branch_id,phone_snapshot,created_by,order_type,status,created_at,items_total,total,delivery_fee,business_date) VALUES(oid_test,num,bid,'000000000',u,'delivery','delivered','2026-12-05 09:00:00+00',1,1,0,public.ff_business_date('2026-12-05 09:00:00+00'));
 INSERT INTO public.ff49_reservations(id,branch_id,customer_name,customer_phone,pickup_at,items,status,created_by) VALUES(rid,bid,'QA isolated','000000000',statement_timestamp()+interval '1 hour',payload->'p_items','new',u);
 res_delivery:=jsonb_build_object('order_id',oid_test,'order_number',num);
 res_reservation:=jsonb_build_object('reservation_id',rid,'status','new');
 INSERT INTO public.ff70_atomic_requests(actor_id,request_id,payload_hash,result) VALUES(u,q_delivery,md5('delivery:'||payload::text),res_delivery),(u,q_reservation,md5('reservation:'||payload::text),res_reservation),(u,q_unavailable,md5('delivery:'||payload::text),jsonb_build_object('order_id',gen_random_uuid()));
 SELECT count(*) INTO before_requests FROM public.ff70_atomic_requests WHERE actor_id IN (u,other_u,cashier_u);
 IF EXISTS(SELECT 1 FROM public.ff_push_jobs WHERE order_id=oid_test) THEN RAISE EXCEPTION 'fixture generated push';END IF;
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',u,'role','authenticated','session_id',sid)::text,true);
 IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION 'invalid session fixture';END IF;
 IF public.ff27_submit(q_missing,'delivery_status',payload) IS DISTINCT FROM '{"state":"not_found"}'::jsonb THEN RAISE EXCEPTION 'missing result mismatch';END IF;
 IF public.ff27_submit(q_delivery,'delivery_status',payload) IS DISTINCT FROM jsonb_build_object('state','confirmed','result',res_delivery) THEN RAISE EXCEPTION 'delivery status mismatch';END IF;
 IF public.ff27_submit(q_reservation,'reservation_status',payload) IS DISTINCT FROM jsonb_build_object('state','confirmed','result',res_reservation) THEN RAISE EXCEPTION 'reservation status mismatch';END IF;
 IF public.ff27_submit(q_delivery,'delivery',payload) IS DISTINCT FROM res_delivery OR public.ff27_submit(q_reservation,'reservation',payload) IS DISTINCT FROM res_reservation THEN RAISE EXCEPTION 'legacy replay changed';END IF;
 IF public.ff27_submit(q_delivery,'delivery_status',changed) IS DISTINCT FROM '{"state":"conflict"}'::jsonb OR public.ff27_submit(q_delivery,'reservation_status',payload) IS DISTINCT FROM '{"state":"conflict"}'::jsonb THEN RAISE EXCEPTION 'content or kind conflict not detected';END IF;
 BEGIN PERFORM public.ff27_submit(q_unavailable,'delivery_status',payload);RAISE EXCEPTION 'missing source treated as safe';EXCEPTION WHEN object_not_in_prerequisite_state THEN NULL;END;
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',other_u,'role','authenticated','session_id',other_sid)::text,true);
 IF public.ff27_submit(q_delivery,'delivery_status',payload) IS DISTINCT FROM '{"state":"not_found"}'::jsonb THEN RAISE EXCEPTION 'other actor receipt exposed';END IF;
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',cashier_u,'role','authenticated','session_id',cashier_sid)::text,true);
 BEGIN PERFORM public.ff27_submit(q_missing,'delivery_status',payload);RAISE EXCEPTION 'cashier admitted';EXCEPTION WHEN insufficient_privilege THEN NULL;END;
 FOREACH variant IN ARRAY ARRAY['missing','malformed','forged','expired','cutoff','banned'] LOOP
  claim:=jsonb_build_object('sub',u,'role','authenticated');
  IF variant='malformed' THEN claim:=claim||jsonb_build_object('session_id','bad');
  ELSIF variant='forged' THEN claim:=claim||jsonb_build_object('session_id',gen_random_uuid());
  ELSIF variant IN ('expired','cutoff','banned') THEN claim:=claim||jsonb_build_object('session_id',sid);END IF;
  IF variant='expired' THEN UPDATE auth.sessions SET not_after=statement_timestamp()-interval '1 second' WHERE id=sid;END IF;
  IF variant='cutoff' THEN UPDATE auth.sessions SET not_after=statement_timestamp()+interval '1 hour' WHERE id=sid;INSERT INTO ff_private.step12_staff_session_cutoffs(user_id,not_before) VALUES(u,statement_timestamp());END IF;
  IF variant='banned' THEN DELETE FROM ff_private.step12_staff_session_cutoffs WHERE user_id=u;UPDATE auth.users SET banned_until=statement_timestamp()+interval '1 hour' WHERE id=u;END IF;
  PERFORM set_config('request.jwt.claims',claim::text,true);
  IF public.ff_step12_session_valid() IS DISTINCT FROM false THEN RAISE EXCEPTION 'invalid fixture %',variant;END IF;
  FOREACH mode IN ARRAY ARRAY['delivery_status','delivery'] LOOP
   BEGIN PERFORM public.ff27_submit(q_delivery,mode,payload);RAISE EXCEPTION 'invalid session accepted: %, %',variant,mode;EXCEPTION WHEN insufficient_privilege THEN n:=n+1;END;
  END LOOP;
 END LOOP;
 IF n<>12 OR (SELECT count(*) FROM public.ff70_atomic_requests WHERE actor_id IN (u,other_u,cashier_u))<>before_requests THEN RAISE EXCEPTION 'request status wrote data or denial count mismatch';END IF;
 IF (SELECT count(*) FROM public.ff_orders WHERE created_by=u)<>1 OR (SELECT count(*) FROM public.ff49_reservations WHERE created_by=u)<>1 THEN RAISE EXCEPTION 'status created duplicate source';END IF;
 PERFORM set_config('request.jwt.claims','{}',true);
END $qa$;
ROLLBACK;
