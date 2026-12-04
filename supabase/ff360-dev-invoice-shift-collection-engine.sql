-- F7: internal invoice / shift / collection engine, DEVELOPMENT ONLY.
-- Gate remains disabled. No commercial posting, opening balance approval or client grant.
BEGIN;
CREATE TABLE ff_private.ff360_financial_dev_gate(
 singleton boolean PRIMARY KEY DEFAULT true CHECK(singleton),
 enabled boolean NOT NULL DEFAULT false,
 acceptance_ref text,
 CHECK(NOT enabled OR (acceptance_ref IS NOT NULL AND length(btrim(acceptance_ref)) BETWEEN 5 AND 300))
);
INSERT INTO ff_private.ff360_financial_dev_gate(singleton,enabled) VALUES(true,false);
CREATE TABLE ff_private.ff360_cashbox_shifts(
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
 opening_draft_id uuid NOT NULL UNIQUE REFERENCES ff_private.ff360_cashbox_opening_drafts(id),
 branch_id uuid NOT NULL REFERENCES public.ff_branches(id),
 desk_code text NOT NULL REFERENCES public.ff_luxe_cashier_desks(code),
 cashier_id uuid NOT NULL REFERENCES public.ff_profiles(user_id),
 business_date date NOT NULL,
 opening_cash numeric(18,2) NOT NULL CHECK(opening_cash>=0),
 approved_by uuid NOT NULL REFERENCES public.ff_profiles(user_id),
 approval_ref text NOT NULL CHECK(length(btrim(approval_ref)) BETWEEN 5 AND 300),
 opened_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 state text NOT NULL DEFAULT 'open' CHECK(state='open'),
 environment text NOT NULL DEFAULT 'development' CHECK(environment='development')
);
CREATE UNIQUE INDEX ff360_cashbox_one_open_desk ON ff_private.ff360_cashbox_shifts(desk_code);
CREATE UNIQUE INDEX ff360_cashbox_one_open_cashier ON ff_private.ff360_cashbox_shifts(cashier_id);
CREATE TABLE ff_private.ff360_pos_invoices(
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
 draft_id uuid NOT NULL UNIQUE REFERENCES ff_private.ff360_pos_drafts(id),
 request_id uuid NOT NULL UNIQUE,
 shift_id uuid NOT NULL REFERENCES ff_private.ff360_cashbox_shifts(id),
 branch_id uuid NOT NULL REFERENCES public.ff_branches(id),
 issued_by uuid NOT NULL REFERENCES public.ff_profiles(user_id),
 issued_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 business_date date NOT NULL,
 channel text NOT NULL CHECK(channel IN ('local','delivery','reservation')),
 technical_number text NOT NULL UNIQUE CHECK(technical_number ~ '^DEV-[0-9a-f-]{36}$'),
 items_subtotal numeric(18,2) NOT NULL CHECK(items_subtotal>=0),
 delivery_fee numeric(18,2) NOT NULL CHECK(delivery_fee>=0),
 total numeric(18,2) GENERATED ALWAYS AS (items_subtotal+delivery_fee) STORED,
 lines jsonb NOT NULL CHECK(jsonb_typeof(lines)='array' AND jsonb_array_length(lines) BETWEEN 1 AND 100),
 environment text NOT NULL DEFAULT 'development' CHECK(environment='development')
);
CREATE TABLE ff_private.ff360_pos_collections(
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
 request_id uuid NOT NULL UNIQUE,
 invoice_id uuid NOT NULL REFERENCES ff_private.ff360_pos_invoices(id),
 shift_id uuid NOT NULL REFERENCES ff_private.ff360_cashbox_shifts(id),
 branch_id uuid NOT NULL REFERENCES public.ff_branches(id),
 collected_by uuid NOT NULL REFERENCES public.ff_profiles(user_id),
 collected_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 method text NOT NULL CHECK(method IN ('cash','wallet','bank')),
 amount numeric(18,2) NOT NULL CHECK(amount>0),
 external_ref text,
 CHECK((method='cash' AND external_ref IS NULL) OR (method IN ('wallet','bank') AND external_ref IS NOT NULL AND length(btrim(external_ref)) BETWEEN 1 AND 160)),
 environment text NOT NULL DEFAULT 'development' CHECK(environment='development')
);
-- Duplicate external references across a single method are rejected conservatively for DEV only.
CREATE UNIQUE INDEX ff360_collection_external_reference_guard ON ff_private.ff360_pos_collections(method,external_ref) WHERE external_ref IS NOT NULL;
CREATE INDEX ff360_collection_invoice_idx ON ff_private.ff360_pos_collections(invoice_id);
ALTER TABLE ff_private.ff360_financial_dev_gate ENABLE ROW LEVEL SECURITY;
ALTER TABLE ff_private.ff360_cashbox_shifts ENABLE ROW LEVEL SECURITY;
ALTER TABLE ff_private.ff360_pos_invoices ENABLE ROW LEVEL SECURITY;
ALTER TABLE ff_private.ff360_pos_collections ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON ff_private.ff360_financial_dev_gate,ff_private.ff360_cashbox_shifts,ff_private.ff360_pos_invoices,ff_private.ff360_pos_collections FROM PUBLIC,anon,authenticated,service_role;
CREATE FUNCTION ff_private.ff360_financial_dev_guard(p_branch uuid)
RETURNS void LANGUAGE plpgsql SET search_path TO ''
AS $fn$
BEGIN
 IF p_branch IS NULL OR NOT ff_private.ff360_manager_context(p_branch) THEN RAISE EXCEPTION 'financial development manager scope required' USING ERRCODE='42501';END IF;
 IF NOT EXISTS(SELECT 1 FROM ff_private.ff360_financial_dev_gate g WHERE g.singleton AND g.enabled AND g.acceptance_ref IS NOT NULL) THEN RAISE EXCEPTION 'financial development gate disabled' USING ERRCODE='55000';END IF;
