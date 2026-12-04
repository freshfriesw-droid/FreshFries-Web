-- F7: development-only partial refunds and audited cashbox closing.
-- No external refund sent, no ledger or stock posting, no activation.
BEGIN;
ALTER TABLE ff_private.ff360_cashbox_shifts DROP CONSTRAINT ff360_cashbox_shifts_state_check,
 ADD CONSTRAINT ff360_cashbox_shift_state_check CHECK(state IN ('open','closed'));
-- Existing unique indexes were intentionally all-open. Replace with one-open constraints.
DROP INDEX ff_private.ff360_cashbox_one_open_desk;
DROP INDEX ff_private.ff360_cashbox_one_open_cashier;
CREATE UNIQUE INDEX ff360_cashbox_one_open_desk ON ff_private.ff360_cashbox_shifts(desk_code) WHERE state='open';
CREATE UNIQUE INDEX ff360_cashbox_one_open_cashier ON ff_private.ff360_cashbox_shifts(cashier_id) WHERE state='open';
CREATE TABLE ff_private.ff360_pos_refunds(
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
 request_id uuid NOT NULL UNIQUE,
 collection_id uuid NOT NULL REFERENCES ff_private.ff360_pos_collections(id),
 invoice_id uuid NOT NULL REFERENCES ff_private.ff360_pos_invoices(id),
 shift_id uuid NOT NULL REFERENCES ff_private.ff360_cashbox_shifts(id),
 branch_id uuid NOT NULL REFERENCES public.ff_branches(id),
 approved_by uuid NOT NULL REFERENCES public.ff_profiles(user_id),
 refunded_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 amount numeric(18,2) NOT NULL CHECK(amount>0),
 method text NOT NULL CHECK(method IN ('cash','wallet','bank')),
 external_ref text,
 reason text NOT NULL CHECK(length(btrim(reason)) BETWEEN 5 AND 500),
 approval_ref text NOT NULL CHECK(length(btrim(approval_ref)) BETWEEN 5 AND 300),
 CHECK((method='cash' AND external_ref IS NULL) OR (method IN ('wallet','bank') AND external_ref IS NOT NULL AND length(btrim(external_ref)) BETWEEN 1 AND 160)),
 environment text NOT NULL DEFAULT 'development' CHECK(environment='development')
);
CREATE UNIQUE INDEX ff360_refund_external_reference_guard ON ff_private.ff360_pos_refunds(method,external_ref) WHERE external_ref IS NOT NULL;
CREATE INDEX ff360_refund_collection_idx ON ff_private.ff360_pos_refunds(collection_id);
CREATE TABLE ff_private.ff360_cashbox_closings(
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
 request_id uuid NOT NULL UNIQUE,
 shift_id uuid NOT NULL UNIQUE REFERENCES ff_private.ff360_cashbox_shifts(id),
 branch_id uuid NOT NULL REFERENCES public.ff_branches(id),
 closed_by uuid NOT NULL REFERENCES public.ff_profiles(user_id),
 closed_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 opening_cash numeric(18,2) NOT NULL,
 cash_collections numeric(18,2) NOT NULL CHECK(cash_collections>=0),
 cash_refunds numeric(18,2) NOT NULL CHECK(cash_refunds>=0),
 wallet_net numeric(18,2) NOT NULL,
 bank_net numeric(18,2) NOT NULL,
 expected_cash numeric(18,2) NOT NULL,
 counted_cash numeric(18,2) NOT NULL CHECK(counted_cash>=0),
 difference numeric(18,2) GENERATED ALWAYS AS (counted_cash-expected_cash) STORED,
 difference_reason text,
 CHECK(expected_cash=opening_cash+cash_collections-cash_refunds),
 CHECK(counted_cash=expected_cash OR (difference_reason IS NOT NULL AND length(btrim(difference_reason)) BETWEEN 5 AND 500)),
 environment text NOT NULL DEFAULT 'development' CHECK(environment='development')
);
ALTER TABLE ff_private.ff360_pos_refunds ENABLE ROW LEVEL SECURITY;
ALTER TABLE ff_private.ff360_cashbox_closings ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON ff_private.ff360_pos_refunds,ff_private.ff360_cashbox_closings FROM PUBLIC,anon,authenticated,service_role;
CREATE TRIGGER ff360_refund_immutable BEFORE UPDATE OR DELETE ON ff_private.ff360_pos_refunds FOR EACH ROW EXECUTE FUNCTION ff_private.ff360_financial_immutable();
CREATE TRIGGER ff360_closing_immutable BEFORE UPDATE OR DELETE ON ff_private.ff360_cashbox_closings FOR EACH ROW EXECUTE FUNCTION ff_private.ff360_financial_immutable();
CREATE FUNCTION ff_private.ff360_pos_refund_dev(p_request uuid,p_branch uuid,p_collection uuid,p_shift uuid,p_amount numeric,p_reason text,p_approval text,p_ref text DEFAULT NULL)
RETURNS uuid LANGUAGE plpgsql SET search_path TO ''
AS $fn$
DECLARE s ff_private.ff360_cashbox_shifts%ROWTYPE;c ff_private.ff360_pos_collections%ROWTYPE;r ff_private.ff360_pos_refunds%ROWTYPE; reason_value text:=btrim(p_reason); approval_value text:=btrim(p_approval); ref text:=nullif(btrim(p_ref),''); refunded numeric; invoice_key uuid;
BEGIN
 PERFORM ff_private.ff360_financial_dev_guard(p_branch);
 IF p_request IS NULL OR p_collection IS NULL OR p_shift IS NULL OR p_amount IS NULL OR p_amount::text IN ('NaN','Infinity','-Infinity') OR p_amount<=0 OR p_amount<>round(p_amount,2) OR coalesce(length(reason_value),0) NOT BETWEEN 5 AND 500 OR coalesce(length(approval_value),0) NOT BETWEEN 5 AND 300 THEN RAISE EXCEPTION 'refund amount, reason and approval required' USING ERRCODE='22023';END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended('ff360-refund:'||p_request::text,0));
 SELECT * INTO r FROM ff_private.ff360_pos_refunds WHERE request_id=p_request;
 IF FOUND THEN
  IF ROW(r.branch_id,r.collection_id,r.shift_id,r.amount,r.reason,r.approval_ref,r.external_ref,r.approved_by) IS DISTINCT FROM ROW(p_branch,p_collection,p_shift,p_amount,reason_value,approval_value,ref,auth.uid()) THEN RAISE EXCEPTION 'refund request conflict' USING ERRCODE='23505';END IF;
  RETURN r.id;
 END IF;
 SELECT * INTO s FROM ff_private.ff360_cashbox_shifts WHERE id=p_shift AND branch_id=p_branch AND state='open' FOR UPDATE;
 IF NOT FOUND OR s.business_date IS DISTINCT FROM public.ff_business_date(now()) THEN RAISE EXCEPTION 'open shift required' USING ERRCODE='55000';END IF;
 SELECT invoice_id INTO invoice_key FROM ff_private.ff360_pos_collections WHERE id=p_collection AND branch_id=p_branch;
 IF NOT FOUND THEN RAISE EXCEPTION 'original collection unavailable' USING ERRCODE='42501';END IF;
 PERFORM 1 FROM ff_private.ff360_pos_invoices WHERE id=invoice_key AND branch_id=p_branch FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'invoice unavailable' USING ERRCODE='42501';END IF;
 SELECT * INTO c FROM ff_private.ff360_pos_collections WHERE id=p_collection AND branch_id=p_branch FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'original collection unavailable' USING ERRCODE='42501';END IF;
 IF (c.method='cash' AND ref IS NOT NULL) OR (c.method<>'cash' AND coalesce(length(ref),0) NOT BETWEEN 1 AND 160) OR (ref IS NOT NULL AND ref=c.external_ref) THEN RAISE EXCEPTION 'refund transfer evidence required and must identify the refund' USING ERRCODE='22023';END IF;
 SELECT coalesce(sum(amount),0) INTO refunded FROM ff_private.ff360_pos_refunds WHERE collection_id=c.id;
 IF refunded+p_amount>c.amount THEN RAISE EXCEPTION 'refund exceeds original collection' USING ERRCODE='22023';END IF;
 INSERT INTO ff_private.ff360_pos_refunds(request_id,collection_id,invoice_id,shift_id,branch_id,approved_by,amount,method,external_ref,reason,approval_ref)
 VALUES(p_request,c.id,c.invoice_id,s.id,p_branch,auth.uid(),p_amount,c.method,ref,reason_value,approval_value) RETURNING * INTO r;
 RETURN r.id;
