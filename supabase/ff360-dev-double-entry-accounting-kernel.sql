-- F8 development-only double-entry kernel. No real chart or opening balance is seeded.
BEGIN;
CREATE TABLE ff_private.ff360_gl_dev_gate(
 singleton boolean PRIMARY KEY DEFAULT true CHECK(singleton),
 enabled boolean NOT NULL DEFAULT false,
 acceptance_ref text,
 CHECK(NOT enabled OR (acceptance_ref IS NOT NULL AND length(btrim(acceptance_ref)) BETWEEN 5 AND 300))
);
INSERT INTO ff_private.ff360_gl_dev_gate(singleton,enabled) VALUES(true,false);
CREATE TABLE ff_private.ff360_gl_accounts(
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
 code text NOT NULL UNIQUE CHECK(code ~ '^[A-Z0-9][A-Z0-9._-]{1,39}$'),
 name text NOT NULL CHECK(length(btrim(name)) BETWEEN 1 AND 150),
 account_class text NOT NULL CHECK(account_class IN ('asset','liability','equity','revenue','expense')),
 active boolean NOT NULL DEFAULT true,
 approval_ref text NOT NULL CHECK(length(btrim(approval_ref)) BETWEEN 5 AND 300),
 created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 environment text NOT NULL DEFAULT 'development' CHECK(environment='development')
);
CREATE TABLE ff_private.ff360_gl_entries(
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
 request_id uuid NOT NULL UNIQUE,
 branch_id uuid NOT NULL REFERENCES public.ff_branches(id),
 business_date date NOT NULL,
 created_by uuid NOT NULL REFERENCES public.ff_profiles(user_id),
 created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 description text NOT NULL CHECK(length(btrim(description)) BETWEEN 5 AND 500),
 approval_ref text NOT NULL CHECK(length(btrim(approval_ref)) BETWEEN 5 AND 300),
 source_kind text NOT NULL CHECK(source_kind IN ('invoice','collection','refund','manual','reversal')),
 source_invoice_id uuid UNIQUE REFERENCES ff_private.ff360_pos_invoices(id),
 source_collection_id uuid UNIQUE REFERENCES ff_private.ff360_pos_collections(id),
 source_refund_id uuid UNIQUE REFERENCES ff_private.ff360_pos_refunds(id),
 manual_ref text,
 reversal_of uuid UNIQUE REFERENCES ff_private.ff360_gl_entries(id),
 request_hash text NOT NULL CHECK(request_hash ~ '^[0-9a-f]{64}$'),
 sealed boolean NOT NULL DEFAULT false,
 environment text NOT NULL DEFAULT 'development' CHECK(environment='development'),
 CHECK((source_kind='invoice' AND source_invoice_id IS NOT NULL AND source_collection_id IS NULL AND source_refund_id IS NULL AND manual_ref IS NULL AND reversal_of IS NULL)
 OR (source_kind='collection' AND source_invoice_id IS NULL AND source_collection_id IS NOT NULL AND source_refund_id IS NULL AND manual_ref IS NULL AND reversal_of IS NULL)
 OR (source_kind='refund' AND source_invoice_id IS NULL AND source_collection_id IS NULL AND source_refund_id IS NOT NULL AND manual_ref IS NULL AND reversal_of IS NULL)
 OR (source_kind='manual' AND source_invoice_id IS NULL AND source_collection_id IS NULL AND source_refund_id IS NULL AND manual_ref IS NOT NULL AND length(btrim(manual_ref)) BETWEEN 1 AND 160 AND reversal_of IS NULL)
 OR (source_kind='reversal' AND source_invoice_id IS NULL AND source_collection_id IS NULL AND source_refund_id IS NULL AND manual_ref IS NULL AND reversal_of IS NOT NULL)),
 UNIQUE(branch_id,manual_ref)
);
CREATE TABLE ff_private.ff360_gl_lines(
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
 entry_id uuid NOT NULL REFERENCES ff_private.ff360_gl_entries(id),
 line_no integer NOT NULL CHECK(line_no BETWEEN 1 AND 100),
 account_id uuid NOT NULL REFERENCES ff_private.ff360_gl_accounts(id),
 account_code_snapshot text NOT NULL,
 account_name_snapshot text NOT NULL,
 debit numeric(18,2) NOT NULL CHECK(debit>=0),
 credit numeric(18,2) NOT NULL CHECK(credit>=0),
 CHECK((debit>0 AND credit=0) OR (credit>0 AND debit=0)),
 UNIQUE(entry_id,line_no)
);
CREATE INDEX ff360_gl_entries_branch_date_idx ON ff_private.ff360_gl_entries(branch_id,business_date);
CREATE INDEX ff360_gl_lines_account_idx ON ff_private.ff360_gl_lines(account_id);
ALTER TABLE ff_private.ff360_gl_dev_gate ENABLE ROW LEVEL SECURITY;
ALTER TABLE ff_private.ff360_gl_accounts ENABLE ROW LEVEL SECURITY;
ALTER TABLE ff_private.ff360_gl_entries ENABLE ROW LEVEL SECURITY;
ALTER TABLE ff_private.ff360_gl_lines ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON ff_private.ff360_gl_dev_gate,ff_private.ff360_gl_accounts,ff_private.ff360_gl_entries,ff_private.ff360_gl_lines FROM PUBLIC,anon,authenticated,service_role;
CREATE FUNCTION ff_private.ff360_gl_dev_guard(p_branch uuid)
RETURNS void LANGUAGE plpgsql SET search_path TO ''
AS $fn$
BEGIN
 PERFORM ff_private.ff360_financial_dev_guard(p_branch);
 IF NOT EXISTS(SELECT 1 FROM ff_private.ff360_gl_dev_gate g WHERE g.singleton AND g.enabled AND g.acceptance_ref IS NOT NULL) THEN RAISE EXCEPTION 'accounting development gate disabled' USING ERRCODE='55000';END IF;
