BEGIN;
DO $qa$
DECLARE u uuid:=gen_random_uuid();sid uuid:=gen_random_uuid();c uuid:=gen_random_uuid();csid uuid:=gen_random_uuid();bid uuid;oid uuid:=gen_random_uuid();did uuid:=gen_random_uuid();chid uuid;claim jsonb;variant text;n int:=0;num bigint:=8000000000000000000+(random()*1000000000)::bigint;newitems jsonb:='[{"name":"QA isolated item","qty":2,"price":100,"item_notes":"QA retained note"}]'::jsonb;actor_id uuid;sess uuid;
BEGIN
 IF auth.uid() IS NOT NULL THEN RAISE EXCEPTION 'unbound QA required';END IF;
 SELECT id INTO STRICT bid FROM public.ff_branches WHERE code='cairo' AND ff_private.ff360_is_operating_branch(id);
 INSERT INTO auth.users(id,email) VALUES(u,'ff360-qa-'||u::text||'@example.invalid'),(c,'ff360-qa-'||c::text||'@example.invalid');
 INSERT INTO public.ff_profiles(user_id,display_name,role,active) VALUES(u,'QA isolated','customer_service',true),(c,'QA isolated','cashier',true);
 INSERT INTO public.ff_user_branches(user_id,branch_id) VALUES(c,bid);
 INSERT INTO auth.sessions(id,user_id,created_at,updated_at,not_after) VALUES(sid,u,statement_timestamp()-interval '1 hour',statement_timestamp(),statement_timestamp()+interval '1 hour'),(csid,c,statement_timestamp()-interval '1 hour',statement_timestamp(),statement_timestamp()+interval '1 hour');
 INSERT INTO public.ff_drivers(id,name,branch_id,active) VALUES(did,'QA isolated',bid,true);
 INSERT INTO public.ff38_driver_presence(driver_id,state,checked_in_at,last_seen_at) VALUES(did,'busy',now(),now()) ON CONFLICT(driver_id) DO UPDATE SET state=excluded.state,checked_in_at=excluded.checked_in_at,last_seen_at=excluded.last_seen_at,checked_out_at=NULL;
 INSERT INTO public.ff_orders(id,order_number,branch_id,phone_snapshot,area_snapshot,created_by,created_at,business_date,driver_id,status,items_total,total) VALUES(oid,num,bid,'000000000','QA isolated',u,(((statement_timestamp() AT TIME ZONE 'Asia/Aden')::date+time '10:00') AT TIME ZONE 'Asia/Aden'),(statement_timestamp() AT TIME ZONE 'Asia/Aden')::date,did,'sent',100,100);
 INSERT INTO public.ff_order_items(order_id,item_name,quantity,unit_price,line_total,item_notes) VALUES(oid,'QA isolated item',1,100,100,'QA original note');
 INSERT INTO public.ff38_delivery_tasks(order_id,driver_id) VALUES(oid,did);
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',c,'role','authenticated','session_id',csid)::text,true);
 SET LOCAL ROLE authenticated;
 IF public.ff49_cashier_receive(oid)->>'received' IS DISTINCT FROM 'true' THEN RAISE EXCEPTION 'receipt failed';END IF;
 IF public.ff49_cashier_invoice(oid,'QA isolated')->>'stage' IS DISTINCT FROM 'printed' THEN RAISE EXCEPTION 'printed failed';END IF;
 RESET ROLE;
 FOREACH actor_id IN ARRAY ARRAY[u,c] LOOP
 sess:=CASE WHEN actor_id=u THEN sid ELSE csid END;
 FOREACH variant IN ARRAY ARRAY['missing','malformed','forged','expired','cutoff','banned'] LOOP
  claim:=jsonb_build_object('sub',actor_id,'role','authenticated');
  IF variant='malformed' THEN claim:=claim||jsonb_build_object('session_id','bad');
  ELSIF variant='forged' THEN claim:=claim||jsonb_build_object('session_id',gen_random_uuid());
  ELSIF variant IN ('expired','cutoff','banned') THEN claim:=claim||jsonb_build_object('session_id',sess);END IF;
  IF variant='expired' THEN UPDATE auth.sessions SET not_after=statement_timestamp()-interval '1 second' WHERE id=sess;END IF;
  IF variant='cutoff' THEN UPDATE auth.sessions SET not_after=statement_timestamp()+interval '1 hour' WHERE id=sess;INSERT INTO ff_private.step12_staff_session_cutoffs(user_id,not_before) VALUES(actor_id,statement_timestamp());END IF;
  IF variant='banned' THEN DELETE FROM ff_private.step12_staff_session_cutoffs WHERE user_id=actor_id;UPDATE auth.users SET banned_until=statement_timestamp()+interval '1 hour' WHERE id=actor_id;END IF;
  PERFORM set_config('request.jwt.claims',claim::text,true);
  IF public.ff_step12_session_valid() IS DISTINCT FROM false THEN RAISE EXCEPTION 'invalid fixture %',variant;END IF;
  SET LOCAL ROLE authenticated;
  IF actor_id=u THEN
   BEGIN PERFORM public.ff50_change_request(oid,newitems,'QA isolated change');RAISE EXCEPTION 'request accepted invalid session';EXCEPTION WHEN insufficient_privilege THEN n:=n+1;END;
   BEGIN PERFORM public.ff50_change_service_confirm(oid);RAISE EXCEPTION 'service confirmation accepted invalid session';EXCEPTION WHEN insufficient_privilege THEN n:=n+1;END;
  ELSE
   BEGIN PERFORM public.ff50_change_cashier_decide(oid,true,'QA isolated');RAISE EXCEPTION 'cashier decision accepted invalid session';EXCEPTION WHEN insufficient_privilege THEN n:=n+1;END;
   BEGIN PERFORM public.ff50_change_cashier_confirm_pos(oid,'QA isolated');RAISE EXCEPTION 'POS confirmation accepted invalid session';EXCEPTION WHEN insufficient_privilege THEN n:=n+1;END;
  END IF;
  RESET ROLE;
 END LOOP;
 UPDATE auth.users SET banned_until=NULL WHERE id=actor_id;
 END LOOP;
 IF n<>24 OR EXISTS(SELECT 1 FROM public.ff50_order_changes WHERE order_id=oid) OR (SELECT items_total FROM public.ff_orders WHERE id=oid)<>100 THEN RAISE EXCEPTION 'denial mutation mismatch';END IF;
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',u,'role','authenticated','session_id',sid)::text,true);
 SET LOCAL ROLE authenticated;
 chid:=(public.ff50_change_request(oid,newitems,'QA isolated change')->>'change_id')::uuid;
 RESET ROLE;
 IF chid IS NULL OR (SELECT status FROM public.ff50_order_changes WHERE id=chid)<>'requested' THEN RAISE EXCEPTION 'request failed';END IF;
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',c,'role','authenticated','session_id',csid)::text,true);
 SET LOCAL ROLE authenticated;
 IF public.ff50_change_cashier_decide(chid,true,'QA isolated')->>'status' IS DISTINCT FROM 'approved' THEN RAISE EXCEPTION 'approval failed';END IF;
 RESET ROLE;
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',u,'role','authenticated','session_id',sid)::text,true);
 SET LOCAL ROLE authenticated;
 IF public.ff50_change_service_confirm(chid)->>'status' IS DISTINCT FROM 'service_confirmed' THEN RAISE EXCEPTION 'service confirm failed';END IF;
 RESET ROLE;
 IF (SELECT items_total FROM public.ff_orders WHERE id=oid)<>100 THEN RAISE EXCEPTION 'early item mutation';END IF;
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',c,'role','authenticated','session_id',csid)::text,true);
 SET LOCAL ROLE authenticated;
 IF public.ff50_change_cashier_confirm_pos(chid,'QA isolated changed')->>'status' IS DISTINCT FROM 'completed' THEN RAISE EXCEPTION 'final confirmation failed';END IF;
 RESET ROLE;
 IF (SELECT items_total FROM public.ff_orders WHERE id=oid)<>200 OR (SELECT count(*) FROM public.ff_order_items WHERE order_id=oid AND quantity=2 AND item_notes='QA retained note' AND line_total=200)<>1 OR (SELECT count(*) FROM public.ff50_order_change_events WHERE change_id=chid)<>4 OR (SELECT invoice_ref FROM public.ff49_cashier_receipts WHERE order_id=oid)<>'QA isolated changed' THEN RAISE EXCEPTION 'final item or audit mismatch';END IF;
 PERFORM set_config('request.jwt.claims','{}',true);
END $qa$;
ROLLBACK;