END $fn$;
CREATE FUNCTION ff_private.ff360_cashbox_open_dev_shift(p_branch uuid,p_opening uuid,p_approval_ref text)
RETURNS uuid LANGUAGE plpgsql SET search_path TO ''
AS $fn$
DECLARE d ff_private.ff360_cashbox_opening_drafts%ROWTYPE;s ff_private.ff360_cashbox_shifts%ROWTYPE; ref text:=btrim(p_approval_ref);
BEGIN
 PERFORM ff_private.ff360_financial_dev_guard(p_branch);
 IF ref IS NULL OR length(ref) NOT BETWEEN 5 AND 300 THEN RAISE EXCEPTION 'opening approval evidence required' USING ERRCODE='22023';END IF;
 SELECT * INTO d FROM ff_private.ff360_cashbox_opening_drafts WHERE id=p_opening AND branch_id=p_branch FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'opening proposal unavailable' USING ERRCODE='42501';END IF;
 SELECT * INTO s FROM ff_private.ff360_cashbox_shifts WHERE opening_draft_id=d.id;
 IF FOUND THEN
  IF s.approval_ref IS DISTINCT FROM ref OR s.approved_by IS DISTINCT FROM auth.uid() THEN RAISE EXCEPTION 'approval conflict' USING ERRCODE='23505';END IF;
  RETURN s.id;
 END IF;
 IF d.business_date IS DISTINCT FROM public.ff_business_date(now()) OR NOT EXISTS(SELECT 1 FROM public.ff_luxe_cashier_desks k JOIN public.ff_luxe_cashier_staff_desks a ON a.desk_code=k.code JOIN public.ff_profiles p ON p.user_id=a.user_id WHERE k.code=d.desk_code AND k.branch_id=p_branch AND k.active AND p.user_id=d.cashier_id AND p.active AND p.role='cashier') THEN RAISE EXCEPTION 'current cashier and shift scope not verified' USING ERRCODE='22023';END IF;
 INSERT INTO ff_private.ff360_cashbox_shifts(opening_draft_id,branch_id,desk_code,cashier_id,business_date,opening_cash,approved_by,approval_ref)
 VALUES(d.id,p_branch,d.desk_code,d.cashier_id,d.business_date,d.proposed_opening_cash,auth.uid(),ref) RETURNING * INTO s;
 RETURN s.id;