END $fn$;
CREATE FUNCTION ff_private.ff360_cashbox_close_dev(p_request uuid,p_branch uuid,p_shift uuid,p_counted numeric,p_reason text DEFAULT NULL)
RETURNS uuid LANGUAGE plpgsql SET search_path TO ''
AS $fn$
DECLARE s ff_private.ff360_cashbox_shifts%ROWTYPE;c ff_private.ff360_cashbox_closings%ROWTYPE;cash_in numeric;cash_out numeric;wallet_net numeric;bank_net numeric;expected numeric;reason_value text:=nullif(btrim(p_reason),'');
BEGIN
 PERFORM ff_private.ff360_financial_dev_guard(p_branch);
 IF p_request IS NULL OR p_shift IS NULL OR p_counted IS NULL OR p_counted::text IN ('NaN','Infinity','-Infinity') OR p_counted<0 OR p_counted<>round(p_counted,2) OR length(coalesce(reason_value,''))>500 THEN RAISE EXCEPTION 'explicit counted cash required' USING ERRCODE='22023';END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended('ff360-closing:'||p_request::text,0));
 SELECT * INTO c FROM ff_private.ff360_cashbox_closings WHERE request_id=p_request;
 IF FOUND THEN
  IF ROW(c.branch_id,c.shift_id,c.counted_cash,c.difference_reason,c.closed_by) IS DISTINCT FROM ROW(p_branch,p_shift,p_counted,reason_value,auth.uid()) THEN RAISE EXCEPTION 'closing request conflict' USING ERRCODE='23505';END IF;
  RETURN c.id;
 END IF;
 SELECT * INTO s FROM ff_private.ff360_cashbox_shifts WHERE id=p_shift AND branch_id=p_branch FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'shift unavailable' USING ERRCODE='42501';END IF;
 IF s.state<>'open' THEN RAISE EXCEPTION 'shift already closed' USING ERRCODE='55000';END IF;
 SELECT coalesce(sum(amount) FILTER(WHERE method='cash'),0),coalesce(sum(amount) FILTER(WHERE method='wallet'),0),coalesce(sum(amount) FILTER(WHERE method='bank'),0) INTO cash_in,wallet_net,bank_net FROM ff_private.ff360_pos_collections WHERE shift_id=s.id;
 SELECT coalesce(sum(amount) FILTER(WHERE method='cash'),0),wallet_net-coalesce(sum(amount) FILTER(WHERE method='wallet'),0),bank_net-coalesce(sum(amount) FILTER(WHERE method='bank'),0) INTO cash_out,wallet_net,bank_net FROM ff_private.ff360_pos_refunds WHERE shift_id=s.id;
 expected:=s.opening_cash+cash_in-cash_out;
 IF p_counted<>expected AND coalesce(length(reason_value),0)<5 THEN RAISE EXCEPTION 'cash discrepancy explanation required' USING ERRCODE='22023';END IF;
 INSERT INTO ff_private.ff360_cashbox_closings(request_id,shift_id,branch_id,closed_by,opening_cash,cash_collections,cash_refunds,wallet_net,bank_net,expected_cash,counted_cash,difference_reason)
 VALUES(p_request,s.id,p_branch,auth.uid(),s.opening_cash,cash_in,cash_out,wallet_net,bank_net,expected,p_counted,reason_value) RETURNING * INTO c;
 UPDATE ff_private.ff360_cashbox_shifts SET state='closed' WHERE id=s.id;
 RETURN c.id;
