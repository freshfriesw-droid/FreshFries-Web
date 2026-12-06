BEGIN;
DO $qa$
DECLARE u uuid:=gen_random_uuid();sid uuid:=gen_random_uuid();bid uuid;other_bid uuid;did uuid:=gen_random_uuid();o1 uuid:=gen_random_uuid();o2 uuid:=gen_random_uuid();o3 uuid:=gen_random_uuid();o4 uuid:=gen_random_uuid();day date:=public.ff_business_date(now())-2;created timestamptz;num bigint:=8000000000000000000+(random()*1000000000)::bigint;v jsonb;w jsonb;
BEGIN
 IF auth.uid() IS NOT NULL THEN RAISE EXCEPTION 'unbound QA required';END IF;
 SELECT id INTO STRICT bid FROM public.ff_branches WHERE code='cairo' AND ff_private.ff360_is_operating_branch(id);
 SELECT id INTO STRICT other_bid FROM public.ff_branches WHERE code='khamseen' AND ff_private.ff360_is_operating_branch(id);
 created:=(day+time '10:00') AT TIME ZONE 'Asia/Aden';
 INSERT INTO auth.users(id,email) VALUES(u,'ff360-qa-'||u::text||'@example.invalid');
 INSERT INTO public.ff_profiles(user_id,display_name,role,active) VALUES(u,'QA isolated','customer_service',true);
 INSERT INTO auth.sessions(id,user_id,created_at,updated_at,not_after) VALUES(sid,u,now()-interval '1 hour',now(),now()+interval '1 hour');
 INSERT INTO public.ff_drivers(id,name,branch_id,active) VALUES(did,'QA isolated',bid,true);
 INSERT INTO public.ff38_driver_presence(driver_id,state,checked_in_at,last_seen_at) VALUES(did,'busy',now(),now()) ON CONFLICT(driver_id) DO UPDATE SET state=excluded.state,checked_in_at=excluded.checked_in_at,last_seen_at=excluded.last_seen_at,checked_out_at=NULL;
 INSERT INTO public.ff_orders(id,order_number,branch_id,phone_snapshot,area_snapshot,created_by,created_at,business_date,driver_id,status,items_total,total,delivered_at)
 VALUES(o1,num,bid,'000000000','QA isolated',u,created,day,NULL,'pending',100,100,NULL),
 (o2,num+1,bid,'000000000','QA isolated',u,created,day,did,'sent',100,100,NULL),
 (o3,num+2,bid,'000000000','QA isolated',u,created,day,did,'delivered',100,100,created+interval '40 minutes'),
 (o4,num+3,other_bid,'000000000','QA isolated',u,created,day,NULL,'pending',100,100,NULL);
 INSERT INTO public.ff38_delivery_tasks(order_id,driver_id,phase,cashier_stage,assigned_at,picked_up_at,arrived_at,delivered_at)
 VALUES(o3,did,'delivered','handed_over',created+interval '10 minutes',created+interval '20 minutes',created+interval '35 minutes',created+interval '40 minutes');
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',u,'role','authenticated','session_id',sid)::text,true);
 SET LOCAL ROLE authenticated;
 v:=public.ff_a10_reporting_center(day,day,bid,NULL,NULL,NULL,NULL,NULL);
 w:=public.ff40_operations_report(day,day,bid);
 IF v#>>'{totals,orders}' IS DISTINCT FROM '3' OR v#>>'{totals,pending}' IS DISTINCT FROM '2' OR v#>>'{totals,awaiting_assignment}' IS DISTINCT FROM '1' OR (v#>>'{totals,avg_delivery_minutes}')::numeric IS DISTINCT FROM 40 OR (v#>>'{totals,avg_assignment_to_delivery_minutes}')::numeric IS DISTINCT FROM 30 THEN RAISE EXCEPTION 'core metric mismatch: %',v->'totals';END IF;
 IF w#>>'{totals,orders}' IS DISTINCT FROM '3' OR w#>>'{totals,awaiting_assignment}' IS DISTINCT FROM '1' OR w#>>'{totals,in_progress}' IS DISTINCT FROM '1' OR (w#>>'{totals,avg_delivery_minutes}')::numeric IS DISTINCT FROM 30 OR w#>>'{totals,delivered_order_value}' IS NOT NULL OR w#>>'{totals,delivered_delivery_fees}' IS NOT NULL THEN RAISE EXCEPTION 'legacy metric or financial visibility mismatch: %',w->'totals';END IF;
 w:=public.ff40_operations_report(day,day,other_bid);
 IF w#>>'{totals,orders}' IS DISTINCT FROM '1' OR w#>>'{totals,awaiting_assignment}' IS DISTINCT FROM '1' OR w#>>'{totals,in_progress}' IS DISTINCT FROM '0' OR w#>>'{totals,avg_delivery_minutes}' IS NOT NULL THEN RAISE EXCEPTION 'branch or no-sample mismatch';END IF;
 v:=public.ff_a10_reporting_center(day,day,bid,NULL,NULL,NULL,NULL,'pending');
 IF v#>>'{totals,orders}' IS DISTINCT FROM '2' OR v#>>'{totals,awaiting_assignment}' IS DISTINCT FROM '1' OR v#>>'{totals,avg_assignment_to_delivery_minutes}' IS NOT NULL THEN RAISE EXCEPTION 'filter mismatch';END IF;
 RESET ROLE;
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',u,'role','authenticated')::text,true);
 SET LOCAL ROLE authenticated;
 BEGIN PERFORM public.ff40_operations_report(day,day,bid);RAISE EXCEPTION 'invalid session report accepted';EXCEPTION WHEN insufficient_privilege THEN NULL;END;
 RESET ROLE;
 PERFORM set_config('request.jwt.claims','{}',true);
END $qa$;
ROLLBACK;
