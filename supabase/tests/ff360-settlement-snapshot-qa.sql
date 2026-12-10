BEGIN;
DO $qa$
DECLARE m uuid:=gen_random_uuid();c uuid:=gen_random_uuid();b uuid:=gen_random_uuid();dr uuid:=gen_random_uuid();o uuid:=gen_random_uuid();a uuid:=gen_random_uuid();sm uuid:=gen_random_uuid();sc uuid:=gen_random_uuid();expired uuid:=gen_random_uuid();d date:=(now() AT TIME ZONE 'Asia/Aden')::date;id1 uuid;x jsonb;cmd text;
BEGIN
 INSERT INTO auth.users(id,email) VALUES(m,'qa-settlement-m@example.invalid'),(c,'qa-settlement-c@example.invalid');
 INSERT INTO auth.sessions(id,user_id,created_at,not_after) VALUES(sm,m,now(),now()+interval '1 hour'),(sc,c,now(),now()+interval '1 hour'),(expired,m,now()-interval '2 hours',now()-interval '1 hour');
 INSERT INTO public.ff_profiles(user_id,role,active,display_name) VALUES(m,'manager',true,'QA Manager'),(c,'cashier',true,'QA Cashier');
 INSERT INTO public.ff_branches(id,active,name) VALUES(b,true,'QA Branch');
 INSERT INTO public.ff_drivers(id,branch_id,active,name) VALUES(dr,b,true,'QA Driver');
 INSERT INTO public.ff_orders(id,branch_id,created_by,order_type,items_total,total,delivery_fee,business_date,status,order_number) VALUES(o,b,m,'delivery',800,1000,200,d,'sent',100);
 INSERT INTO public.ff38_delivery_tasks(order_id,driver_id,phase,cashier_stage,delivered_at) VALUES(o,dr,'assigned','handed_over',NULL);
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',m,'session_id',sm,'role','authenticated')::text,true);
 INSERT INTO public.ff38_order_additions(id,order_id,status,amount,requested_by) VALUES(a,o,'pending',0,m);
 INSERT INTO public.ff38_order_addition_items(addition_id,item_name,quantity,unit_price,line_total,item_notes) VALUES(a,'QA Add',1,200,200,'');
 UPDATE public.ff38_order_additions SET amount=200 WHERE id=a;
 INSERT INTO public.ff52_addition_pos(addition_id,invoice_ref,recorded_by) VALUES(a,'QA-POS-001',m);
 UPDATE public.ff38_order_additions SET status='invoiced',invoiced_by=m,invoiced_at=now() WHERE id=a;
 UPDATE public.ff38_delivery_tasks SET phase='delivered',delivered_at=now() WHERE order_id=o;
 UPDATE public.ff_orders SET status='delivered' WHERE id=o;
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',m,'session_id',expired,'role','authenticated')::text,true);
 FOREACH cmd IN ARRAY ARRAY[format('select public.ff42_settlement_save(%L::date,%L::uuid,%L::uuid,1200,1100,%L)',d,b,dr,'qa discrepancy'), 'select public.ff42_settlement_close(null)', 'select public.ff42_settlement_detail(null)', 'select public.ff42_settlement_overview()'] LOOP
 BEGIN EXECUTE cmd; RAISE EXCEPTION 'expired settlement accepted' USING ERRCODE='XX000';EXCEPTION WHEN insufficient_privilege THEN IF SQLERRM IS DISTINCT FROM 'جلسة غير صالحة' THEN RAISE;END IF;END;
 END LOOP;
 IF EXISTS(SELECT FROM public.ff42_driver_settlements) OR EXISTS(SELECT FROM public.ff42_settlement_events) THEN RAISE EXCEPTION 'expired call changed settlement';END IF;
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',m,'session_id',sm,'role','authenticated')::text,true);
 BEGIN PERFORM public.ff42_settlement_save(d,b,dr,1200,1100,'');RAISE EXCEPTION 'difference accepted without note' USING ERRCODE='XX000';EXCEPTION WHEN raise_exception THEN IF SQLERRM NOT LIKE 'عند اختلاف التوريد%' THEN RAISE;END IF;END;
 x:=public.ff42_settlement_save(d,b,dr,1200,1100,'qa discrepancy');id1:=(x->>'settlement_id')::uuid;
 IF x->>'saved' IS DISTINCT FROM 'true' OR (x->>'delivered_order_value')::numeric IS DISTINCT FROM 1200::numeric OR (x->>'difference')::numeric IS DISTINCT FROM 100::numeric THEN RAISE EXCEPTION 'initial settlement failed';END IF;
 x:=public.ff42_settlement_overview(d,b);
 IF x#>>'{rows,0,snapshot_changed}' IS DISTINCT FROM 'false' THEN RAISE EXCEPTION 'initial snapshot mismatch';END IF;
 -- A fee change with identical gross and order count must block closure.
 UPDATE public.ff_orders SET delivery_fee=250 WHERE id=o;
 x:=public.ff42_settlement_overview(d,b);
 IF x#>>'{rows,0,snapshot_changed}' IS DISTINCT FROM 'true' THEN RAISE EXCEPTION 'fee drift missed';END IF;
 BEGIN PERFORM public.ff42_settlement_close(id1,'qa close');RAISE EXCEPTION 'fee drift accepted' USING ERRCODE='XX000';EXCEPTION WHEN raise_exception THEN IF SQLERRM NOT LIKE 'تغيرت الطلبات أو الإضافات%' THEN RAISE;END IF;END;
 x:=public.ff42_settlement_save(d,b,dr,1200,1100,'qa discrepancy');
 IF x->>'settlement_id' IS DISTINCT FROM id1::text OR (SELECT count(*) FROM public.ff42_driver_settlements)<>1 THEN RAISE EXCEPTION 'settlement duplicated';END IF;
 -- Simulate a stale saved component in the disposable snapshot only.
 -- Leave historical invoiced additions and the completed order unchanged.
 UPDATE public.ff42_driver_settlements SET invoiced_additions=150 WHERE id=id1;
 x:=public.ff42_settlement_overview(d,b);
 IF x#>>'{rows,0,snapshot_changed}' IS DISTINCT FROM 'true' THEN RAISE EXCEPTION 'addition drift missed';END IF;
 BEGIN PERFORM public.ff42_settlement_close(id1,'qa close');RAISE EXCEPTION 'addition drift accepted' USING ERRCODE='XX000';EXCEPTION WHEN raise_exception THEN IF SQLERRM NOT LIKE 'تغيرت الطلبات أو الإضافات%' THEN RAISE;END IF;END;
 PERFORM public.ff42_settlement_save(d,b,dr,1200,1100,'qa discrepancy');
 x:=public.ff42_settlement_close(id1,'qa closed');
 IF x->>'closed' IS DISTINCT FROM 'true' OR (SELECT status FROM public.ff42_driver_settlements WHERE id=id1) IS DISTINCT FROM 'closed' THEN RAISE EXCEPTION 'valid close failed';END IF;
 x:=public.ff42_settlement_detail(id1);
 IF jsonb_array_length(x->'orders')<>1 OR (x#>>'{orders,0,customer_total}')::numeric IS DISTINCT FROM 1200::numeric OR jsonb_array_length(x->'events')<>4 THEN RAISE EXCEPTION 'detail or audit failed';END IF;
 BEGIN PERFORM public.ff42_settlement_save(d,b,dr,1200,1100,'qa duplicate');RAISE EXCEPTION 'closed edit accepted' USING ERRCODE='XX000';EXCEPTION WHEN raise_exception THEN IF SQLERRM NOT LIKE 'التسوية مقفلة%' THEN RAISE;END IF;END;
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',c,'session_id',sc,'role','authenticated')::text,true);
 BEGIN PERFORM public.ff42_settlement_detail(id1);RAISE EXCEPTION 'cashier detail accepted' USING ERRCODE='XX000';EXCEPTION WHEN insufficient_privilege THEN NULL;END;
 BEGIN PERFORM public.ff42_settlement_close(id1,'qa');RAISE EXCEPTION 'cashier close accepted' USING ERRCODE='XX000';EXCEPTION WHEN insufficient_privilege THEN NULL;END;
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',m,'session_id',sm,'role','authenticated')::text,true);
 INSERT INTO ff_private.step12_staff_session_cutoffs(user_id,not_before) VALUES(m,now()+interval '1 minute');
 BEGIN PERFORM public.ff42_settlement_overview(d,b);RAISE EXCEPTION 'cutoff overview accepted' USING ERRCODE='XX000';EXCEPTION WHEN insufficient_privilege THEN IF SQLERRM IS DISTINCT FROM 'جلسة غير صالحة' THEN RAISE;END IF;END;
 RAISE NOTICE 'PASS F7 settlement: complete snapshot drift detection, no duplicate, valid re-save and close, audit, role/session isolation';
END $qa$;
ROLLBACK;