END $fn$;
CREATE FUNCTION ff_private.ff360_pos_issue_dev_invoice(p_request uuid,p_branch uuid,p_draft uuid,p_shift uuid)
RETURNS uuid LANGUAGE plpgsql SET search_path TO ''
AS $fn$
DECLARE d ff_private.ff360_pos_drafts%ROWTYPE;s ff_private.ff360_cashbox_shifts%ROWTYPE;i ff_private.ff360_pos_invoices%ROWTYPE;new_id uuid:=gen_random_uuid();h text;rows jsonb;linked jsonb;
BEGIN
 PERFORM ff_private.ff360_financial_dev_guard(p_branch);
 IF p_request IS NULL OR p_draft IS NULL OR p_shift IS NULL THEN RAISE EXCEPTION 'invoice request incomplete' USING ERRCODE='22023';END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended('ff360-invoice:'||p_request::text,0));
 SELECT * INTO i FROM ff_private.ff360_pos_invoices WHERE request_id=p_request;
 IF FOUND THEN
  IF ROW(i.branch_id,i.draft_id,i.shift_id,i.issued_by) IS DISTINCT FROM ROW(p_branch,p_draft,p_shift,auth.uid()) THEN RAISE EXCEPTION 'invoice request conflict' USING ERRCODE='23505';END IF;
  RETURN i.id;
 END IF;
 SELECT * INTO s FROM ff_private.ff360_cashbox_shifts WHERE id=p_shift AND branch_id=p_branch AND state='open' FOR UPDATE;
 IF NOT FOUND OR s.business_date IS DISTINCT FROM public.ff_business_date(now()) THEN RAISE EXCEPTION 'current open shift required' USING ERRCODE='55000';END IF;
 SELECT * INTO d FROM ff_private.ff360_pos_drafts WHERE id=p_draft AND branch_id=p_branch FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'sale draft unavailable' USING ERRCODE='42501';END IF;
 IF d.channel='local' THEN
  SELECT snapshot_hash INTO STRICT h FROM ff_private.ff360_menu_sync_state WHERE singleton FOR SHARE;
  IF h IS DISTINCT FROM d.catalog_hash THEN RAISE EXCEPTION 'catalog revision changed' USING ERRCODE='22023';END IF;
  SELECT jsonb_agg(jsonb_strip_nulls(jsonb_build_object('name',x->>'name','qty',x->'quantity','price',x->'unit_price','ff360_option_id',x->>'option_id','ff360_sku',x->>'sku','item_notes',x->>'notes','ff360_ref',x->>'meal_ref','ff360_addon_id',x->>'addon_id')) ORDER BY n) INTO rows FROM jsonb_array_elements(d.lines) WITH ORDINALITY e(x,n);
  IF ff_private.ff360_validate_menu_rows(rows,'priced')<>d.item_count THEN RAISE EXCEPTION 'local draft changed' USING ERRCODE='22023';END IF;
 ELSE
  linked:=ff_private.ff360_pos_create_linked_draft(d.request_id,p_branch,d.channel,coalesce(d.source_order_id,d.source_reservation_id));
  IF linked->>'id' IS DISTINCT FROM d.id::text OR linked->>'source_hash' IS DISTINCT FROM d.source_hash THEN RAISE EXCEPTION 'source snapshot changed' USING ERRCODE='22023';END IF;
 END IF;
 INSERT INTO ff_private.ff360_pos_invoices(id,draft_id,request_id,shift_id,branch_id,issued_by,business_date,channel,technical_number,items_subtotal,delivery_fee,lines)
 VALUES(new_id,d.id,p_request,s.id,p_branch,auth.uid(),s.business_date,d.channel,'DEV-'||new_id::text,d.items_subtotal,d.delivery_fee,d.lines);
 RETURN new_id;
