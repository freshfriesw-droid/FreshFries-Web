-- F6 D17/D24: rollback-only actual dispatch exclusion + isolated installed deadline trigger.
-- Reservation fixture inserted at safe time; order_type is changed only for negative dispatch.
-- No actual offers/tasks or external push are expected or permitted to survive.
BEGIN;
SET LOCAL lock_timeout='5s';
CREATE TEMP TABLE ff360_qa_deadline(order_id uuid,driver_id uuid,status text,offered_at timestamptz,expires_at timestamptz) ON COMMIT DROP;
CREATE TRIGGER qa_deadline BEFORE INSERT ON pg_temp.ff360_qa_deadline FOR EACH ROW EXECUTE FUNCTION public.ff60_offer_deadline();
DO $qa$
DECLARE br uuid; d1 uuid:='00000000-0000-4000-8000-00000000f621'; d2 uuid:='00000000-0000-4000-8000-00000000f622'; oid uuid:=gen_random_uuid(); sec numeric; stamp timestamptz:=now(); r jsonb; actual_count int;
BEGIN
 IF current_user<>'postgres' OR auth.uid() IS NOT NULL THEN RAISE EXCEPTION 'QA only';END IF;
 SELECT id INTO STRICT br FROM public.ff_branches WHERE code='cairo' AND active;
 IF EXISTS(SELECT 1 FROM public.ff_drivers WHERE id IN(d1,d2)) OR EXISTS(SELECT 1 FROM public.ff_orders WHERE order_number=9000000000000012) THEN RAISE EXCEPTION 'Fixture collision';END IF;
 IF EXISTS(SELECT 1 FROM public.ff_drivers d JOIN public.ff38_driver_presence p ON p.driver_id=d.id WHERE d.branch_id=br AND d.active AND p.state='ready' AND p.checked_in_at IS NOT NULL AND p.last_seen_at>now()-interval '90 seconds') THEN RAISE EXCEPTION 'Real ready drivers present; QA deferred';END IF;
 INSERT INTO public.ff_drivers(id,name,branch_id,status,active) VALUES(d1,'FF360 QA checked out courier',br,'ready',true),(d2,'FF360 QA deadline backup',br,'ready',true);
 INSERT INTO public.ff_orders(id,order_number,branch_id,phone_snapshot,order_type,created_at) VALUES(oid,9000000000000012,br,'QA','reservation','2026-01-01 12:00:00+03');
 IF (SELECT closed_hours_flag FROM public.ff_orders WHERE id=oid) IS DISTINCT FROM false THEN RAISE EXCEPTION 'Unsafe hours';END IF;
 INSERT INTO pg_temp.ff360_qa_deadline VALUES(oid,d1,'offered',stamp,NULL) RETURNING extract(epoch from expires_at-offered_at) INTO sec;
 IF sec<>600 THEN RAISE EXCEPTION 'No-backup deadline %',sec;END IF;
 INSERT INTO public.ff38_driver_presence(driver_id,state,checked_in_at,last_seen_at) VALUES(d2,'ready',stamp,stamp);
 INSERT INTO pg_temp.ff360_qa_deadline VALUES(oid,d1,'offered',stamp,NULL) RETURNING extract(epoch from expires_at-offered_at) INTO sec;
 IF sec<>180 THEN RAISE EXCEPTION 'Ready-backup deadline %',sec;END IF;
 UPDATE public.ff38_driver_presence SET checked_out_at=stamp WHERE driver_id=d2;
 INSERT INTO pg_temp.ff360_qa_deadline VALUES(oid,d1,'offered',stamp,NULL) RETURNING extract(epoch from expires_at-offered_at) INTO sec;
 IF sec<>600 THEN RAISE EXCEPTION 'Checked-out ready backup wrongly counted: %',sec;END IF;
 UPDATE public.ff38_driver_presence SET state='paused',checked_out_at=NULL WHERE driver_id=d2;
 INSERT INTO pg_temp.ff360_qa_deadline VALUES(oid,d1,'offered',stamp,NULL) RETURNING extract(epoch from expires_at-offered_at) INTO sec;
 IF sec<>600 THEN RAISE EXCEPTION 'Paused backup counted: %',sec;END IF;
 INSERT INTO public.ff38_driver_presence(driver_id,state,checked_in_at,checked_out_at,last_seen_at) VALUES(d1,'ready',stamp,stamp,stamp);
 UPDATE public.ff_orders SET order_type='delivery' WHERE id=oid;
 r:=public.ff38__offer_next(oid,d1);
 IF r IS DISTINCT FROM '{"state":"queued","reason":"no_eligible_driver"}'::jsonb THEN RAISE EXCEPTION 'Checked-out courier not excluded at selection: %',r;END IF;
 IF EXISTS(SELECT 1 FROM public.ff38_dispatch_offers WHERE order_id=oid) OR EXISTS(SELECT 1 FROM public.ff38_delivery_tasks WHERE order_id=oid) OR EXISTS(SELECT 1 FROM public.ff_push_jobs WHERE order_id=oid) THEN RAISE EXCEPTION 'Negative path created side effect';END IF;
END $qa$;
ROLLBACK;
-- Scoped PASS is not real dispatch, concurrency or notification acceptance.