END $fn$;
CREATE FUNCTION ff_private.ff360_gl_entry_guard()
RETURNS trigger LANGUAGE plpgsql SET search_path TO ''
AS $fn$
BEGIN
 IF TG_OP='DELETE' THEN RAISE EXCEPTION 'journal entries cannot be deleted' USING ERRCODE='55000';END IF;
 IF OLD.sealed OR NOT NEW.sealed OR (to_jsonb(OLD)-'sealed') IS DISTINCT FROM (to_jsonb(NEW)-'sealed') THEN RAISE EXCEPTION 'journal entries are immutable except initial sealing' USING ERRCODE='55000';END IF;
 RETURN NEW;
END $fn$;
CREATE TRIGGER ff360_gl_entry_immutable BEFORE UPDATE OR DELETE ON ff_private.ff360_gl_entries FOR EACH ROW EXECUTE FUNCTION ff_private.ff360_gl_entry_guard();
CREATE FUNCTION ff_private.ff360_gl_line_guard()
RETURNS trigger LANGUAGE plpgsql SET search_path TO ''
AS $fn$
DECLARE is_sealed boolean;
BEGIN
 IF TG_OP<>'INSERT' THEN RAISE EXCEPTION 'journal lines cannot be altered or deleted' USING ERRCODE='55000';END IF;
 SELECT e.sealed INTO is_sealed FROM ff_private.ff360_gl_entries e WHERE e.id=NEW.entry_id FOR UPDATE;
 IF NOT FOUND OR is_sealed THEN RAISE EXCEPTION 'journal entry is sealed or unavailable' USING ERRCODE='55000';END IF;
 RETURN NEW;
END $fn$;
CREATE TRIGGER ff360_gl_line_immutable BEFORE INSERT OR UPDATE OR DELETE ON ff_private.ff360_gl_lines FOR EACH ROW EXECUTE FUNCTION ff_private.ff360_gl_line_guard();
CREATE FUNCTION ff_private.ff360_gl_validate_balance()
RETURNS trigger LANGUAGE plpgsql SET search_path TO ''
AS $fn$
DECLARE entry_key uuid; is_sealed boolean; n int; dr numeric;cr numeric;
BEGIN
 IF TG_TABLE_NAME='ff360_gl_entries' THEN entry_key:=NEW.id; ELSE entry_key:=NEW.entry_id;END IF;
 SELECT sealed INTO is_sealed FROM ff_private.ff360_gl_entries WHERE id=entry_key;
 SELECT count(*),coalesce(sum(debit),0),coalesce(sum(credit),0) INTO n,dr,cr FROM ff_private.ff360_gl_lines WHERE entry_id=entry_key;
 IF is_sealed IS DISTINCT FROM true OR n NOT BETWEEN 2 AND 100 OR dr<=0 OR dr<>cr THEN RAISE EXCEPTION 'journal entry must be sealed and balanced' USING ERRCODE='23514';END IF;
 RETURN NULL;
