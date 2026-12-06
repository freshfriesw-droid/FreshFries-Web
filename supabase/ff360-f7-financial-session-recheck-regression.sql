BEGIN;
DO $qa$
DECLARE u uuid:=gen_random_uuid();sid uuid:=gen_random_uuid();b uuid;qid uuid:=gen_random_uuid();f record;n int:=0;before_counts jsonb;after_counts jsonb;
BEGIN
 IF current_user<>'postgres' OR auth.uid() IS NOT NULL THEN RAISE EXCEPTION 'unbound QA required';END IF;
 IF EXISTS(SELECT FROM ff_private.ff360_financial_dev_gate WHERE enabled) THEN RAISE EXCEPTION 'financial gate must remain off';END IF;
 SELECT br.id INTO STRICT b FROM public.ff_branches br WHERE br.code='cairo' AND br.active;
 SELECT jsonb_build_array((SELECT count(*) FROM ff_private.ff360_pos_drafts),(SELECT count(*) FROM ff_private.ff360_pos_invoices),(SELECT count(*) FROM ff_private.ff360_pos_collections),(SELECT count(*) FROM ff_private.ff360_pos_refunds),(SELECT count(*) FROM ff_private.ff360_cashbox_shifts),(SELECT count(*) FROM ff_private.ff360_cashbox_closings),(SELECT count(*) FROM ff_private.ff360_cashbox_vouchers)) INTO before_counts;
 INSERT INTO auth.users(id,email) VALUES(u,'ff360-qa-'||u::text||'@example.invalid');
 INSERT INTO public.ff_profiles(user_id,display_name,role,active) VALUES(u,'QA isolated','customer_service',true);
 INSERT INTO auth.sessions(id,user_id,created_at,updated_at,not_after) VALUES(sid,u,now(),now(),now()+interval '1 hour');
 FOR f IN SELECT * FROM (VALUES ('{}'::jsonb),(jsonb_build_object('sub',u,'role','authenticated')),(jsonb_build_object('sub',u,'role','authenticated','session_id','bad')),(jsonb_build_object('sub',u,'role','authenticated','session_id',gen_random_uuid())),(jsonb_build_object('sub',u,'role','authenticated','session_id',sid))) v(c) LOOP
 PERFORM set_config('request.jwt.claims',f.c::text,true);
 BEGIN PERFORM ff_private.ff360_financial_dev_guard(b);RAISE EXCEPTION 'denial expected';EXCEPTION WHEN insufficient_privilege THEN n:=n+1;END;
 BEGIN PERFORM ff_private.ff360_pos_issue_dev_invoice(qid,b,qid,qid);RAISE EXCEPTION 'denial expected';EXCEPTION WHEN insufficient_privilege THEN n:=n+1;END;
 BEGIN PERFORM ff_private.ff360_pos_collect_dev(qid,b,qid,qid,'cash',1,NULL);RAISE EXCEPTION 'denial expected';EXCEPTION WHEN insufficient_privilege THEN n:=n+1;END;
 BEGIN PERFORM ff_private.ff360_pos_refund_dev(qid,b,qid,qid,1,'QA reason','QA approval',NULL);RAISE EXCEPTION 'denial expected';EXCEPTION WHEN insufficient_privilege THEN n:=n+1;END;
 BEGIN PERFORM ff_private.ff360_cashbox_open_dev_shift(b,qid,'QA approval');RAISE EXCEPTION 'denial expected';EXCEPTION WHEN insufficient_privilege THEN n:=n+1;END;
 BEGIN PERFORM ff_private.ff360_cashbox_close_dev(qid,b,qid,0,NULL);RAISE EXCEPTION 'denial expected';EXCEPTION WHEN insufficient_privilege THEN n:=n+1;END;
 BEGIN PERFORM ff_private.ff360_cashbox_record_voucher_dev(qid,b,qid,'in','custody_receipt',1,'QA document','QA reason','QA evidence','QA approval');RAISE EXCEPTION 'denial expected';EXCEPTION WHEN insufficient_privilege THEN n:=n+1;END;
 END LOOP;
 PERFORM set_config('request.jwt.claims','{}',true);
 IF n<>35 THEN RAISE EXCEPTION 'denial count mismatch';END IF;
 FOR f IN SELECT proname,oid,pg_get_functiondef(oid) d FROM pg_proc WHERE oid IN ('ff_private.ff360_cashbox_close_dev(uuid,uuid,uuid,numeric,text)'::regprocedure,'ff_private.ff360_cashbox_closing_insert_guard()'::regprocedure,'ff_private.ff360_cashbox_open_dev_shift(uuid,uuid,text)'::regprocedure,'ff_private.ff360_cashbox_record_voucher_dev(uuid,uuid,uuid,text,text,numeric,text,text,text,text)'::regprocedure,'ff_private.ff360_cashbox_shift_actor_guard()'::regprocedure,'ff_private.ff360_cashbox_voucher_insert_guard()'::regprocedure,'ff_private.ff360_financial_dev_guard(uuid)'::regprocedure,'ff_private.ff360_pos_collect_dev(uuid,uuid,uuid,uuid,text,numeric,text)'::regprocedure,'ff_private.ff360_pos_issue_dev_invoice(uuid,uuid,uuid,uuid)'::regprocedure,'ff_private.ff360_pos_refund_dev(uuid,uuid,uuid,uuid,numeric,text,text,text)'::regprocedure,'ff_private.ff360_pos_storage_integrity()'::regprocedure) LOOP
 IF has_function_privilege('anon',f.oid,'EXECUTE') OR has_function_privilege('authenticated',f.oid,'EXECUTE') OR has_function_privilege('service_role',f.oid,'EXECUTE') THEN RAISE EXCEPTION 'direct financial grant changed';END IF;
 IF f.proname='ff360_financial_dev_guard' THEN
  IF position('ff360_pos_draft_scope_current(p_branch)' in f.d)=0 OR position('g.enabled AND g.acceptance_ref IS NOT NULL' in f.d)=0 THEN RAISE EXCEPTION 'manager/gate guard missing';END IF;
 ELSE
  IF (length(f.d)-length(replace(f.d,'ff_private.ff360_financial_dev_guard(','')))/length('ff_private.ff360_financial_dev_guard(')<2 THEN RAISE EXCEPTION 'recheck missing %',f.proname;END IF;
 END IF;
 END LOOP;
 SELECT jsonb_build_array((SELECT count(*) FROM ff_private.ff360_pos_drafts),(SELECT count(*) FROM ff_private.ff360_pos_invoices),(SELECT count(*) FROM ff_private.ff360_pos_collections),(SELECT count(*) FROM ff_private.ff360_pos_refunds),(SELECT count(*) FROM ff_private.ff360_cashbox_shifts),(SELECT count(*) FROM ff_private.ff360_cashbox_closings),(SELECT count(*) FROM ff_private.ff360_cashbox_vouchers)) INTO after_counts;
 IF after_counts IS DISTINCT FROM before_counts OR EXISTS(SELECT FROM ff_private.ff360_financial_dev_gate WHERE enabled) THEN RAISE EXCEPTION 'unexpected financial state change';END IF;
END $qa$;
ROLLBACK;
