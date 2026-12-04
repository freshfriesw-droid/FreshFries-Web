-- Applied migration 20261204092707
-- F7: protect development cashbox opening evidence and shift lifecycle at the storage boundary.
-- Existing command and deferred source reconciliation remain authoritative; no new access or gate activation.
SET LOCAL lock_timeout='3s';
LOCK TABLE ff_private.ff360_cashbox_opening_drafts,ff_private.ff360_cashbox_shifts,ff_private.ff360_cashbox_closings IN SHARE ROW EXCLUSIVE MODE;
DO $qa$ BEGIN
 IF EXISTS(SELECT 1 FROM ff_private.ff360_cashbox_opening_drafts) OR EXISTS(SELECT 1 FROM ff_private.ff360_cashbox_shifts) OR EXISTS(SELECT 1 FROM ff_private.ff360_cashbox_closings) OR NOT EXISTS(SELECT 1 FROM ff_private.ff360_financial_dev_gate WHERE singleton AND NOT enabled) THEN RAISE EXCEPTION 'unexpected cashbox history or active gate';END IF;
END $qa$;
CREATE FUNCTION ff_private.ff360_cashbox_finite_money(p numeric) RETURNS boolean LANGUAGE sql IMMUTABLE SET search_path TO '' AS $fn$
 SELECT coalesce(p IS NOT NULL AND p::text NOT IN ('NaN','Infinity','-Infinity') AND p=round(p,2),false)
$fn$;
REVOKE ALL ON FUNCTION ff_private.ff360_cashbox_finite_money(numeric) FROM PUBLIC,anon,authenticated,service_role;
CREATE FUNCTION ff_private.ff360_cashbox_opening_draft_insert_guard() RETURNS trigger LANGUAGE plpgsql SET search_path TO '' AS $fn$
BEGIN
 IF NEW.branch_id IS NULL OR NOT ff_private.ff360_manager_context(NEW.branch_id) OR NEW.requested_by IS DISTINCT FROM auth.uid() THEN RAISE EXCEPTION 'cashbox opening manager required' USING ERRCODE='42501';END IF;
 IF NEW.business_date IS NULL OR NEW.business_date NOT BETWEEN date '2020-01-01' AND public.ff_business_date(now()) OR NOT ff_private.ff360_cashbox_finite_money(NEW.proposed_opening_cash) OR NEW.proposed_opening_cash NOT BETWEEN 0 AND 100000000000 OR coalesce(length(btrim(NEW.shift_reference)),0) NOT BETWEEN 1 AND 80 OR coalesce(length(btrim(NEW.evidence_reference)),0) NOT BETWEEN 1 AND 300 OR NEW.shift_reference IS DISTINCT FROM btrim(NEW.shift_reference) OR NEW.evidence_reference IS DISTINCT FROM btrim(NEW.evidence_reference) THEN RAISE EXCEPTION 'invalid explicit opening evidence' USING ERRCODE='22023';END IF;
 IF NOT EXISTS(SELECT 1 FROM public.ff_luxe_cashier_desks d JOIN public.ff_luxe_cashier_staff_desks a ON a.desk_code=d.code JOIN public.ff_profiles p ON p.user_id=a.user_id WHERE d.code=NEW.desk_code AND d.branch_id=NEW.branch_id AND d.active AND p.user_id=NEW.cashier_id AND p.role='cashier' AND p.active) THEN RAISE EXCEPTION 'cashier desk assignment not verified' USING ERRCODE='42501';END IF;
 NEW.created_at:=clock_timestamp();RETURN NEW;
