-- Synthetic check for ff360-f11-break-hours-candidate.sql. Everything is rolled back.
-- Run after the candidate, only on an isolated copy: it replaces the session check for its own transaction.
BEGIN;
CREATE OR REPLACE FUNCTION public.ff_step12_session_valid() RETURNS boolean LANGUAGE sql STABLE SET search_path TO '' AS 'SELECT true';
DO $qa$
DECLARE
 m uuid:=gen_random_uuid();u uuid:=gen_random_uuid();dr uuid:=gen_random_uuid();d2 uuid:=gen_random_uuid();b uuid;r jsonb;got text;n int;o uuid;
BEGIN
 SELECT id INTO STRICT b FROM public.ff_branches WHERE code='cairo';
 INSERT INTO auth.users(id,email) SELECT x,'ff360-qa-'||x||'@example.invalid' FROM unnest(ARRAY[m,u]) x;
 INSERT INTO public.ff_profiles(user_id,display_name,role,active) VALUES(m,'QA m','manager',true),(u,'QA d','driver',true);
 INSERT INTO public.ff_drivers(id,name,branch_id,active) VALUES(dr,'QA driver',b,true),(d2,'QA other',b,true);
 INSERT INTO public.ff38_driver_links(user_id,driver_id) VALUES(u,dr);
 -- Day 1: the account is stopped at 12:00 during a break that is never ended.
 -- Day 2: a whole shift. Day 3: a finished one-hour break. Day 4: a break left open by a stopped shift. Day 5: two shifts.
 INSERT INTO public.ff76_driver_work_sessions(driver_id,checked_in_at,checked_out_at) VALUES
  (dr,'2020-03-01 09:00+03','2020-03-01 12:00+03'),(dr,'2020-03-02 09:00+03','2020-03-02 17:00+03'),
  (dr,'2020-03-03 09:00+03','2020-03-03 17:00+03'),
  (d2,'2020-03-04 22:00+03','2020-03-05 11:00+03'),
  (d2,'2020-03-06 09:00+03','2020-03-06 12:00+03'),(d2,'2020-03-06 13:00+03','2020-03-06 16:00+03');
 INSERT INTO public.ff51_driver_breaks(driver_id,started_at,ended_at) VALUES
  (dr,'2020-03-01 11:00+03',NULL),(dr,'2020-03-03 12:00+03','2020-03-03 13:00+03'),
  (d2,'2020-03-05 01:00+03','2020-03-05 09:00+03'),(d2,'2020-03-06 11:30+03','2020-03-06 13:00+03');
 PERFORM set_config('request.jwt.claim.sub',m::text,true),set_config('request.jwt.claims',jsonb_build_object('sub',m,'role','authenticated')::text,true);
 r:=ff_private.a10_report_core('2020-03-01','2020-03-06',NULL,NULL,NULL,NULL,NULL,NULL);
 SELECT string_agg((x->>'report_day')||'='||(x->>'work_hours'),' ' ORDER BY x->>'report_day') INTO got FROM jsonb_array_elements(r->'attendance') x WHERE x->>'driver_name' LIKE 'QA %';
 -- 1: 3h less 1h. 2: full 8h. 3: 8h less 1h. 4: 22:00-02:00 less 01:00-02:00. 5: 08:00-11:00 less 08:00-09:00 (same shift, next day).
 -- 6: 3h less 30 minutes, then 3h.
 ASSERT got='2020-03-01=2.00 2020-03-02=8.00 2020-03-03=7.00 2020-03-04=3.00 2020-03-05=2.00 2020-03-06=5.50','hours: '||got;

 -- Arrival to handover: one order delivered after 5 minutes, one cancelled an hour after arrival.
 FOR n IN 1..2 LOOP
  INSERT INTO public.ff_orders(id,order_number,branch_id,created_by,created_at,business_date,status,items_total,delivery_fee,total,order_type)
   VALUES(gen_random_uuid(),9100000000+n,b,m,'2020-03-02 10:00+03','2020-03-02',CASE n WHEN 1 THEN 'delivered' ELSE 'cancelled' END,100,0,100,'delivery') RETURNING id INTO o;
  INSERT INTO public.ff38_delivery_tasks(order_id,driver_id,phase,cashier_stage,assigned_at,picked_up_at,arrived_at,delivered_at)
   VALUES(o,dr,CASE n WHEN 1 THEN 'delivered' ELSE 'arrived' END,'handed_over','2020-03-02 10:05+03','2020-03-02 10:10+03','2020-03-02 10:20+03',CASE n WHEN 1 THEN timestamptz '2020-03-02 10:25+03' ELSE '2020-03-02 11:20+03' END);
 END LOOP;
 r:=ff_private.a10_report_core('2020-03-02','2020-03-02',NULL,NULL,NULL,NULL,NULL,NULL);
 ASSERT (r#>>'{phase_times,handover_minutes}')::numeric=5,'handover: '||(r#>>'{phase_times,handover_minutes}');
 ASSERT (r#>>'{phase_times,travel_minutes}')::numeric=10 AND r#>>'{totals,cancelled}'='1','other times keep both orders';

 -- The driver starts a new shift and takes a break although the old one was never ended.
 INSERT INTO public.ff38_driver_presence(driver_id,state,checked_in_at,updated_at) VALUES(dr,'ready',clock_timestamp()-interval '1 hour',now())
  ON CONFLICT(driver_id) DO UPDATE SET state='ready',checked_in_at=excluded.checked_in_at,checked_out_at=NULL;
 PERFORM set_config('request.jwt.claim.sub',u::text,true),set_config('request.jwt.claims',jsonb_build_object('sub',u,'role','authenticated')::text,true);
 ASSERT public.ff51_driver_set_break(true)->>'state'='paused','start';
 SELECT count(*) INTO n FROM public.ff51_driver_breaks x JOIN public.ff38_driver_presence p USING(driver_id) WHERE driver_id=dr AND started_at='2020-03-01 11:00+03' AND ended_at=p.checked_in_at;
 ASSERT n=1,'leftover break ended at the start of this shift';
 SELECT count(*) INTO n FROM public.ff51_driver_breaks WHERE driver_id=dr AND ended_at IS NULL;ASSERT n=1,'one open break';
 BEGIN PERFORM public.ff51_driver_set_break(true);RAISE EXCEPTION 'second break accepted' USING ERRCODE='XX001';
 EXCEPTION WHEN raise_exception THEN NULL;END;
 ASSERT public.ff51_driver_set_break(false)->>'state'='ready','end';
 SELECT count(*) INTO n FROM public.ff51_driver_breaks WHERE driver_id=dr AND ended_at IS NULL;ASSERT n=0,'none open';
 SELECT count(*) INTO n FROM public.ff51_driver_breaks WHERE driver_id=dr AND ended_at='2020-03-03 13:00+03';ASSERT n=1,'finished break untouched';
 SELECT count(*) INTO n FROM public.ff51_driver_breaks WHERE driver_id=d2;ASSERT n=2,'other driver untouched';
 -- Ending the leftover did not change the recorded days.
 PERFORM set_config('request.jwt.claim.sub',m::text,true),set_config('request.jwt.claims',jsonb_build_object('sub',m,'role','authenticated')::text,true);
 r:=ff_private.a10_report_core('2020-03-01','2020-03-02',NULL,NULL,NULL,NULL,NULL,NULL);
 SELECT string_agg((x->>'report_day')||'='||(x->>'work_hours'),' ' ORDER BY x->>'report_day') INTO got FROM jsonb_array_elements(r->'attendance') x WHERE x->>'driver_name'='QA driver';
 ASSERT got='2020-03-01=2.00 2020-03-02=8.00','hours after: '||got;
 RAISE NOTICE 'F11 break hours: PASS';
END $qa$;
ROLLBACK;
