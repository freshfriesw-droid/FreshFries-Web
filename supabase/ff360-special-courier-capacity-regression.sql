-- F6 QA28: scoped rollback-only test of the installed special-courier cap.
-- Synthetic reservation-type orders and initially expired dispatch rows deliberately avoid
-- push-order-created, push-offer and closed-hours notice paths. Never simulate real staff.
BEGIN;
SET LOCAL lock_timeout='5s';
DO $qa$
DECLARE driver uuid:='00000000-0000-4000-8000-00000000f601'; br uuid; other_br uuid; order_ids uuid[]:=ARRAY[]::uuid[]; offer_ids uuid[]:=ARRAY[]::uuid[]; oid uuid; fid uuid; j int; denied int:=0; prior_digest text;
BEGIN
 IF current_user<>'postgres' OR auth.uid() IS NOT NULL THEN RAISE EXCEPTION 'Administrative QA only';END IF;
 IF md5(pg_get_functiondef('ff_private.guard_special_courier_capacity()'::regprocedure))<>'c26600c82b37d81bdee3ffce998dc90a' OR md5(pg_get_functiondef('ff_private.special_courier_load(uuid,uuid)'::regprocedure))<>'209e78b352babf1093059a55aa9b2da8' THEN RAISE EXCEPTION 'Capacity contract changed; review fixture';END IF;
 SELECT id INTO STRICT br FROM public.ff_branches WHERE code='cairo' AND active;
 SELECT id INTO STRICT other_br FROM public.ff_branches WHERE code='sam_mall' AND active;
 IF EXISTS(SELECT 1 FROM public.ff_drivers WHERE id=driver) OR EXISTS(SELECT 1 FROM public.ff_orders WHERE order_number BETWEEN 9000000000000001 AND 9000000000000007) THEN RAISE EXCEPTION 'QA identity collision';END IF;
 SELECT md5(coalesce(jsonb_agg(to_jsonb(c) ORDER BY driver_id)::text,'[]')) INTO prior_digest FROM ff_private.special_courier_capacity c;
 INSERT INTO public.ff_drivers(id,name,branch_id,status,active) VALUES(driver,'FF360 QA synthetic courier',br,'ready',true);
 INSERT INTO ff_private.special_courier_capacity(driver_id,capacity,revision) VALUES(driver,5,0);
 FOR j IN 1..7 LOOP
  oid:=gen_random_uuid();fid:=gen_random_uuid();order_ids:=array_append(order_ids,oid);offer_ids:=array_append(offer_ids,fid);
  INSERT INTO public.ff_orders(id,order_number,branch_id,phone_snapshot,order_type,created_at)
   VALUES(oid,9000000000000000+j,CASE WHEN j=7 THEN other_br ELSE br END,'QA', 'reservation','2026-01-01 12:00:00+03'::timestamptz);
  IF (SELECT closed_hours_flag FROM public.ff_orders WHERE id=oid) IS DISTINCT FROM false THEN RAISE EXCEPTION 'Fixture outside safe hours';END IF;
  INSERT INTO public.ff38_dispatch_offers(id,order_id,driver_id,status,offered_at,expires_at)
   VALUES(fid,oid,driver,'expired',now()-interval '1 hour',now()-interval '1 minute');
 END LOOP;
 FOR j IN 1..5 LOOP
  UPDATE public.ff38_dispatch_offers SET status='offered',expires_at=now()+interval '10 minutes' WHERE id=offer_ids[j];
  IF ff_private.special_courier_load(driver)<>j THEN RAISE EXCEPTION 'Reserved load mismatch at %',j;END IF;
 END LOOP;
 BEGIN UPDATE public.ff38_dispatch_offers SET status='offered',expires_at=now()+interval '10 minutes' WHERE id=offer_ids[6];
  RAISE EXCEPTION 'Sixth reservation allowed';EXCEPTION WHEN raise_exception THEN IF SQLERRM NOT LIKE 'اكتمل سقف الموصل الخاص (%)%' THEN RAISE;END IF;denied:=denied+1;END;
 PERFORM set_config('ff_luxe.special_override_reason','QA unbound override',true);
 PERFORM set_config('ff_luxe.special_override_driver',driver::text,true);
 BEGIN UPDATE public.ff38_dispatch_offers SET status='offered',expires_at=now()+interval '10 minutes' WHERE id=offer_ids[6];
  RAISE EXCEPTION 'Unbound override accepted';EXCEPTION WHEN raise_exception THEN IF SQLERRM NOT LIKE 'اكتمل سقف الموصل الخاص (%)%' THEN RAISE;END IF;denied:=denied+1;END;
 PERFORM set_config('ff_luxe.special_override_reason','',true);PERFORM set_config('ff_luxe.special_override_driver','',true);
 BEGIN PERFORM public.ff_set_special_courier_capacity(driver,6);RAISE EXCEPTION 'Unbound capacity change accepted';EXCEPTION WHEN insufficient_privilege THEN IF SQLERRM<>'تعديل السقف للمدير العام' THEN RAISE;END IF;denied:=denied+1;END;
 UPDATE public.ff38_dispatch_offers SET status='expired',expires_at=now()-interval '1 second' WHERE id=offer_ids[1];
 IF ff_private.special_courier_load(driver)<>4 THEN RAISE EXCEPTION 'Expiry did not release capacity';END IF;
 BEGIN UPDATE public.ff38_dispatch_offers SET status='offered',expires_at=now()+interval '10 minutes' WHERE id=offer_ids[7];
  RAISE EXCEPTION 'Cross-branch reservation accepted';EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'الموصل الخاص خارج الفرع أو غير نشط' THEN RAISE;END IF;denied:=denied+1;END;
 UPDATE public.ff38_dispatch_offers SET status='offered',expires_at=now()+interval '10 minutes' WHERE id=offer_ids[6];
 IF ff_private.special_courier_load(driver)<>5 OR denied<>4 OR (SELECT capacity FROM ff_private.special_courier_capacity WHERE driver_id=driver)<>5 THEN RAISE EXCEPTION 'Capacity/release verification failed';END IF;
 IF EXISTS(SELECT 1 FROM public.ff_push_jobs WHERE order_id=ANY(order_ids)) THEN RAISE EXCEPTION 'Unexpected push fixture';END IF;
 IF (SELECT md5(coalesce(jsonb_agg(to_jsonb(c) ORDER BY driver_id)::text,'[]')) FROM ff_private.special_courier_capacity c WHERE driver_id<>driver) IS DISTINCT FROM prior_digest THEN RAISE EXCEPTION 'Real capacity changed';END IF;
 RAISE NOTICE 'PASS QA28 scoped: reservations 5/5, four denials, expiry/reuse, no push jobs, real capacity unchanged';
END $qa$;
ROLLBACK;
-- No real driver session, actual delivery task, positive manager override or concurrent acceptance tested.
