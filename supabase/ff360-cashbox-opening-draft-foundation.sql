-- F7 / Decisions 42,46,65: prepare a cashbox opening request, not an opening balance.
-- Reuse current cashier desk and branch assignment. No ledger/cash movement or actual approval.
BEGIN;
CREATE TABLE ff_private.ff360_cashbox_opening_drafts (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
 request_id uuid NOT NULL UNIQUE,
 branch_id uuid NOT NULL REFERENCES public.ff_branches(id),
 desk_code text NOT NULL REFERENCES public.ff_luxe_cashier_desks(code),
 cashier_id uuid NOT NULL REFERENCES public.ff_profiles(user_id),
 requested_by uuid NOT NULL REFERENCES public.ff_profiles(user_id),
 business_date date NOT NULL,
 shift_reference text NOT NULL CHECK (length(shift_reference) BETWEEN 1 AND 80),
 proposed_opening_cash numeric(18,2) NOT NULL CHECK (proposed_opening_cash BETWEEN 0 AND 100000000000),
 evidence_reference text NOT NULL CHECK (length(evidence_reference) BETWEEN 1 AND 300),
 state text NOT NULL DEFAULT 'pending_approval' CHECK (state='pending_approval'),
 created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 UNIQUE(desk_code,business_date,shift_reference)
);
ALTER TABLE ff_private.ff360_cashbox_opening_drafts ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON ff_private.ff360_cashbox_opening_drafts FROM PUBLIC,anon,authenticated,service_role;
CREATE FUNCTION ff_private.ff360_cashbox_prepare_opening(p_request uuid,p_branch uuid,p_desk text,p_cashier uuid,p_day date,p_shift text,p_amount numeric,p_evidence text)
RETURNS jsonb LANGUAGE plpgsql SET search_path TO ''
AS $fn$
DECLARE actor uuid:=auth.uid(); prev ff_private.ff360_cashbox_opening_drafts%ROWTYPE; saved ff_private.ff360_cashbox_opening_drafts%ROWTYPE; shift_ref text:=btrim(p_shift); evidence_ref text:=btrim(p_evidence);
BEGIN
 IF p_branch IS NULL OR NOT ff_private.ff360_manager_context(p_branch) THEN RAISE EXCEPTION 'cashbox manager scope required' USING ERRCODE='42501';END IF;
 IF p_request IS NULL OR p_cashier IS NULL OR p_day IS NULL OR p_day>public.ff_business_date(now()) OR p_day<date '2020-01-01' OR p_amount IS NULL OR p_amount::text IN ('NaN','Infinity','-Infinity') OR p_amount NOT BETWEEN 0 AND 100000000000 OR p_amount<>round(p_amount,2) OR coalesce(length(shift_ref),0) NOT BETWEEN 1 AND 80 OR coalesce(length(evidence_ref),0) NOT BETWEEN 1 AND 300 THEN RAISE EXCEPTION 'explicit shift, amount and evidence required' USING ERRCODE='22023';END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended('ff360-cashbox-opening:'||p_request::text,0));
 SELECT * INTO prev FROM ff_private.ff360_cashbox_opening_drafts WHERE request_id=p_request;
 IF FOUND THEN
  IF ROW(prev.branch_id,prev.desk_code,prev.cashier_id,prev.requested_by,prev.business_date,prev.shift_reference,prev.proposed_opening_cash,prev.evidence_reference) IS DISTINCT FROM ROW(p_branch,p_desk,p_cashier,actor,p_day,shift_ref,p_amount,evidence_ref) THEN RAISE EXCEPTION 'opening request conflict' USING ERRCODE='23505';END IF;
  saved:=prev;
 ELSE
  IF NOT EXISTS(SELECT 1 FROM public.ff_luxe_cashier_desks d JOIN public.ff_luxe_cashier_staff_desks a ON a.desk_code=d.code JOIN public.ff_profiles p ON p.user_id=a.user_id WHERE d.code=p_desk AND d.branch_id=p_branch AND d.active AND p.user_id=p_cashier AND p.role='cashier' AND p.active) THEN RAISE EXCEPTION 'cashier desk assignment not verified' USING ERRCODE='42501';END IF;
  INSERT INTO ff_private.ff360_cashbox_opening_drafts(request_id,branch_id,desk_code,cashier_id,requested_by,business_date,shift_reference,proposed_opening_cash,evidence_reference)
  VALUES(p_request,p_branch,p_desk,p_cashier,actor,p_day,shift_ref,p_amount,evidence_ref) RETURNING * INTO saved;
 END IF;
 RETURN jsonb_build_object('id',saved.id,'state',saved.state,'branch_id',saved.branch_id,'desk_code',saved.desk_code,'business_date',saved.business_date,'shift_reference',saved.shift_reference,'proposed_opening_cash',saved.proposed_opening_cash,'financial_posting',false,'reused',prev.id IS NOT NULL);