END $fn$;
REVOKE ALL ON FUNCTION ff_private.ff360_cashbox_opening_draft_insert_guard() FROM PUBLIC,anon,authenticated,service_role;
CREATE TRIGGER ff360_opening_draft_insert_guard BEFORE INSERT ON ff_private.ff360_cashbox_opening_drafts FOR EACH ROW EXECUTE FUNCTION ff_private.ff360_cashbox_opening_draft_insert_guard();
CREATE TRIGGER ff360_opening_draft_immutable BEFORE UPDATE OR DELETE ON ff_private.ff360_cashbox_opening_drafts FOR EACH ROW EXECUTE FUNCTION ff_private.ff360_financial_immutable();
CREATE FUNCTION ff_private.ff360_cashbox_shift_actor_guard() RETURNS trigger LANGUAGE plpgsql SET search_path TO '' AS $fn$
DECLARE c ff_private.ff360_cashbox_closings%ROWTYPE;
BEGIN
 IF NEW.branch_id IS NULL OR NOT ff_private.ff360_manager_context(NEW.branch_id) THEN RAISE EXCEPTION 'cashbox shift manager required' USING ERRCODE='42501';END IF;
 PERFORM ff_private.ff360_financial_dev_guard(NEW.branch_id);
 IF TG_OP='INSERT' THEN
  IF NEW.approved_by IS DISTINCT FROM auth.uid() THEN RAISE EXCEPTION 'opening approval actor mismatch' USING ERRCODE='42501';END IF;
  IF NEW.business_date IS DISTINCT FROM public.ff_business_date(now()) OR NOT ff_private.ff360_cashbox_finite_money(NEW.opening_cash) OR NEW.opening_cash NOT BETWEEN 0 AND 100000000000 OR coalesce(length(btrim(NEW.approval_ref)),0) NOT BETWEEN 5 AND 300 OR NEW.approval_ref IS DISTINCT FROM btrim(NEW.approval_ref) OR NOT EXISTS(SELECT 1 FROM public.ff_luxe_cashier_desks d JOIN public.ff_luxe_cashier_staff_desks a ON a.desk_code=d.code JOIN public.ff_profiles p ON p.user_id=a.user_id WHERE d.code=NEW.desk_code AND d.branch_id=NEW.branch_id AND d.active AND p.user_id=NEW.cashier_id AND p.role='cashier' AND p.active) THEN RAISE EXCEPTION 'current verified opening required' USING ERRCODE='22023';END IF;
  NEW.opened_at:=clock_timestamp();
 ELSE
  SELECT * INTO c FROM ff_private.ff360_cashbox_closings WHERE shift_id=OLD.id;
  IF NOT FOUND OR c.branch_id IS DISTINCT FROM NEW.branch_id OR c.closed_by IS DISTINCT FROM auth.uid() THEN RAISE EXCEPTION 'matching authorized closing required' USING ERRCODE='42501';END IF;
 END IF;
 RETURN NEW;
END $fn$;
REVOKE ALL ON FUNCTION ff_private.ff360_cashbox_shift_actor_guard() FROM PUBLIC,anon,authenticated,service_role;
CREATE TRIGGER ff360_shift_actor_guard BEFORE INSERT OR UPDATE ON ff_private.ff360_cashbox_shifts FOR EACH ROW EXECUTE FUNCTION ff_private.ff360_cashbox_shift_actor_guard();
CREATE FUNCTION ff_private.ff360_cashbox_closing_insert_guard() RETURNS trigger LANGUAGE plpgsql SET search_path TO '' AS $fn$
DECLARE s ff_private.ff360_cashbox_shifts%ROWTYPE;
BEGIN
 IF NEW.branch_id IS NULL OR NOT ff_private.ff360_manager_context(NEW.branch_id) OR NEW.closed_by IS DISTINCT FROM auth.uid() THEN RAISE EXCEPTION 'cashbox closing manager required' USING ERRCODE='42501';END IF;
 PERFORM ff_private.ff360_financial_dev_guard(NEW.branch_id);
 SELECT * INTO s FROM ff_private.ff360_cashbox_shifts WHERE id=NEW.shift_id AND branch_id=NEW.branch_id FOR UPDATE;
 IF NOT FOUND OR s.state<>'open' THEN RAISE EXCEPTION 'scoped open shift required' USING ERRCODE='55000';END IF;
 IF EXISTS(SELECT 1 FROM unnest(ARRAY[NEW.opening_cash,NEW.cash_collections,NEW.cash_refunds,NEW.wallet_net,NEW.bank_net,NEW.expected_cash,NEW.counted_cash,NEW.voucher_receipts,NEW.voucher_disbursements]) a WHERE NOT ff_private.ff360_cashbox_finite_money(a)) OR NEW.counted_cash<0 OR NEW.expected_cash<0 OR (NEW.counted_cash<>NEW.expected_cash AND coalesce(length(btrim(NEW.difference_reason)),0) NOT BETWEEN 5 AND 500) THEN RAISE EXCEPTION 'invalid cashbox closing amounts or discrepancy evidence' USING ERRCODE='22023';END IF;
 NEW.closed_at:=clock_timestamp();RETURN NEW;