END $fn$;
CREATE CONSTRAINT TRIGGER ff360_gl_entry_balanced AFTER INSERT ON ff_private.ff360_gl_entries DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION ff_private.ff360_gl_validate_balance();
CREATE CONSTRAINT TRIGGER ff360_gl_line_balanced AFTER INSERT ON ff_private.ff360_gl_lines DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION ff_private.ff360_gl_validate_balance();
CREATE FUNCTION ff_private.ff360_gl_post_dev(p_request uuid,p_branch uuid,p_day date,p_kind text,p_source uuid,p_manual_ref text,p_description text,p_approval text,p_lines jsonb)
RETURNS uuid LANGUAGE plpgsql SET search_path TO ''
AS $fn$
DECLARE actor uuid:=auth.uid(); old ff_private.ff360_gl_entries%ROWTYPE; entry_key uuid; digest text; dr numeric;cr numeric; src_amount numeric; src_day date; ref text:=nullif(btrim(p_manual_ref),''); description_value text:=btrim(p_description); approval_value text:=btrim(p_approval);
BEGIN
 PERFORM ff_private.ff360_gl_dev_guard(p_branch);
 IF p_request IS NULL OR p_day IS NULL OR p_day>public.ff_business_date(now()) OR p_day<date '2020-01-01' OR p_kind IS NULL OR p_kind NOT IN ('invoice','collection','refund','manual') OR coalesce(length(description_value),0) NOT BETWEEN 5 AND 500 OR coalesce(length(approval_value),0) NOT BETWEEN 5 AND 300 OR jsonb_typeof(p_lines) IS DISTINCT FROM 'array' OR jsonb_array_length(p_lines) NOT BETWEEN 2 AND 100 OR octet_length(p_lines::text)>100000 THEN RAISE EXCEPTION 'invalid journal request' USING ERRCODE='22023';END IF;
 IF (p_kind='manual' AND (p_source IS NOT NULL OR coalesce(length(ref),0) NOT BETWEEN 1 AND 160)) OR (p_kind<>'manual' AND (p_source IS NULL OR ref IS NOT NULL)) THEN RAISE EXCEPTION 'journal source reference required' USING ERRCODE='22023';END IF;
 digest:=encode(extensions.digest(jsonb_build_object('branch',p_branch,'date',p_day,'kind',p_kind,'source',p_source,'manual_ref',ref,'description',description_value,'approval',approval_value,'lines',p_lines)::text,'sha256'),'hex');
 PERFORM pg_advisory_xact_lock(hashtextextended('ff360-gl:'||p_request::text,0));
 SELECT * INTO old FROM ff_private.ff360_gl_entries WHERE request_id=p_request;
 IF FOUND THEN
  IF old.created_by IS DISTINCT FROM actor OR old.request_hash IS DISTINCT FROM digest OR NOT old.sealed THEN RAISE EXCEPTION 'journal request conflict' USING ERRCODE='23505';END IF;
  RETURN old.id;
 END IF;
 IF p_kind='invoice' THEN SELECT i.total,i.business_date INTO src_amount,src_day FROM ff_private.ff360_pos_invoices i WHERE i.id=p_source AND i.branch_id=p_branch;
 ELSIF p_kind='collection' THEN SELECT c.amount,s.business_date INTO src_amount,src_day FROM ff_private.ff360_pos_collections c JOIN ff_private.ff360_cashbox_shifts s ON s.id=c.shift_id WHERE c.id=p_source AND c.branch_id=p_branch;
 ELSIF p_kind='refund' THEN SELECT r.amount,s.business_date INTO src_amount,src_day FROM ff_private.ff360_pos_refunds r JOIN ff_private.ff360_cashbox_shifts s ON s.id=r.shift_id WHERE r.id=p_source AND r.branch_id=p_branch;
 END IF;
 IF p_kind<>'manual' AND (src_amount IS NULL OR src_amount<=0 OR src_day IS DISTINCT FROM p_day) THEN RAISE EXCEPTION 'source amount/date not verified' USING ERRCODE='22023';END IF;
 IF EXISTS(SELECT 1 FROM jsonb_array_elements(p_lines) j WHERE jsonb_typeof(j) IS DISTINCT FROM 'object' OR jsonb_typeof(j->'account_id') IS DISTINCT FROM 'string' OR (j->>'account_id') !~ '^[0-9a-fA-F-]{36}$' OR jsonb_typeof(j->'debit') IS DISTINCT FROM 'number' OR jsonb_typeof(j->'credit') IS DISTINCT FROM 'number') THEN RAISE EXCEPTION 'invalid journal lines' USING ERRCODE='22023';END IF;
 IF EXISTS(SELECT 1 FROM jsonb_array_elements(p_lines) j WHERE (j->>'debit')::numeric NOT BETWEEN 0 AND 100000000000 OR (j->>'credit')::numeric NOT BETWEEN 0 AND 100000000000 OR (j->>'debit')::numeric<>round((j->>'debit')::numeric,2) OR (j->>'credit')::numeric<>round((j->>'credit')::numeric,2) OR NOT (((j->>'debit')::numeric>0 AND (j->>'credit')::numeric=0) OR ((j->>'credit')::numeric>0 AND (j->>'debit')::numeric=0))) THEN RAISE EXCEPTION 'invalid journal debit or credit' USING ERRCODE='22023';END IF;
 IF EXISTS(SELECT 1 FROM jsonb_array_elements(p_lines) j WHERE NOT EXISTS(SELECT 1 FROM ff_private.ff360_gl_accounts a WHERE a.id=(j->>'account_id')::uuid AND a.active)) THEN RAISE EXCEPTION 'approved active account required' USING ERRCODE='22023';END IF;
 SELECT sum((j->>'debit')::numeric),sum((j->>'credit')::numeric) INTO dr,cr FROM jsonb_array_elements(p_lines) j;
 IF dr<=0 OR dr<>cr OR (p_kind<>'manual' AND dr<>src_amount) THEN RAISE EXCEPTION 'unbalanced or unmatched journal' USING ERRCODE='22023';END IF;
 INSERT INTO ff_private.ff360_gl_entries(request_id,branch_id,business_date,created_by,description,approval_ref,source_kind,source_invoice_id,source_collection_id,source_refund_id,manual_ref,request_hash)
 VALUES(p_request,p_branch,p_day,actor,description_value,approval_value,p_kind,CASE WHEN p_kind='invoice' THEN p_source END,CASE WHEN p_kind='collection' THEN p_source END,CASE WHEN p_kind='refund' THEN p_source END,ref,digest) RETURNING id INTO entry_key;
 INSERT INTO ff_private.ff360_gl_lines(entry_id,line_no,account_id,account_code_snapshot,account_name_snapshot,debit,credit)
 SELECT entry_key,n,a.id,a.code,a.name,(j->>'debit')::numeric,(j->>'credit')::numeric FROM jsonb_array_elements(p_lines) WITH ORDINALITY e(j,n) JOIN ff_private.ff360_gl_accounts a ON a.id=(j->>'account_id')::uuid;
 UPDATE ff_private.ff360_gl_entries SET sealed=true WHERE id=entry_key;
 RETURN entry_key;