END $fn$;
CREATE FUNCTION ff_private.ff360_pos_collect_dev(p_request uuid,p_branch uuid,p_invoice uuid,p_shift uuid,p_method text,p_amount numeric,p_ref text DEFAULT NULL)
RETURNS uuid LANGUAGE plpgsql SET search_path TO ''
AS $fn$
DECLARE s ff_private.ff360_cashbox_shifts%ROWTYPE;i ff_private.ff360_pos_invoices%ROWTYPE;c ff_private.ff360_pos_collections%ROWTYPE;paid numeric;ref text:=nullif(btrim(p_ref),'');
BEGIN
 PERFORM ff_private.ff360_financial_dev_guard(p_branch);
 IF p_request IS NULL OR p_invoice IS NULL OR p_shift IS NULL OR p_method IS NULL OR p_method NOT IN ('cash','wallet','bank') OR p_amount IS NULL OR p_amount::text IN ('NaN','Infinity','-Infinity') OR p_amount<=0 OR p_amount<>round(p_amount,2) OR (p_method='cash' AND ref IS NOT NULL) OR (p_method<>'cash' AND coalesce(length(ref),0) NOT BETWEEN 1 AND 160) THEN RAISE EXCEPTION 'invalid collection' USING ERRCODE='22023';END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended('ff360-collection:'||p_request::text,0));
 SELECT * INTO c FROM ff_private.ff360_pos_collections WHERE request_id=p_request;
 IF FOUND THEN
  IF ROW(c.branch_id,c.invoice_id,c.shift_id,c.method,c.amount,c.external_ref,c.collected_by) IS DISTINCT FROM ROW(p_branch,p_invoice,p_shift,p_method,p_amount,ref,auth.uid()) THEN RAISE EXCEPTION 'collection request conflict' USING ERRCODE='23505';END IF;
  RETURN c.id;
 END IF;
 -- Lock shift before invoice, consistent with issuance. Serialize all collections for an invoice.
 SELECT * INTO s FROM ff_private.ff360_cashbox_shifts WHERE id=p_shift AND branch_id=p_branch AND state='open' FOR UPDATE;
 IF NOT FOUND OR s.business_date IS DISTINCT FROM public.ff_business_date(now()) THEN RAISE EXCEPTION 'open shift required' USING ERRCODE='55000';END IF;
 SELECT * INTO i FROM ff_private.ff360_pos_invoices WHERE id=p_invoice AND branch_id=p_branch FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'invoice not available' USING ERRCODE='42501';END IF;
 SELECT coalesce(sum(amount),0) INTO paid FROM ff_private.ff360_pos_collections WHERE invoice_id=i.id;
 IF paid+p_amount>i.total THEN RAISE EXCEPTION 'collection exceeds invoice balance' USING ERRCODE='22023';END IF;
 INSERT INTO ff_private.ff360_pos_collections(request_id,invoice_id,shift_id,branch_id,collected_by,method,amount,external_ref)
 VALUES(p_request,i.id,s.id,p_branch,auth.uid(),p_method,p_amount,ref) RETURNING * INTO c;
 RETURN c.id;
