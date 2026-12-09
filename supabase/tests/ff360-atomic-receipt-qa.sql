BEGIN;
CREATE FUNCTION ff_private.qa_corrupt_reservation() RETURNS trigger LANGUAGE plpgsql AS $fn$
BEGIN IF current_setting('ff360.qa_corrupt',true)='yes' THEN NEW.items:=jsonb_build_array(jsonb_build_object('name','bad fixture','qty',1,'price',1));END IF;RETURN NEW;END $fn$;
CREATE TRIGGER qa_corrupt BEFORE INSERT ON public.ff49_reservations FOR EACH ROW EXECUTE FUNCTION ff_private.qa_corrupt_reservation();
CREATE FUNCTION ff_private.qa_corrupt_event() RETURNS trigger LANGUAGE plpgsql AS $fn$
BEGIN IF current_setting('ff360.qa_event',true)='yes' THEN NEW.actor_id:=gen_random_uuid();END IF;RETURN NEW;END $fn$;
CREATE TRIGGER qa_event BEFORE INSERT ON public.ff49_reservation_events FOR EACH ROW EXECUTE FUNCTION ff_private.qa_corrupt_event();
DO $qa$
DECLARE a uuid:=gen_random_uuid();s uuid:=gen_random_uuid();b uuid:=gen_random_uuid();b2 uuid:=gen_random_uuid();q uuid:=gen_random_uuid();q2 uuid:=gen_random_uuid();missing_q uuid:=gen_random_uuid();d_q uuid:=gen_random_uuid();d uuid:=gen_random_uuid();r jsonb;payload jsonb;explicit_payload jsonb;rid uuid;rid2 uuid;prior jsonb;bad text;
BEGIN
 INSERT INTO auth.users(id) VALUES(a);INSERT INTO auth.sessions VALUES(s,a,now(),now()+interval '1 hour');
 INSERT INTO public.ff_profiles VALUES(a,'customer_service',true);INSERT INTO public.ff38_role_permission_defaults VALUES('customer_service','create_order',true);INSERT INTO public.ff_branches VALUES(b,true),(b2,true);
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',a,'session_id',s,'role','authenticated')::text,true);
 payload:=jsonb_build_object('p_branch',b,'p_customer_name',' QA fixture ','p_phone',' 000000000 ','p_pickup',null,'p_notes','QA note','p_items',jsonb_build_array(jsonb_build_object('name','QA synthetic','qty',2,'price',100,'item_notes','QA detail')));
 r:=public.ff27_submit(q,'reservation',payload);rid:=(r->>'reservation_id')::uuid;
 IF public.ff27_submit(q,'reservation',payload) IS DISTINCT FROM r OR public.ff27_submit(q,'reservation_status',payload) IS DISTINCT FROM jsonb_build_object('state','confirmed','result',r) THEN RAISE EXCEPTION 'valid replay failed';END IF;
 IF NOT EXISTS(SELECT FROM public.ff49_reservations WHERE id=rid AND pickup_unspecified AND pickup_at=now() AND customer_name='QA fixture' AND customer_phone='000000000' AND items=payload->'p_items') THEN RAISE EXCEPTION 'unspecified pickup mismatch';END IF;
 explicit_payload:=jsonb_set(payload,'{p_pickup}',to_jsonb(now()+interval '1 hour'));
 r:=public.ff27_submit(q2,'reservation',explicit_payload);rid2:=(r->>'reservation_id')::uuid;
 IF NOT EXISTS(SELECT FROM public.ff49_reservations WHERE id=rid2 AND NOT pickup_unspecified AND pickup_at=now()+interval '1 hour') THEN RAISE EXCEPTION 'explicit pickup mismatch';END IF;
 FOREACH bad IN ARRAY ARRAY['items','event'] LOOP
  IF bad='items' THEN PERFORM set_config('ff360.qa_corrupt','yes',true);ELSE PERFORM set_config('ff360.qa_event','yes',true);END IF;
  BEGIN PERFORM public.ff27_submit(gen_random_uuid(),'reservation',payload);RAISE EXCEPTION 'corrupt reservation accepted %',bad;EXCEPTION WHEN invalid_parameter_value THEN NULL;END;
  PERFORM set_config('ff360.qa_corrupt','no',true);PERFORM set_config('ff360.qa_event','no',true);
 END LOOP;
 IF (SELECT count(*) FROM public.ff49_reservations)<>2 OR (SELECT count(*) FROM public.ff49_reservation_events)<>2 OR (SELECT count(*) FROM public.ff70_atomic_requests)<>2 THEN RAISE EXCEPTION 'failed save did not roll back';END IF;
 INSERT INTO public.ff70_atomic_requests VALUES(a,missing_q,md5('reservation:'||payload::text),jsonb_build_object('reservation_id',gen_random_uuid(),'status','new'));
 BEGIN PERFORM public.ff27_submit(missing_q,'reservation',payload);RAISE EXCEPTION 'missing reservation acknowledged';EXCEPTION WHEN object_not_in_prerequisite_state THEN NULL;END;
 UPDATE public.ff49_reservations SET branch_id=b2 WHERE id=rid;
 BEGIN PERFORM public.ff27_submit(q,'reservation',payload);RAISE EXCEPTION 'changed branch acknowledged';EXCEPTION WHEN object_not_in_prerequisite_state THEN NULL;END;
 UPDATE public.ff49_reservations SET branch_id=b,created_by=gen_random_uuid() WHERE id=rid;
 BEGIN PERFORM public.ff27_submit(q,'reservation',payload);RAISE EXCEPTION 'changed owner acknowledged';EXCEPTION WHEN object_not_in_prerequisite_state THEN NULL;END;
 UPDATE public.ff49_reservations SET created_by=a WHERE id=rid;
 INSERT INTO public.ff_orders(id,branch_id,created_by,order_type) VALUES(d,b,a,'delivery');
 prior:=jsonb_build_object('order_id',d,'order_number',123);
 INSERT INTO public.ff70_atomic_requests VALUES(a,d_q,md5('delivery:'||payload::text),prior);
 IF public.ff27_submit(d_q,'delivery',payload) IS DISTINCT FROM prior THEN RAISE EXCEPTION 'delivery replay regression';END IF;
 UPDATE public.ff_orders SET branch_id=b2 WHERE id=d;
 BEGIN PERFORM public.ff27_submit(d_q,'delivery',payload);RAISE EXCEPTION 'moved delivery acknowledged';EXCEPTION WHEN object_not_in_prerequisite_state THEN NULL;END;
 UPDATE public.ff_orders SET branch_id=b WHERE id=d;
 INSERT INTO public.ff38_staff_permission_overrides VALUES(a,'create_order',false);
 BEGIN PERFORM public.ff27_submit(q,'reservation',payload);RAISE EXCEPTION 'revoked permission acknowledged';EXCEPTION WHEN insufficient_privilege THEN NULL;END;
 DELETE FROM public.ff38_staff_permission_overrides WHERE user_id=a;
 UPDATE auth.sessions SET not_after=now()-interval '1 second' WHERE id=s;
 BEGIN PERFORM public.ff27_submit(q,'reservation',payload);RAISE EXCEPTION 'expired session acknowledged';EXCEPTION WHEN insufficient_privilege THEN NULL;END;
 IF (SELECT count(*) FROM public.ff49_reservations)<>2 OR (SELECT count(*) FROM public.ff49_reservation_events)<>2 OR (SELECT count(*) FROM public.ff70_atomic_requests)<>4 THEN RAISE EXCEPTION 'replay unexpectedly mutated';END IF;
 RAISE NOTICE 'PASS exact reservation persistence, unspecified/explicit pickup, rollback on item/event corruption, scope-safe delivery/reservation replay and revoked permission/session denial';
END $qa$;
ROLLBACK;
