-- F7: enforce cashbox close/source invariants below application functions.
BEGIN;
CREATE FUNCTION ff_private.ff360_shift_history_guard() RETURNS trigger LANGUAGE plpgsql SET search_path TO '' AS $fn$
DECLARE d ff_private.ff360_cashbox_opening_drafts%ROWTYPE;
BEGIN
 IF TG_OP='DELETE' THEN RAISE EXCEPTION 'shift history immutable' USING ERRCODE='55000';END IF;
 IF TG_OP='UPDATE' THEN
  IF OLD.state<>'open' OR NEW.state<>'closed' OR (to_jsonb(OLD)-'state') IS DISTINCT FROM (to_jsonb(NEW)-'state') THEN RAISE EXCEPTION 'only initial shift close allowed' USING ERRCODE='55000';END IF;
 ELSE
  SELECT * INTO STRICT d FROM ff_private.ff360_cashbox_opening_drafts WHERE id=NEW.opening_draft_id;
  IF NEW.state<>'open' OR ROW(NEW.branch_id,NEW.desk_code,NEW.cashier_id,NEW.business_date,NEW.opening_cash) IS DISTINCT FROM ROW(d.branch_id,d.desk_code,d.cashier_id,d.business_date,d.proposed_opening_cash) THEN RAISE EXCEPTION 'shift opening source mismatch' USING ERRCODE='23514';END IF;
 END IF;
 RETURN NEW;
END $fn$;
CREATE TRIGGER ff360_shift_history_guard BEFORE INSERT OR UPDATE OR DELETE ON ff_private.ff360_cashbox_shifts FOR EACH ROW EXECUTE FUNCTION ff_private.ff360_shift_history_guard();
CREATE FUNCTION ff_private.ff360_cashbox_source_current_shift() RETURNS trigger LANGUAGE plpgsql SET search_path TO '' AS $fn$
DECLARE s ff_private.ff360_cashbox_shifts%ROWTYPE;
BEGIN
 SELECT * INTO s FROM ff_private.ff360_cashbox_shifts WHERE id=NEW.shift_id AND branch_id=NEW.branch_id AND state='open' FOR UPDATE;
 IF NOT FOUND OR s.business_date IS DISTINCT FROM public.ff_business_date(now()) THEN RAISE EXCEPTION 'current open shift required' USING ERRCODE='55000';END IF;
 RETURN NEW;
END $fn$;
CREATE TRIGGER ff360_collection_current_shift BEFORE INSERT ON ff_private.ff360_pos_collections FOR EACH ROW EXECUTE FUNCTION ff_private.ff360_cashbox_source_current_shift();
CREATE TRIGGER ff360_refund_current_shift BEFORE INSERT ON ff_private.ff360_pos_refunds FOR EACH ROW EXECUTE FUNCTION ff_private.ff360_cashbox_source_current_shift();
CREATE FUNCTION ff_private.ff360_cashbox_close_source_guard() RETURNS trigger LANGUAGE plpgsql SET search_path TO '' AS $fn$
DECLARE shift_key uuid;s ff_private.ff360_cashbox_shifts%ROWTYPE;c ff_private.ff360_cashbox_closings%ROWTYPE;ci numeric;co numeric;vi numeric;vo numeric;wn numeric;bn numeric;
BEGIN
 IF TG_TABLE_NAME='ff360_cashbox_shifts' THEN shift_key:=NEW.id;ELSE shift_key:=NEW.shift_id;END IF;
 SELECT * INTO STRICT s FROM ff_private.ff360_cashbox_shifts WHERE id=shift_key;
 SELECT * INTO c FROM ff_private.ff360_cashbox_closings WHERE shift_id=shift_key;
 IF s.state='open' THEN
  IF FOUND THEN RAISE EXCEPTION 'open shift cannot have closing' USING ERRCODE='23514';END IF;RETURN NULL;
 END IF;
 IF NOT FOUND THEN RAISE EXCEPTION 'closed shift needs closing record' USING ERRCODE='23514';END IF;
 SELECT coalesce(sum(amount) FILTER(WHERE method='cash'),0),coalesce(sum(amount) FILTER(WHERE method='wallet'),0),coalesce(sum(amount) FILTER(WHERE method='bank'),0) INTO ci,wn,bn FROM ff_private.ff360_pos_collections WHERE shift_id=shift_key;
 SELECT coalesce(sum(amount) FILTER(WHERE method='cash'),0),wn-coalesce(sum(amount) FILTER(WHERE method='wallet'),0),bn-coalesce(sum(amount) FILTER(WHERE method='bank'),0) INTO co,wn,bn FROM ff_private.ff360_pos_refunds WHERE shift_id=shift_key;
 SELECT coalesce(sum(amount) FILTER(WHERE direction='in'),0),coalesce(sum(amount) FILTER(WHERE direction='out'),0) INTO vi,vo FROM ff_private.ff360_cashbox_vouchers WHERE shift_id=shift_key;
 IF ROW(c.branch_id,c.opening_cash,c.cash_collections,c.cash_refunds,c.voucher_receipts,c.voucher_disbursements,c.wallet_net,c.bank_net,c.expected_cash) IS DISTINCT FROM ROW(s.branch_id,s.opening_cash,ci,co,vi,vo,wn,bn,s.opening_cash+ci-co+vi-vo) THEN RAISE EXCEPTION 'closing differs from source cash movements' USING ERRCODE='23514';END IF;
 RETURN NULL;
