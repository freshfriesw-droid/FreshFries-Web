-- All changes in this disposable database are rolled back.
BEGIN;
DO $qa$
DECLARE m uuid:=gen_random_uuid(); c uuid:=gen_random_uuid(); s uuid:=gen_random_uuid(); sm uuid:=gen_random_uuid(); sc uuid:=gen_random_uuid(); ss uuid:=gen_random_uuid(); exp uuid:=gen_random_uuid(); b uuid:=gen_random_uuid(); b2 uuid:=gen_random_uuid(); d uuid:=gen_random_uuid(); o uuid:=gen_random_uuid(); cmd text; r jsonb; blocked int:=0;
BEGIN
 INSERT INTO auth.users(id,email) VALUES(m,'qa-dispatch-m@example.invalid'),(c,'qa-dispatch-c@example.invalid'),(s,'qa-dispatch-s@example.invalid');
 INSERT INTO auth.sessions(id,user_id,created_at,not_after) VALUES(sm,m,now(),now()+interval '1 hour'),(sc,c,now(),now()+interval '1 hour'),(ss,s,now(),now()+interval '1 hour'),(exp,m,now()-interval '2 hours',now()-interval '1 hour');
 INSERT INTO public.ff_profiles(user_id,role,active,display_name) VALUES(m,'manager',true,'QA Manager'),(c,'customer_service',true,'QA Service'),(s,'supervisor',true,'QA Supervisor');
 INSERT INTO public.ff_branches(id,active,name,code) VALUES(b,true,'QA Dispatch A','qa-da'),(b2,true,'QA Dispatch B','qa-db');
 INSERT INTO public.ff_user_branches(user_id,branch_id) VALUES(s,b2);
 INSERT INTO public.ff38_staff_permission_overrides(user_id,permission_key,allowed) VALUES(c,'assign_driver',true);
 INSERT INTO public.ff_drivers(id,branch_id,active,name,status,sort_order) VALUES(d,b,true,'QA Driver','active',1);
 INSERT INTO ff_private.special_courier_capacity(driver_id,capacity) VALUES(d,5);
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',m,'session_id',exp,'role','authenticated')::text,true);
 FOREACH cmd IN ARRAY ARRAY['select public.ff38_sweep_offers()','select public.ff60_manual_reoffer(null,null,null)','select public.ff60_read_policy()','select public.ff60_set_policy(180,600)','select public.ff_set_special_courier_capacity(null,5)','select public.ff_special_courier_status(null)'] LOOP
  BEGIN EXECUTE cmd; RAISE EXCEPTION 'expired session accepted' USING ERRCODE='XX000'; EXCEPTION WHEN insufficient_privilege THEN IF SQLERRM IS DISTINCT FROM 'جلسة غير صالحة' THEN RAISE; END IF; blocked:=blocked+1; END;
 END LOOP;
 IF blocked<>6 THEN RAISE EXCEPTION 'session coverage mismatch'; END IF;
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',m,'session_id',sm,'role','authenticated')::text,true);
 IF public.ff38_sweep_offers()->>'processed' IS DISTINCT FROM '0' THEN RAISE EXCEPTION 'empty queue failed'; END IF;
 IF public.ff60_read_policy()->>'fast_seconds' IS DISTINCT FROM '180' THEN RAISE EXCEPTION 'read policy failed'; END IF;
 r:=public.ff60_set_policy(200,650);
 IF r->>'fast_seconds' IS DISTINCT FROM '200' OR (SELECT fast_seconds FROM public.ff60_offer_policy WHERE singleton=1)<>200 THEN RAISE EXCEPTION 'policy persistence failed'; END IF;
 r:=public.ff_set_special_courier_capacity(d,4);
 IF r->>'capacity' IS DISTINCT FROM '4' OR r->>'active' IS DISTINCT FROM '0' OR (SELECT capacity FROM ff_private.special_courier_capacity WHERE driver_id=d)<>4 THEN RAISE EXCEPTION 'capacity persistence failed'; END IF;
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',s,'session_id',ss,'role','authenticated')::text,true);
 BEGIN PERFORM public.ff_special_courier_status(d); RAISE EXCEPTION 'cross-branch status accepted' USING ERRCODE='XX000'; EXCEPTION WHEN insufficient_privilege THEN NULL; END;
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',c,'session_id',sc,'role','authenticated')::text,true);
 BEGIN PERFORM public.ff60_set_policy(180,600); RAISE EXCEPTION 'service policy mutation accepted' USING ERRCODE='XX000'; EXCEPTION WHEN insufficient_privilege THEN NULL; END;
 BEGIN PERFORM public.ff_set_special_courier_capacity(d,5); RAISE EXCEPTION 'service capacity mutation accepted' USING ERRCODE='XX000'; EXCEPTION WHEN insufficient_privilege THEN NULL; END;
 INSERT INTO public.ff_orders(id,branch_id,created_by,order_type,status) VALUES(o,b,c,'delivery','new');
 INSERT INTO public.ff38_dispatch_offers(order_id,driver_id,status,expires_at) VALUES(o,d,'rejected',now()-interval '1 minute');
 INSERT INTO public.ff38_driver_presence(driver_id,state,checked_in_at,checked_out_at,last_seen_at) VALUES(d,'ready',now()-interval '1 hour',now(),now());
 BEGIN PERFORM public.ff60_manual_reoffer(o,d,'QA reoffer'); RAISE EXCEPTION 'checked-out driver accepted' USING ERRCODE='XX000'; EXCEPTION WHEN raise_exception THEN IF SQLERRM IS DISTINCT FROM 'الموصل ليس نشطًا ومتصلًا في هذا الفرع' THEN RAISE; END IF; END;
 IF EXISTS(SELECT FROM public.ff38_dispatch_offers WHERE order_id=o AND status='offered') THEN RAISE EXCEPTION 'checked-out driver mutation'; END IF;
 UPDATE public.ff38_driver_presence SET checked_out_at=NULL WHERE driver_id=d;
 r:=public.ff60_manual_reoffer(o,d,'QA reoffer');
 IF r->>'state' IS DISTINCT FROM 'offered' OR (SELECT count(*) FROM public.ff38_dispatch_offers WHERE order_id=o AND status='offered')<>1 OR (SELECT count(*) FROM public.ff60_workflow_events WHERE order_id=o AND actor_id=c AND event_type='manual_reoffer')<>1 THEN RAISE EXCEPTION 'reoffer evidence/persistence failed'; END IF;
 INSERT INTO ff_private.step12_staff_session_cutoffs(user_id,not_before) VALUES(c,now()+interval '1 minute');
 BEGIN PERFORM public.ff60_manual_reoffer(o,d,'QA stale retry'); RAISE EXCEPTION 'cutoff accepted' USING ERRCODE='XX000'; EXCEPTION WHEN insufficient_privilege THEN IF SQLERRM IS DISTINCT FROM 'جلسة غير صالحة' THEN RAISE; END IF; END;
 RAISE NOTICE 'PASS F6 dispatch: six session gates, role/branch isolation, policy/capacity persistence, checked-out driver denial and reoffer audit';
END $qa$;
ROLLBACK;