END $fn$;
CREATE FUNCTION ff_private.ff360_gl_reverse_dev(p_request uuid,p_branch uuid,p_entry uuid,p_day date,p_reason text,p_approval text)
RETURNS uuid LANGUAGE plpgsql SET search_path TO ''
AS $fn$
DECLARE e ff_private.ff360_gl_entries%ROWTYPE;old ff_private.ff360_gl_entries%ROWTYPE;entry_key uuid;digest text;reason_value text:=btrim(p_reason);approval_value text:=btrim(p_approval);
BEGIN
 PERFORM ff_private.ff360_gl_dev_guard(p_branch);
 IF p_request IS NULL OR p_entry IS NULL OR p_day IS NULL OR p_day>public.ff_business_date(now()) OR coalesce(length(reason_value),0) NOT BETWEEN 5 AND 500 OR coalesce(length(approval_value),0) NOT BETWEEN 5 AND 300 THEN RAISE EXCEPTION 'reversal reason, date and approval required' USING ERRCODE='22023';END IF;
 digest:=encode(extensions.digest(jsonb_build_object('branch',p_branch,'entry',p_entry,'day',p_day,'reason',reason_value,'approval',approval_value)::text,'sha256'),'hex');
 PERFORM pg_advisory_xact_lock(hashtextextended('ff360-gl:'||p_request::text,0));
 SELECT * INTO old FROM ff_private.ff360_gl_entries WHERE request_id=p_request;
 IF FOUND THEN
  IF old.created_by IS DISTINCT FROM auth.uid() OR old.request_hash IS DISTINCT FROM digest OR NOT old.sealed THEN RAISE EXCEPTION 'reversal request conflict' USING ERRCODE='23505';END IF;
  RETURN old.id;
 END IF;
 SELECT * INTO e FROM ff_private.ff360_gl_entries WHERE id=p_entry AND branch_id=p_branch AND sealed FOR UPDATE;
 IF NOT FOUND OR e.source_kind='reversal' OR p_day<e.business_date THEN RAISE EXCEPTION 'reversal source not eligible' USING ERRCODE='22023';END IF;
 INSERT INTO ff_private.ff360_gl_entries(request_id,branch_id,business_date,created_by,description,approval_ref,source_kind,reversal_of,request_hash)
 VALUES(p_request,p_branch,p_day,auth.uid(),reason_value,approval_value,'reversal',e.id,digest) RETURNING id INTO entry_key;
 INSERT INTO ff_private.ff360_gl_lines(entry_id,line_no,account_id,account_code_snapshot,account_name_snapshot,debit,credit)
 SELECT entry_key,line_no,account_id,account_code_snapshot,account_name_snapshot,credit,debit FROM ff_private.ff360_gl_lines WHERE entry_id=e.id ORDER BY line_no;
 UPDATE ff_private.ff360_gl_entries SET sealed=true WHERE id=entry_key;
 RETURN entry_key;