END $fn$;
CREATE CONSTRAINT TRIGGER ff360_shift_close_source_guard AFTER INSERT OR UPDATE ON ff_private.ff360_cashbox_shifts DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION ff_private.ff360_cashbox_close_source_guard();
CREATE CONSTRAINT TRIGGER ff360_closing_source_guard AFTER INSERT ON ff_private.ff360_cashbox_closings DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION ff_private.ff360_cashbox_close_source_guard();
REVOKE ALL ON FUNCTION ff_private.ff360_shift_history_guard(),ff_private.ff360_cashbox_source_current_shift(),ff_private.ff360_cashbox_close_source_guard() FROM PUBLIC,anon,authenticated,service_role;
DO $qa$
DECLARE m uuid;ms uuid;b uuid;ca uuid;desk text;sh uuid;o jsonb;ck uuid;dt date:=public.ff_business_date(now());v uuid;
BEGIN
 SELECT p.user_id,s.id INTO m,ms FROM public.ff_profiles p JOIN auth.sessions s ON s.user_id=p.user_id WHERE p.role='manager' AND p.active AND (s.not_after IS NULL OR s.not_after>now()) ORDER BY s.created_at DESC LIMIT 1;
 SELECT d.branch_id,d.code,p.user_id INTO b,desk,ca FROM public.ff_luxe_cashier_desks d JOIN public.ff_luxe_cashier_staff_desks a ON a.desk_code=d.code JOIN public.ff_profiles p ON p.user_id=a.user_id WHERE d.active AND p.active AND p.role='cashier' AND ff_private.ff360_is_operating_branch(d.branch_id) ORDER BY d.code LIMIT 1;
 IF m IS NULL OR ca IS NULL THEN RAISE EXCEPTION 'fixture unavailable';END IF;
 BEGIN
 PERFORM set_config('request.jwt.claim.sub',m::text,true);PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',m,'session_id',ms,'role','authenticated')::text,true);
 UPDATE ff_private.ff360_financial_dev_gate SET enabled=true,acceptance_ref='QA rollback only' WHERE singleton;
 o:=ff_private.ff360_cashbox_prepare_opening(gen_random_uuid(),b,desk,ca,dt,'QA-'||gen_random_uuid()::text,300,'QA evidence');sh:=ff_private.ff360_cashbox_open_dev_shift(b,(o->>'id')::uuid,'QA approval');
 PERFORM ff_private.ff360_cashbox_record_voucher_dev(gen_random_uuid(),b,sh,'out','operating_expense',100,'QA-CLOSE-GUARD','QA expense','QA evidence','QA approval');
 SET CONSTRAINTS ALL IMMEDIATE;
 BEGIN UPDATE ff_private.ff360_cashbox_shifts SET opening_cash=500 WHERE id=sh;RAISE EXCEPTION 'opening cash changed';EXCEPTION WHEN SQLSTATE '55000' THEN NULL;END;
 BEGIN SET CONSTRAINTS ALL DEFERRED;UPDATE ff_private.ff360_cashbox_shifts SET state='closed' WHERE id=sh;SET CONSTRAINTS ALL IMMEDIATE;RAISE EXCEPTION 'closed without closing';EXCEPTION WHEN check_violation THEN NULL;END;
 BEGIN
 SET CONSTRAINTS ALL DEFERRED;
 INSERT INTO ff_private.ff360_cashbox_closings(request_id,shift_id,branch_id,closed_by,opening_cash,cash_collections,cash_refunds,wallet_net,bank_net,expected_cash,counted_cash) VALUES(gen_random_uuid(),sh,b,m,300,0,0,0,0,300,300);
 UPDATE ff_private.ff360_cashbox_shifts SET state='closed' WHERE id=sh;SET CONSTRAINTS ALL IMMEDIATE;RAISE EXCEPTION 'closing ignoring voucher accepted';
 EXCEPTION WHEN check_violation THEN NULL;END;
 SET CONSTRAINTS ALL DEFERRED;
 ck:=ff_private.ff360_cashbox_close_dev(gen_random_uuid(),b,sh,200,NULL);
 SET CONSTRAINTS ALL IMMEDIATE;
 IF NOT EXISTS(SELECT 1 FROM ff_private.ff360_cashbox_closings WHERE id=ck AND expected_cash=200 AND difference=0) THEN RAISE EXCEPTION 'valid closing failed';END IF;
 BEGIN UPDATE ff_private.ff360_cashbox_shifts SET state='open' WHERE id=sh;RAISE EXCEPTION 'closed shift reopened';EXCEPTION WHEN SQLSTATE '55000' THEN NULL;END;
 RAISE EXCEPTION USING ERRCODE='ZX001',MESSAGE='rollback close guard QA';
 EXCEPTION WHEN SQLSTATE 'ZX001' THEN NULL;END;
 IF EXISTS(SELECT 1 FROM ff_private.ff360_cashbox_shifts) OR EXISTS(SELECT 1 FROM ff_private.ff360_cashbox_closings) OR EXISTS(SELECT 1 FROM ff_private.ff360_cashbox_vouchers) OR EXISTS(SELECT 1 FROM ff_private.ff360_financial_dev_gate WHERE enabled) THEN RAISE EXCEPTION 'fixture residue';END IF;
END $qa$;
COMMIT;