END $fn$;
CREATE FUNCTION ff_private.ff360_financial_immutable()
RETURNS trigger LANGUAGE plpgsql SET search_path TO ''
AS $fn$ BEGIN RAISE EXCEPTION 'financial records are append only; use documented correction' USING ERRCODE='55000';END $fn$;
CREATE TRIGGER ff360_invoice_immutable BEFORE UPDATE OR DELETE ON ff_private.ff360_pos_invoices FOR EACH ROW EXECUTE FUNCTION ff_private.ff360_financial_immutable();
CREATE TRIGGER ff360_collection_immutable BEFORE UPDATE OR DELETE ON ff_private.ff360_pos_collections FOR EACH ROW EXECUTE FUNCTION ff_private.ff360_financial_immutable();
REVOKE ALL ON FUNCTION ff_private.ff360_financial_dev_guard(uuid),ff_private.ff360_cashbox_open_dev_shift(uuid,uuid,text),ff_private.ff360_pos_issue_dev_invoice(uuid,uuid,uuid,uuid),ff_private.ff360_pos_collect_dev(uuid,uuid,uuid,uuid,text,numeric,text),ff_private.ff360_financial_immutable() FROM PUBLIC,anon,authenticated,service_role;
DO $qa$
DECLARE m uuid;ms uuid;b uuid;b2 uuid;ca uuid;desk text;opening uuid;shift uuid;draft uuid;inv uuid;pay1 uuid;pay2 uuid;rows jsonb;v jsonb;req uuid:=gen_random_uuid();pr uuid:=gen_random_uuid();total numeric;dt date:=public.ff_business_date(now());initial_count bigint;
BEGIN
 SELECT count(*) INTO initial_count FROM public.ff_orders;
 SELECT p.user_id,s.id INTO m,ms FROM public.ff_profiles p JOIN auth.sessions s ON s.user_id=p.user_id WHERE p.role='manager' AND p.active AND (s.not_after IS NULL OR s.not_after>now()) ORDER BY s.created_at DESC LIMIT 1;
 SELECT d.branch_id,d.code,p.user_id INTO b,desk,ca FROM public.ff_luxe_cashier_desks d JOIN public.ff_luxe_cashier_staff_desks a ON a.desk_code=d.code JOIN public.ff_profiles p ON p.user_id=a.user_id WHERE d.active AND p.active AND p.role='cashier' AND ff_private.ff360_is_operating_branch(d.branch_id) ORDER BY d.code LIMIT 1;
 SELECT id INTO b2 FROM public.ff_branches WHERE active AND id<>b AND code IN ('cairo','sam_mall','khamseen') ORDER BY code LIMIT 1;
 IF m IS NULL OR ca IS NULL OR b2 IS NULL THEN RAISE EXCEPTION 'fixture unavailable';END IF;
 BEGIN
  PERFORM set_config('request.jwt.claim.sub',m::text,true);PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',m,'session_id',ms,'role','authenticated')::text,true);
  BEGIN PERFORM ff_private.ff360_financial_dev_guard(b);RAISE EXCEPTION 'disabled gate bypassed';EXCEPTION WHEN SQLSTATE '55000' THEN NULL;END;
  UPDATE ff_private.ff360_financial_dev_gate SET enabled=true,acceptance_ref='QA rollback only' WHERE singleton;
  v:=ff_private.ff360_cashbox_prepare_opening(gen_random_uuid(),b,desk,ca,dt,'QA-'||gen_random_uuid()::text,500,'QA evidence');opening:=(v->>'id')::uuid;
  shift:=ff_private.ff360_cashbox_open_dev_shift(b,opening,'QA approval');
  IF shift IS DISTINCT FROM ff_private.ff360_cashbox_open_dev_shift(b,opening,'QA approval') THEN RAISE EXCEPTION 'shift idempotency failed';END IF;
  SELECT jsonb_build_array(jsonb_build_object('name',i.name,'qty',2,'price',i.price,'ff360_option_id',a.option_id,'ff360_sku',a.sku)) INTO STRICT rows FROM ff_private.ff360_menu_sync_map a JOIN public.ff_menu_items i ON i.id=a.luxe_item_id WHERE a.option_id='m1';
  v:=ff_private.ff360_pos_create_local_draft(gen_random_uuid(),b,rows);draft:=(v->>'id')::uuid;total:=(v->>'items_subtotal')::numeric;
  inv:=ff_private.ff360_pos_issue_dev_invoice(req,b,draft,shift);
  IF inv IS DISTINCT FROM ff_private.ff360_pos_issue_dev_invoice(req,b,draft,shift) OR (SELECT i.total FROM ff_private.ff360_pos_invoices i WHERE i.id=inv) IS DISTINCT FROM total THEN RAISE EXCEPTION 'invoice issuance/idempotency failed';END IF;
  BEGIN PERFORM ff_private.ff360_pos_issue_dev_invoice(gen_random_uuid(),b,draft,shift);RAISE EXCEPTION 'duplicate invoice accepted';EXCEPTION WHEN unique_violation THEN NULL;END;
  pay1:=ff_private.ff360_pos_collect_dev(pr,b,inv,shift,'cash',total/2);
  IF pay1 IS DISTINCT FROM ff_private.ff360_pos_collect_dev(pr,b,inv,shift,'cash',total/2) THEN RAISE EXCEPTION 'collection replay failed';END IF;
  BEGIN PERFORM ff_private.ff360_pos_collect_dev(pr,b,inv,shift,'cash',total/2+1);RAISE EXCEPTION 'changed collection accepted';EXCEPTION WHEN unique_violation THEN NULL;END;
  BEGIN PERFORM ff_private.ff360_pos_collect_dev(gen_random_uuid(),b,inv,shift,'wallet',total/2,NULL);RAISE EXCEPTION 'missing transfer evidence accepted';EXCEPTION WHEN SQLSTATE '22023' THEN NULL;END;
  pay2:=ff_private.ff360_pos_collect_dev(gen_random_uuid(),b,inv,shift,'wallet',total/2,'QA-'||gen_random_uuid()::text);
  IF (SELECT sum(c.amount) FROM ff_private.ff360_pos_collections c WHERE c.invoice_id=inv) IS DISTINCT FROM total THEN RAISE EXCEPTION 'mixed payment mismatch';END IF;
  BEGIN PERFORM ff_private.ff360_pos_collect_dev(gen_random_uuid(),b,inv,shift,'cash',1);RAISE EXCEPTION 'overcollection accepted';EXCEPTION WHEN SQLSTATE '22023' THEN NULL;END;
  BEGIN PERFORM ff_private.ff360_pos_collect_dev(gen_random_uuid(),b2,inv,shift,'cash',1);RAISE EXCEPTION 'cross branch payment accepted';EXCEPTION WHEN SQLSTATE '55000' THEN NULL;END;
  BEGIN UPDATE ff_private.ff360_pos_invoices SET items_subtotal=1 WHERE id=inv;RAISE EXCEPTION 'invoice mutable';EXCEPTION WHEN SQLSTATE '55000' THEN NULL;END;
  BEGIN UPDATE ff_private.ff360_pos_collections SET amount=1 WHERE id=pay1;RAISE EXCEPTION 'collection mutable';EXCEPTION WHEN SQLSTATE '55000' THEN NULL;END;
  RAISE EXCEPTION USING ERRCODE='ZX001',MESSAGE='rollback financial QA';
 EXCEPTION WHEN SQLSTATE 'ZX001' THEN NULL;END;
 IF EXISTS(SELECT 1 FROM ff_private.ff360_financial_dev_gate WHERE enabled) OR EXISTS(SELECT 1 FROM ff_private.ff360_cashbox_shifts) OR EXISTS(SELECT 1 FROM ff_private.ff360_pos_invoices) OR EXISTS(SELECT 1 FROM ff_private.ff360_pos_collections) OR (SELECT count(*) FROM public.ff_orders)<>initial_count THEN RAISE EXCEPTION 'QA residue or enabled gate';END IF;
END $qa$;
COMMIT;