END $fn$;
REVOKE ALL ON FUNCTION ff_private.ff360_cashbox_closing_insert_guard() FROM PUBLIC,anon,authenticated,service_role;
CREATE TRIGGER ff360_closing_insert_guard BEFORE INSERT ON ff_private.ff360_cashbox_closings FOR EACH ROW EXECUTE FUNCTION ff_private.ff360_cashbox_closing_insert_guard();
DO $qa$
DECLARE u uuid:=gen_random_uuid();denied boolean;h int:=0;
BEGIN
 IF NOT ff_private.ff360_cashbox_finite_money(0) OR NOT ff_private.ff360_cashbox_finite_money(123.45) OR NOT ff_private.ff360_cashbox_finite_money(-12.25) THEN RAISE EXCEPTION 'valid money rejected';END IF;h:=h+1;
 IF ff_private.ff360_cashbox_finite_money(NULL) OR ff_private.ff360_cashbox_finite_money('NaN') OR ff_private.ff360_cashbox_finite_money('Infinity') OR ff_private.ff360_cashbox_finite_money(1.001) THEN RAISE EXCEPTION 'invalid money accepted';END IF;h:=h+1;
 denied:=false;BEGIN INSERT INTO ff_private.ff360_cashbox_opening_drafts(request_id,branch_id,desk_code,cashier_id,requested_by,business_date,shift_reference,proposed_opening_cash,evidence_reference) VALUES(u,u,'QA',u,u,current_date,'QA shift',10,'QA evidence');EXCEPTION WHEN insufficient_privilege THEN denied:=true;END;IF NOT denied THEN RAISE EXCEPTION 'unbound opening draft accepted';END IF;h:=h+1;
 denied:=false;BEGIN INSERT INTO ff_private.ff360_cashbox_shifts(opening_draft_id,branch_id,desk_code,cashier_id,business_date,opening_cash,approved_by,approval_ref) VALUES(u,u,'QA',u,current_date,10,u,'QA approval');EXCEPTION WHEN insufficient_privilege THEN denied:=true;END;IF NOT denied THEN RAISE EXCEPTION 'unbound shift accepted';END IF;h:=h+1;
 denied:=false;BEGIN INSERT INTO ff_private.ff360_cashbox_closings(request_id,shift_id,branch_id,closed_by,opening_cash,cash_collections,cash_refunds,wallet_net,bank_net,expected_cash,counted_cash,voucher_receipts,voucher_disbursements) VALUES(u,u,u,u,10,0,0,0,0,10,10,0,0);EXCEPTION WHEN insufficient_privilege THEN denied:=true;END;IF NOT denied THEN RAISE EXCEPTION 'unbound closing accepted';END IF;h:=h+1;
 IF (SELECT count(*) FROM pg_trigger WHERE tgname IN ('ff360_opening_draft_insert_guard','ff360_opening_draft_immutable','ff360_shift_actor_guard','ff360_closing_insert_guard') AND tgenabled='O')<>4 THEN RAISE EXCEPTION 'guard coverage mismatch';END IF;h:=h+1;
 IF EXISTS(SELECT 1 FROM unnest(ARRAY['anon','authenticated','service_role']) x WHERE has_function_privilege(x,'ff_private.ff360_cashbox_finite_money(numeric)','EXECUTE') OR has_function_privilege(x,'ff_private.ff360_cashbox_opening_draft_insert_guard()','EXECUTE') OR has_function_privilege(x,'ff_private.ff360_cashbox_shift_actor_guard()','EXECUTE') OR has_function_privilege(x,'ff_private.ff360_cashbox_closing_insert_guard()','EXECUTE')) THEN RAISE EXCEPTION 'unexpected client access';END IF;h:=h+1;
 IF EXISTS(SELECT 1 FROM ff_private.ff360_cashbox_opening_drafts) OR EXISTS(SELECT 1 FROM ff_private.ff360_cashbox_shifts) OR EXISTS(SELECT 1 FROM ff_private.ff360_cashbox_closings) OR NOT EXISTS(SELECT 1 FROM ff_private.ff360_financial_dev_gate WHERE singleton AND NOT enabled) THEN RAISE EXCEPTION 'unexpected rows or gate change';END IF;h:=h+1;
 IF h<>8 THEN RAISE EXCEPTION 'QA count mismatch';END IF;
END $qa$;