END $fn$;
REVOKE ALL ON FUNCTION ff_private.ff360_cashbox_prepare_opening(uuid,uuid,text,uuid,date,text,numeric,text) FROM PUBLIC,anon,authenticated,service_role;
DO $qa$
DECLARE m uuid; ms uuid; c uuid; cs uuid; b uuid; b2 uuid; ca uuid; desk text; req uuid:=gen_random_uuid(); sh text:='QA-'||gen_random_uuid()::text; day date:=public.ff_business_date(now()); a jsonb; z jsonb; n bigint;
BEGIN
 SELECT count(*) INTO n FROM ff_private.ff360_cashbox_opening_drafts;
 SELECT p.user_id,se.id INTO m,ms FROM public.ff_profiles p JOIN auth.sessions se ON se.user_id=p.user_id WHERE p.role='manager' AND p.active AND (se.not_after IS NULL OR se.not_after>now()) ORDER BY se.created_at DESC LIMIT 1;
 SELECT p.user_id,se.id INTO c,cs FROM public.ff_profiles p JOIN auth.sessions se ON se.user_id=p.user_id WHERE p.role='customer_service' AND p.active AND (se.not_after IS NULL OR se.not_after>now()) ORDER BY se.created_at DESC LIMIT 1;
 SELECT d.branch_id,d.code,p.user_id INTO b,desk,ca FROM public.ff_luxe_cashier_desks d JOIN public.ff_luxe_cashier_staff_desks a ON a.desk_code=d.code JOIN public.ff_profiles p ON p.user_id=a.user_id WHERE d.active AND p.active AND p.role='cashier' AND ff_private.ff360_is_operating_branch(d.branch_id) ORDER BY d.code LIMIT 1;
 SELECT id INTO b2 FROM public.ff_branches WHERE code='khamseen' AND active;
 IF m IS NULL OR c IS NULL OR ca IS NULL OR b2 IS NULL THEN RAISE EXCEPTION 'fixture unavailable';END IF;
 BEGIN PERFORM ff_private.ff360_cashbox_prepare_opening(req,b,desk,ca,day,sh,0,'QA only');RAISE EXCEPTION 'anonymous accepted';EXCEPTION WHEN SQLSTATE '42501' THEN NULL;END;
 BEGIN
 PERFORM set_config('request.jwt.claim.sub',m::text,true);PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',m,'session_id',ms,'role','authenticated')::text,true);
 a:=ff_private.ff360_cashbox_prepare_opening(req,b,desk,ca,day,sh,125,'QA only');
 z:=ff_private.ff360_cashbox_prepare_opening(req,b,desk,ca,day,sh,125,'QA only');
 IF a->>'state' IS DISTINCT FROM 'pending_approval' OR a->>'financial_posting' IS DISTINCT FROM 'false' OR a->>'id' IS DISTINCT FROM z->>'id' OR z->>'reused' IS DISTINCT FROM 'true' THEN RAISE EXCEPTION 'opening idempotency failed';END IF;
 BEGIN PERFORM ff_private.ff360_cashbox_prepare_opening(req,b,desk,ca,day,sh,126,'QA only');RAISE EXCEPTION 'changed request accepted';EXCEPTION WHEN unique_violation THEN NULL;END;
 BEGIN PERFORM ff_private.ff360_cashbox_prepare_opening(gen_random_uuid(),b,desk,ca,day,sh,125,'QA only');RAISE EXCEPTION 'duplicate shift accepted';EXCEPTION WHEN unique_violation THEN NULL;END;
 BEGIN PERFORM ff_private.ff360_cashbox_prepare_opening(gen_random_uuid(),b,desk,ca,day,sh||'a',NULL,'QA only');RAISE EXCEPTION 'missing amount accepted';EXCEPTION WHEN SQLSTATE '22023' THEN NULL;END;
 BEGIN PERFORM ff_private.ff360_cashbox_prepare_opening(gen_random_uuid(),b,desk,ca,day,sh||'b',0,'');RAISE EXCEPTION 'missing evidence accepted';EXCEPTION WHEN SQLSTATE '22023' THEN NULL;END;
 BEGIN PERFORM ff_private.ff360_cashbox_prepare_opening(gen_random_uuid(),b,desk,ca,day,sh||'c',-1,'QA only');RAISE EXCEPTION 'negative amount accepted';EXCEPTION WHEN SQLSTATE '22023' THEN NULL;END;
 BEGIN PERFORM ff_private.ff360_cashbox_prepare_opening(gen_random_uuid(),b2,desk,ca,day,sh||'d',0,'QA only');RAISE EXCEPTION 'wrong branch accepted';EXCEPTION WHEN SQLSTATE '42501' THEN NULL;END;
 BEGIN PERFORM ff_private.ff360_cashbox_prepare_opening(gen_random_uuid(),b,desk,c,day,sh||'e',0,'QA only');RAISE EXCEPTION 'wrong cashier accepted';EXCEPTION WHEN SQLSTATE '42501' THEN NULL;END;
 PERFORM set_config('request.jwt.claim.sub',c::text,true);PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',c,'session_id',cs,'role','authenticated')::text,true);
 BEGIN PERFORM ff_private.ff360_cashbox_prepare_opening(gen_random_uuid(),b,desk,ca,day,sh||'f',0,'QA only');RAISE EXCEPTION 'non-manager accepted';EXCEPTION WHEN SQLSTATE '42501' THEN NULL;END;
 RAISE EXCEPTION USING ERRCODE='ZX001',MESSAGE='rollback fixtures';
 EXCEPTION WHEN SQLSTATE 'ZX001' THEN NULL;END;
 IF (SELECT count(*) FROM ff_private.ff360_cashbox_opening_drafts)<>n THEN RAISE EXCEPTION 'opening fixture residue';END IF;
 IF EXISTS(SELECT 1 FROM unnest(ARRAY['anon','authenticated','service_role']) r WHERE has_table_privilege(r,'ff_private.ff360_cashbox_opening_drafts','SELECT') OR has_table_privilege(r,'ff_private.ff360_cashbox_opening_drafts','INSERT') OR has_function_privilege(r,'ff_private.ff360_cashbox_prepare_opening(uuid,uuid,text,uuid,date,text,numeric,text)','EXECUTE')) THEN RAISE EXCEPTION 'unexpected access';END IF;
END $qa$;
COMMIT;