END $fn$;
REVOKE ALL ON FUNCTION ff_private.ff360_pos_refund_dev(uuid,uuid,uuid,uuid,numeric,text,text,text),ff_private.ff360_cashbox_close_dev(uuid,uuid,uuid,numeric,text) FROM PUBLIC,anon,authenticated,service_role;
DO $qa$
DECLARE m uuid;ms uuid;b uuid;ca uuid;desk text;opening uuid;shift uuid;draft uuid;inv uuid;cash_payment uuid;wallet_payment uuid;refund_id uuid;closing uuid;rows jsonb;v jsonb;refund_req uuid:=gen_random_uuid();close_req uuid:=gen_random_uuid();total numeric;half numeric;dt date:=public.ff_business_date(now());n bigint;
BEGIN
 SELECT count(*) INTO n FROM public.ff_orders;
 SELECT p.user_id,s.id INTO m,ms FROM public.ff_profiles p JOIN auth.sessions s ON s.user_id=p.user_id WHERE p.role='manager' AND p.active AND (s.not_after IS NULL OR s.not_after>now()) ORDER BY s.created_at DESC LIMIT 1;
 SELECT d.branch_id,d.code,p.user_id INTO b,desk,ca FROM public.ff_luxe_cashier_desks d JOIN public.ff_luxe_cashier_staff_desks a ON a.desk_code=d.code JOIN public.ff_profiles p ON p.user_id=a.user_id WHERE d.active AND p.active AND p.role='cashier' AND ff_private.ff360_is_operating_branch(d.branch_id) ORDER BY d.code LIMIT 1;
 IF m IS NULL OR ca IS NULL THEN RAISE EXCEPTION 'fixture unavailable';END IF;
 BEGIN
 PERFORM set_config('request.jwt.claim.sub',m::text,true);PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',m,'session_id',ms,'role','authenticated')::text,true);
 UPDATE ff_private.ff360_financial_dev_gate SET enabled=true,acceptance_ref='QA rollback only' WHERE singleton;
 v:=ff_private.ff360_cashbox_prepare_opening(gen_random_uuid(),b,desk,ca,dt,'QA-'||gen_random_uuid()::text,500,'QA evidence');opening:=(v->>'id')::uuid;
 shift:=ff_private.ff360_cashbox_open_dev_shift(b,opening,'QA approval');
 SELECT jsonb_build_array(jsonb_build_object('name',i.name,'qty',2,'price',i.price,'ff360_option_id',a.option_id,'ff360_sku',a.sku)) INTO STRICT rows FROM ff_private.ff360_menu_sync_map a JOIN public.ff_menu_items i ON i.id=a.luxe_item_id WHERE a.option_id='m1';
 v:=ff_private.ff360_pos_create_local_draft(gen_random_uuid(),b,rows);draft:=(v->>'id')::uuid;total:=(v->>'items_subtotal')::numeric;half:=total/2;
 inv:=ff_private.ff360_pos_issue_dev_invoice(gen_random_uuid(),b,draft,shift);
 cash_payment:=ff_private.ff360_pos_collect_dev(gen_random_uuid(),b,inv,shift,'cash',half);
 wallet_payment:=ff_private.ff360_pos_collect_dev(gen_random_uuid(),b,inv,shift,'wallet',half,'QA-COL-'||gen_random_uuid()::text);
 refund_id:=ff_private.ff360_pos_refund_dev(refund_req,b,cash_payment,shift,100,'QA return','QA approval');
 IF refund_id IS DISTINCT FROM ff_private.ff360_pos_refund_dev(refund_req,b,cash_payment,shift,100,'QA return','QA approval') THEN RAISE EXCEPTION 'refund replay failed';END IF;
 BEGIN PERFORM ff_private.ff360_pos_refund_dev(refund_req,b,cash_payment,shift,101,'QA return','QA approval');RAISE EXCEPTION 'changed refund replay accepted';EXCEPTION WHEN unique_violation THEN NULL;END;
 BEGIN PERFORM ff_private.ff360_pos_refund_dev(gen_random_uuid(),b,cash_payment,shift,half,'QA return','QA approval');RAISE EXCEPTION 'overrefund accepted';EXCEPTION WHEN SQLSTATE '22023' THEN NULL;END;
 BEGIN PERFORM ff_private.ff360_pos_refund_dev(gen_random_uuid(),b,wallet_payment,shift,100,'QA return','QA approval',NULL);RAISE EXCEPTION 'missing refund evidence accepted';EXCEPTION WHEN SQLSTATE '22023' THEN NULL;END;
 PERFORM ff_private.ff360_pos_refund_dev(gen_random_uuid(),b,wallet_payment,shift,200,'QA return','QA approval','QA-REF-'||gen_random_uuid()::text);
 BEGIN PERFORM ff_private.ff360_cashbox_close_dev(gen_random_uuid(),b,shift,500+half-100-5);RAISE EXCEPTION 'unexplained discrepancy accepted';EXCEPTION WHEN SQLSTATE '22023' THEN NULL;END;
 closing:=ff_private.ff360_cashbox_close_dev(close_req,b,shift,500+half-100-5,'QA counted shortage');
 IF NOT EXISTS(SELECT 1 FROM ff_private.ff360_cashbox_closings c WHERE c.id=closing AND c.expected_cash=500+half-100 AND c.difference=-5 AND c.wallet_net=half-200 AND c.bank_net=0) THEN RAISE EXCEPTION 'closing totals failed';END IF;
 IF closing IS DISTINCT FROM ff_private.ff360_cashbox_close_dev(close_req,b,shift,500+half-100-5,'QA counted shortage') THEN RAISE EXCEPTION 'closing replay failed';END IF;
 BEGIN PERFORM ff_private.ff360_cashbox_close_dev(gen_random_uuid(),b,shift,500+half-100);RAISE EXCEPTION 'second closing accepted';EXCEPTION WHEN SQLSTATE '55000' THEN NULL;END;
 BEGIN PERFORM ff_private.ff360_pos_collect_dev(gen_random_uuid(),b,inv,shift,'cash',1);RAISE EXCEPTION 'collection into closed shift accepted';EXCEPTION WHEN SQLSTATE '55000' THEN NULL;END;
 BEGIN PERFORM ff_private.ff360_pos_refund_dev(gen_random_uuid(),b,cash_payment,shift,1,'QA return','QA approval');RAISE EXCEPTION 'refund into closed shift accepted';EXCEPTION WHEN SQLSTATE '55000' THEN NULL;END;
 BEGIN UPDATE ff_private.ff360_pos_refunds SET amount=1 WHERE id=refund_id;RAISE EXCEPTION 'refund mutable';EXCEPTION WHEN SQLSTATE '55000' THEN NULL;END;
 BEGIN UPDATE ff_private.ff360_cashbox_closings SET counted_cash=1 WHERE id=closing;RAISE EXCEPTION 'closing mutable';EXCEPTION WHEN SQLSTATE '55000' THEN NULL;END;
 v:=ff_private.ff360_cashbox_prepare_opening(gen_random_uuid(),b,desk,ca,dt,'QA-'||gen_random_uuid()::text,0,'QA explicit zero evidence');
 PERFORM ff_private.ff360_cashbox_open_dev_shift(b,(v->>'id')::uuid,'QA approval');
 RAISE EXCEPTION USING ERRCODE='ZX001',MESSAGE='rollback all refund/closing fixtures';
 EXCEPTION WHEN SQLSTATE 'ZX001' THEN NULL;END;
 IF EXISTS(SELECT 1 FROM ff_private.ff360_financial_dev_gate WHERE enabled) OR EXISTS(SELECT 1 FROM ff_private.ff360_cashbox_shifts) OR EXISTS(SELECT 1 FROM ff_private.ff360_pos_invoices) OR EXISTS(SELECT 1 FROM ff_private.ff360_pos_collections) OR EXISTS(SELECT 1 FROM ff_private.ff360_pos_refunds) OR EXISTS(SELECT 1 FROM ff_private.ff360_cashbox_closings) OR (SELECT count(*) FROM public.ff_orders)<>n THEN RAISE EXCEPTION 'QA residue or enabled gate';END IF;
END $qa$;
COMMIT;
