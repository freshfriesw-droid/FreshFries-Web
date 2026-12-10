-- Exact legacy functions, synthetic identities and orders, rollback all test transactions.
BEGIN;
DO $qa$
DECLARE
 m uuid:=gen_random_uuid();c uuid:=gen_random_uuid();cs uuid:=gen_random_uuid();d uuid:=gen_random_uuid();
 sm uuid:=gen_random_uuid();sc uuid:=gen_random_uuid();ss uuid:=gen_random_uuid();sd uuid:=gen_random_uuid();expired uuid:=gen_random_uuid();
 b uuid:=gen_random_uuid();b2 uuid:=gen_random_uuid();driver uuid:=gen_random_uuid();
 cancel_o uuid:=gen_random_uuid();progress_o uuid:=gen_random_uuid();complete_o uuid:=gen_random_uuid();x jsonb;cmd text;
BEGIN
 INSERT INTO auth.users(id) VALUES(m),(c),(cs),(d);
 INSERT INTO auth.sessions(id,user_id,created_at,not_after) VALUES(sm,m,now(),now()+interval '1 hour'),(sc,c,now(),now()+interval '1 hour'),(ss,cs,now(),now()+interval '1 hour'),(sd,d,now(),now()+interval '1 hour'),(expired,m,now()-interval '2 hours',now()-interval '1 hour');
 INSERT INTO public.ff_profiles VALUES(m,'manager',true),(c,'cashier',true),(cs,'customer_service',true),(d,'driver',true);
 INSERT INTO public.ff_branches VALUES(b,true),(b2,true);
 INSERT INTO public.ff_user_branches VALUES(c,b2),(cs,b);
 INSERT INTO public.ff_drivers VALUES(driver,b,true);
 INSERT INTO public.ff38_driver_links VALUES(d,driver);
 INSERT INTO public.ff_orders(id,branch_id,created_by,order_type,status,order_number,driver_id) VALUES
 (cancel_o,b,cs,'delivery','sent',101,driver),(progress_o,b,cs,'delivery','sent',102,driver),(complete_o,b,cs,'delivery','delivered',103,driver);
 INSERT INTO public.ff38_delivery_tasks(order_id,driver_id,phase,cashier_stage,delivered_at) VALUES
 (cancel_o,driver,'assigned','ready',NULL),(progress_o,driver,'assigned','handed_over',NULL),(complete_o,driver,'delivered','handed_over',now());
 INSERT INTO public.ff38_driver_presence(driver_id,state) VALUES(driver,'busy');
 INSERT INTO public.ff38_dispatch_offers(order_id,driver_id,status,expires_at) VALUES(cancel_o,driver,'offered',now()+interval '10 minutes');
 INSERT INTO public.ff49_cashier_receipts(order_id) VALUES(progress_o);
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',m,'session_id',expired,'role','authenticated')::text,true);
 FOREACH cmd IN ARRAY ARRAY[
 format('select public.ff_luxe_ack_cashier_cancel(%L::uuid)',cancel_o),
 format('select public.ff_luxe_cancel_assigned(%L::uuid,%L)',cancel_o,'QA cancellation'),
 format('select public.ff_luxe_cashier_completed_invoice(%L::uuid,%L)',complete_o,'QA-1'),
 format('select public.ff_luxe_cashier_completed_rating(%L::uuid,4,%L)',complete_o,'QA'),
 format('select public.ff_luxe_cashier_completed_report(%L::uuid,%L,%L,%L,%L)',complete_o,'operational','QA report','QA isolated report','normal'),
 format('select public.ff_luxe_completed_universal_action(%L::uuid,%L,%L::jsonb)',complete_o,'invoice','{"invoice":"QA-2"}'),
 format('select public.ff_luxe_driver_grievance(%L::uuid,%L,%L)',complete_o,'other','QA isolated details'),
 format('select public.ff_luxe_driver_rate_order(%L::uuid,4,4,4,4,%L)',complete_o,'QA'),
 format('select public.ff_luxe_manager_driver_progress(%L::uuid,%L,%L)',progress_o,'on_way','QA intervention'),
 format('select public.ff_luxe_skip_driver_cancel(%L::uuid)',cancel_o),
 format('select public.ff51_rate_driver(%L::uuid,4,%L)',complete_o,'QA')
 ] LOOP
  BEGIN EXECUTE cmd;RAISE EXCEPTION 'expired mutation accepted' USING ERRCODE='XX000';
  EXCEPTION WHEN insufficient_privilege THEN IF SQLERRM IS DISTINCT FROM 'جلسة غير صالحة' THEN RAISE EXCEPTION 'did not reach mandatory session gate: %',SQLERRM;END IF;END;
 END LOOP;
 IF EXISTS(SELECT FROM public.ff_luxe_cancel_ack) OR EXISTS(SELECT FROM public.ff51_driver_ratings) OR EXISTS(SELECT FROM public.ff_luxe_late_invoice_refs) OR EXISTS(SELECT FROM public.ff41_cases) OR EXISTS(SELECT FROM public.ff_luxe_driver_feedback) OR EXISTS(SELECT FROM public.ff_order_events) THEN RAISE EXCEPTION 'expired write side effect';END IF;
 -- Manager cancellation preserves existing state and audit contracts.
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',m,'session_id',sm,'role','authenticated')::text,true);
 x:=public.ff_luxe_cancel_assigned(cancel_o,'QA cancellation');
 IF x->>'cancelled'<>'true' OR x->>'order_number'<>'101' OR NOT EXISTS(SELECT FROM public.ff_orders WHERE id=cancel_o AND status='cancelled') OR NOT EXISTS(SELECT FROM public.ff_luxe_cancel_ack WHERE order_id=cancel_o) OR NOT EXISTS(SELECT FROM public.ff38_dispatch_offers WHERE order_id=cancel_o AND status='expired') OR NOT EXISTS(SELECT FROM public.ff38_order_cancellation_audit WHERE order_id=cancel_o AND actor_id=m) THEN RAISE EXCEPTION 'valid cancellation failed';END IF;
 -- Driver progress remains strictly sequential and audited.
 x:=public.ff_luxe_manager_driver_progress(progress_o,'on_way','QA intervention');
 IF x->>'phase'<>'on_way' THEN RAISE EXCEPTION 'pickup failed';END IF;
 x:=public.ff_luxe_manager_driver_progress(progress_o,'arrived','QA intervention');
 IF x->>'phase'<>'arrived' THEN RAISE EXCEPTION 'arrival failed';END IF;
 x:=public.ff_luxe_manager_driver_progress(progress_o,'delivered','QA intervention');
 IF x->>'phase'<>'delivered' OR NOT EXISTS(SELECT FROM public.ff_orders WHERE id=progress_o AND status='delivered') OR NOT EXISTS(SELECT FROM public.ff38_driver_presence WHERE driver_id=driver AND state='ready') OR (SELECT count(*) FROM public.ff_order_events WHERE order_id=progress_o)<>3 THEN RAISE EXCEPTION 'delivery failed';END IF;
 -- A direct legacy rating endpoint must still work for authorized sessions.
 x:=public.ff51_rate_driver(progress_o,4,'QA direct');
 IF x IS DISTINCT FROM '{"saved":true}'::jsonb THEN RAISE EXCEPTION 'direct rating failed';END IF;
 -- Cross-branch cashier cannot acknowledge cancellations or fill invoices.
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',c,'session_id',sc,'role','authenticated')::text,true);
 BEGIN PERFORM public.ff_luxe_ack_cashier_cancel(cancel_o);RAISE EXCEPTION 'foreign ack accepted' USING ERRCODE='XX000';EXCEPTION WHEN insufficient_privilege THEN NULL;END;
 BEGIN PERFORM public.ff_luxe_cashier_completed_invoice(progress_o,'QA-1');RAISE EXCEPTION 'foreign invoice accepted' USING ERRCODE='XX000';EXCEPTION WHEN insufficient_privilege THEN NULL;END;
 INSERT INTO public.ff_user_branches VALUES(c,b);
 x:=public.ff_luxe_ack_cashier_cancel(cancel_o);
 IF x IS DISTINCT FROM '{"acknowledged":true}'::jsonb OR NOT EXISTS(SELECT FROM public.ff_luxe_cancel_ack WHERE order_id=cancel_o AND acknowledged_by=c) THEN RAISE EXCEPTION 'ack failed';END IF;
 x:=public.ff_luxe_cashier_completed_invoice(progress_o,' QA-1 ');
 IF x->>'invoice_ref'<>'QA-1' OR NOT EXISTS(SELECT FROM public.ff49_cashier_receipts WHERE order_id=progress_o AND invoice_ref='QA-1' AND invoiced_by=c) THEN RAISE EXCEPTION 'invoice completion failed';END IF;
 BEGIN PERFORM public.ff_luxe_cashier_completed_invoice(progress_o,'QA-OTHER');RAISE EXCEPTION 'duplicate replacement accepted' USING ERRCODE='XX000';EXCEPTION WHEN raise_exception THEN NULL;END;
 x:=public.ff_luxe_cashier_completed_rating(progress_o,5,'QA cashier');
 IF x IS DISTINCT FROM '{"saved":true}'::jsonb OR NOT EXISTS(SELECT FROM public.ff51_driver_ratings WHERE order_id=progress_o AND rater_role='cashier' AND stars=5) THEN RAISE EXCEPTION 'cashier rating failed';END IF;
 x:=public.ff_luxe_cashier_completed_report(progress_o,'operational','QA report','QA isolated report','normal');
 IF x->>'saved'<>'true' OR NOT EXISTS(SELECT FROM public.ff41_cases WHERE id=(x->>'case_id')::uuid AND created_by=c) THEN RAISE EXCEPTION 'cashier report failed';END IF;
 -- Universal completion preserves old invoice timestamp rules and role scope.
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',m,'session_id',sm,'role','authenticated')::text,true);
 x:=public.ff_luxe_completed_universal_action(complete_o,'invoice','{"invoice":"QA-2"}');
 IF x->>'action'<>'invoice' OR NOT EXISTS(SELECT FROM public.ff_luxe_late_invoice_refs WHERE order_id=complete_o AND invoice_ref='QA-2') OR EXISTS(SELECT FROM public.ff49_cashier_receipts WHERE order_id=complete_o) THEN RAISE EXCEPTION 'historical invoice backfill failed';END IF;
 x:=public.ff_luxe_completed_universal_action(complete_o,'report','{"category":"operational","subject":"QA report","description":"QA isolated report"}');
 IF x->>'action'<>'report' OR NOT EXISTS(SELECT FROM public.ff41_cases WHERE id=(x->>'case_id')::uuid AND created_by=m) THEN RAISE EXCEPTION 'universal report failed';END IF;
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',cs,'session_id',ss,'role','authenticated')::text,true);
 x:=public.ff_luxe_completed_universal_action(complete_o,'rating','{"stars":"4","note":"QA CS"}');
 IF x->>'role'<>'customer_service' OR NOT EXISTS(SELECT FROM public.ff51_driver_ratings WHERE order_id=complete_o AND rater_id=cs) THEN RAISE EXCEPTION 'CS rating failed';END IF;
 -- Driver-only actions and cutoff invalidation.
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',d,'session_id',sd,'role','authenticated')::text,true);
 INSERT INTO ff_private.step12_staff_session_cutoffs(user_id,not_before) VALUES(d,now()+interval '1 minute');
 BEGIN PERFORM public.ff_luxe_skip_driver_cancel(cancel_o);RAISE EXCEPTION 'cutoff driver accepted' USING ERRCODE='XX000';EXCEPTION WHEN insufficient_privilege THEN IF SQLERRM<>'جلسة غير صالحة' THEN RAISE;END IF;END;
 DELETE FROM ff_private.step12_staff_session_cutoffs WHERE user_id=d;
 x:=public.ff_luxe_skip_driver_cancel(cancel_o);
 IF x IS DISTINCT FROM '{"skipped":true}'::jsonb OR NOT EXISTS(SELECT FROM public.ff_luxe_driver_cancel_skip WHERE order_id=cancel_o AND user_id=d) THEN RAISE EXCEPTION 'skip failed';END IF;
 x:=public.ff_luxe_driver_rate_order(complete_o,4,4,5,5,'QA driver');
 IF x IS DISTINCT FROM '{"saved":true}'::jsonb OR NOT EXISTS(SELECT FROM public.ff_luxe_driver_feedback WHERE order_id=complete_o AND driver_user_id=d) THEN RAISE EXCEPTION 'driver feedback failed';END IF;
 x:=public.ff_luxe_driver_grievance(complete_o,'other','QA isolated details');
 IF x->>'submitted'<>'true' OR NOT EXISTS(SELECT FROM public.ff_luxe_driver_grievances WHERE case_id=(x->>'case_id')::uuid AND driver_user_id=d) THEN RAISE EXCEPTION 'grievance failed';END IF;
 RAISE NOTICE 'PASS eleven legacy entrypoints: expired/cutoff denial, positive existing workflows, audit, branch isolation, no duplicate invoice or fabricated receipt';
END $qa$;
ROLLBACK;