END $fn$;
REVOKE ALL ON FUNCTION ff_private.ff360_gl_dev_guard(uuid),ff_private.ff360_gl_entry_guard(),ff_private.ff360_gl_line_guard(),ff_private.ff360_gl_validate_balance(),ff_private.ff360_gl_post_dev(uuid,uuid,date,text,uuid,text,text,text,jsonb),ff_private.ff360_gl_reverse_dev(uuid,uuid,uuid,date,text,text) FROM PUBLIC,anon,authenticated,service_role;
DO $qa$
DECLARE m uuid;ms uuid;b uuid;b2 uuid; a1 uuid;a2 uuid;entry_key uuid;reverse_key uuid;req uuid:=gen_random_uuid();rev_req uuid:=gen_random_uuid();ls jsonb;dt date:=public.ff_business_date(now());bad_id uuid;
BEGIN
 SELECT p.user_id,s.id INTO m,ms FROM public.ff_profiles p JOIN auth.sessions s ON s.user_id=p.user_id WHERE p.role='manager' AND p.active AND (s.not_after IS NULL OR s.not_after>now()) ORDER BY s.created_at DESC LIMIT 1;
 SELECT id INTO STRICT b FROM public.ff_branches WHERE code='cairo' AND active;
 SELECT id INTO STRICT b2 FROM public.ff_branches WHERE code='sam_mall' AND active;
 IF m IS NULL THEN RAISE EXCEPTION 'fixture unavailable';END IF;
 BEGIN
 PERFORM set_config('request.jwt.claim.sub',m::text,true);PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',m,'session_id',ms,'role','authenticated')::text,true);
 UPDATE ff_private.ff360_financial_dev_gate SET enabled=true,acceptance_ref='QA rollback only' WHERE singleton;
 BEGIN PERFORM ff_private.ff360_gl_dev_guard(b);RAISE EXCEPTION 'disabled accounting gate bypassed';EXCEPTION WHEN SQLSTATE '55000' THEN NULL;END;
 UPDATE ff_private.ff360_gl_dev_gate SET enabled=true,acceptance_ref='QA rollback only' WHERE singleton;
 INSERT INTO ff_private.ff360_gl_accounts(code,name,account_class,approval_ref) VALUES('QA-CASH','QA cash','asset','QA approval') RETURNING id INTO a1;
 INSERT INTO ff_private.ff360_gl_accounts(code,name,account_class,approval_ref) VALUES('QA-REVENUE','QA revenue','revenue','QA approval') RETURNING id INTO a2;
 ls:=jsonb_build_array(jsonb_build_object('account_id',a1,'debit',1234,'credit',0),jsonb_build_object('account_id',a2,'debit',0,'credit',1234));
 entry_key:=ff_private.ff360_gl_post_dev(req,b,dt,'manual',NULL,'QA manual','QA balanced entry','QA approval',ls);
 IF entry_key IS DISTINCT FROM ff_private.ff360_gl_post_dev(req,b,dt,'manual',NULL,'QA manual','QA balanced entry','QA approval',ls) THEN RAISE EXCEPTION 'journal replay failed';END IF;
 BEGIN PERFORM ff_private.ff360_gl_post_dev(gen_random_uuid(),b,dt,'manual',NULL,'QA manual','QA balanced entry','QA approval',ls);RAISE EXCEPTION 'duplicate source accepted';EXCEPTION WHEN unique_violation THEN NULL;END;
 BEGIN PERFORM ff_private.ff360_gl_post_dev(gen_random_uuid(),b,dt,'manual',NULL,'QA invalid','QA unbalanced entry','QA approval',jsonb_set(ls,'{1,credit}','1233'));RAISE EXCEPTION 'unbalanced journal accepted';EXCEPTION WHEN SQLSTATE '22023' THEN NULL;END;
 BEGIN PERFORM ff_private.ff360_gl_post_dev(gen_random_uuid(),b,dt,'invoice',gen_random_uuid(),NULL,'QA missing source','QA approval',ls);RAISE EXCEPTION 'nonexistent invoice accepted';EXCEPTION WHEN SQLSTATE '22023' THEN NULL;END;
 BEGIN PERFORM ff_private.ff360_gl_reverse_dev(gen_random_uuid(),b2,entry_key,dt,'QA wrong branch','QA approval');RAISE EXCEPTION 'cross branch reversal accepted';EXCEPTION WHEN SQLSTATE '22023' THEN NULL;END;
 reverse_key:=ff_private.ff360_gl_reverse_dev(rev_req,b,entry_key,dt,'QA documented reversal','QA approval');
 IF reverse_key IS DISTINCT FROM ff_private.ff360_gl_reverse_dev(rev_req,b,entry_key,dt,'QA documented reversal','QA approval') OR EXISTS(SELECT 1 FROM ff_private.ff360_gl_lines x JOIN ff_private.ff360_gl_lines y ON y.entry_id=reverse_key AND y.line_no=x.line_no WHERE x.entry_id=entry_key AND (x.debit<>y.credit OR x.credit<>y.debit OR x.account_id<>y.account_id)) THEN RAISE EXCEPTION 'reversal mismatch';END IF;
 BEGIN PERFORM ff_private.ff360_gl_reverse_dev(gen_random_uuid(),b,entry_key,dt,'QA repeat reversal','QA approval');RAISE EXCEPTION 'duplicate reversal accepted';EXCEPTION WHEN unique_violation THEN NULL;END;
 BEGIN UPDATE ff_private.ff360_gl_lines SET debit=1 WHERE entry_id=entry_key AND line_no=1;RAISE EXCEPTION 'journal line mutable';EXCEPTION WHEN SQLSTATE '55000' THEN NULL;END;
 BEGIN INSERT INTO ff_private.ff360_gl_lines(entry_id,line_no,account_id,account_code_snapshot,account_name_snapshot,debit,credit) VALUES(entry_key,3,a1,'QA-CASH','QA cash',1,0);RAISE EXCEPTION 'sealed journal append accepted';EXCEPTION WHEN SQLSTATE '55000' THEN NULL;END;
 SET CONSTRAINTS ALL IMMEDIATE;
 BEGIN
 SET CONSTRAINTS ALL DEFERRED;
 INSERT INTO ff_private.ff360_gl_entries(request_id,branch_id,business_date,created_by,description,approval_ref,source_kind,manual_ref,request_hash) VALUES(gen_random_uuid(),b,dt,m,'QA unsealed','QA approval','manual','QA raw',repeat('0',64)) RETURNING id INTO bad_id;
 SET CONSTRAINTS ALL IMMEDIATE;
 RAISE EXCEPTION 'unbalanced direct insert accepted';
 EXCEPTION WHEN check_violation THEN NULL;END;
 RAISE EXCEPTION USING ERRCODE='ZX001',MESSAGE='rollback accounting fixtures';
 EXCEPTION WHEN SQLSTATE 'ZX001' THEN NULL;END;
 IF EXISTS(SELECT 1 FROM ff_private.ff360_gl_dev_gate WHERE enabled) OR EXISTS(SELECT 1 FROM ff_private.ff360_financial_dev_gate WHERE enabled) OR EXISTS(SELECT 1 FROM ff_private.ff360_gl_accounts) OR EXISTS(SELECT 1 FROM ff_private.ff360_gl_entries) OR EXISTS(SELECT 1 FROM ff_private.ff360_gl_lines) THEN RAISE EXCEPTION 'accounting fixture residue';END IF;
END $qa$;
COMMIT;