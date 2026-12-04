-- Applied migration 20261204070020
-- F8 / FIN-02: physical count observation and stale-snapshot protection.
-- Append-only observation; never a stock adjustment, opening balance or accounting entry.
-- Private, disabled by existing inventory gate; no new privileges or public RPC.
CREATE TABLE ff_private.ff360_inventory_count_observations (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
 request_id uuid NOT NULL UNIQUE,
 request_hash text NOT NULL CHECK(request_hash ~ '^[0-9a-f]{64}$'),
 scope_branch_id uuid REFERENCES public.ff_branches(id),
 warehouse_id uuid NOT NULL REFERENCES ff_private.ff360_inventory_warehouses(id),
 material_id uuid NOT NULL REFERENCES ff_private.ff360_inventory_materials(id),
 opening_movement_id uuid NOT NULL REFERENCES ff_private.ff360_inventory_movements(id),
 count_reference text NOT NULL CHECK(length(btrim(count_reference)) BETWEEN 1 AND 160),
 count_kind text NOT NULL CHECK(count_kind IN ('daily','periodic','surprise')),
 unit_snapshot text NOT NULL CHECK(length(btrim(unit_snapshot)) BETWEEN 1 AND 40),
 book_quantity numeric(20,6) NOT NULL CHECK(book_quantity BETWEEN 0 AND 100000000000 AND book_quantity::text NOT IN ('NaN','Infinity','-Infinity')),
 counted_quantity numeric(20,6) NOT NULL CHECK(counted_quantity BETWEEN 0 AND 100000000000 AND counted_quantity::text NOT IN ('NaN','Infinity','-Infinity')),
 difference numeric(20,6) GENERATED ALWAYS AS (counted_quantity-book_quantity) STORED,
 book_updated_at timestamptz NOT NULL CHECK(isfinite(book_updated_at)),
 evidence_ref text NOT NULL CHECK(length(btrim(evidence_ref)) BETWEEN 5 AND 300),
 authorization_ref text NOT NULL CHECK(length(btrim(authorization_ref)) BETWEEN 5 AND 300),
 recorded_by uuid NOT NULL REFERENCES public.ff_profiles(user_id),
 recorded_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 business_date date NOT NULL DEFAULT public.ff_business_date(now()),
 environment text NOT NULL DEFAULT 'development' CHECK(environment='development'),
 UNIQUE(warehouse_id,material_id,count_reference)
);
ALTER TABLE ff_private.ff360_inventory_count_observations ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON ff_private.ff360_inventory_count_observations FROM PUBLIC,anon,authenticated,service_role;
CREATE FUNCTION ff_private.ff360_inventory_count_snapshot_guard() RETURNS trigger
LANGUAGE plpgsql SET search_path TO '' AS $fn$
DECLARE m ff_private.ff360_inventory_materials%ROWTYPE;w ff_private.ff360_inventory_warehouses%ROWTYPE;b ff_private.ff360_inventory_balances%ROWTYPE;
BEGIN
 IF NOT ff_private.ff360_manager_context(NEW.scope_branch_id) OR NEW.recorded_by IS DISTINCT FROM auth.uid() THEN RAISE EXCEPTION 'inventory count manager scope required' USING ERRCODE='42501';END IF;
 IF NOT EXISTS(SELECT 1 FROM ff_private.ff360_inventory_dev_gate WHERE singleton AND enabled AND acceptance_ref IS NOT NULL) THEN RAISE EXCEPTION 'inventory development gate disabled' USING ERRCODE='55000';END IF;
 SELECT * INTO m FROM ff_private.ff360_inventory_materials WHERE id=NEW.material_id AND active FOR SHARE;
 IF NOT FOUND OR m.base_unit IS DISTINCT FROM NEW.unit_snapshot THEN RAISE EXCEPTION 'active material and matching unit required' USING ERRCODE='22023';END IF;
 SELECT * INTO w FROM ff_private.ff360_inventory_warehouses WHERE id=NEW.warehouse_id AND active FOR SHARE;
 IF NOT FOUND OR (w.branch_id IS NOT NULL AND NOT ff_private.ff360_is_operating_branch(w.branch_id)) OR (NEW.scope_branch_id IS NOT NULL AND w.branch_id IS DISTINCT FROM NEW.scope_branch_id) THEN RAISE EXCEPTION 'warehouse outside count scope' USING ERRCODE='42501';END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended('ff360-inventory-balance:'||w.id::text||':'||m.id::text,0));
 SELECT * INTO b FROM ff_private.ff360_inventory_balances WHERE warehouse_id=w.id AND material_id=m.id FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'explicit approved opening required' USING ERRCODE='55000';END IF;
 IF b.quantity IS DISTINCT FROM NEW.book_quantity OR b.updated_at IS DISTINCT FROM NEW.book_updated_at OR b.opening_movement_id IS DISTINCT FROM NEW.opening_movement_id THEN RAISE EXCEPTION 'book snapshot changed; recount required' USING ERRCODE='40001';END IF;
 IF NOT EXISTS(SELECT 1 FROM ff_private.ff360_inventory_reconciliation r WHERE r.warehouse_id=w.id AND r.material_id=m.id AND r.consistent) THEN RAISE EXCEPTION 'book ledger reconciliation required' USING ERRCODE='55000';END IF;
 NEW.recorded_at:=clock_timestamp();NEW.business_date:=public.ff_business_date(NEW.recorded_at);
 RETURN NEW;
END $fn$;
REVOKE ALL ON FUNCTION ff_private.ff360_inventory_count_snapshot_guard() FROM PUBLIC,anon,authenticated,service_role;
CREATE TRIGGER ff360_inventory_count_snapshot_guard BEFORE INSERT ON ff_private.ff360_inventory_count_observations
FOR EACH ROW EXECUTE FUNCTION ff_private.ff360_inventory_count_snapshot_guard();
CREATE TRIGGER ff360_inventory_count_immutable BEFORE UPDATE OR DELETE ON ff_private.ff360_inventory_count_observations
FOR EACH ROW EXECUTE FUNCTION ff_private.ff360_financial_immutable();
CREATE FUNCTION ff_private.ff360_inventory_record_count_dev(p_request uuid,p_branch uuid,p_warehouse uuid,p_material uuid,p_kind text,p_ref text,p_expected_book numeric,p_book_updated_at timestamptz,p_actual numeric,p_evidence text,p_authorization text)
RETURNS uuid LANGUAGE plpgsql SET search_path TO '' AS $fn$
DECLARE old ff_private.ff360_inventory_count_observations%ROWTYPE;b ff_private.ff360_inventory_balances%ROWTYPE;m ff_private.ff360_inventory_materials%ROWTYPE;w ff_private.ff360_inventory_warehouses%ROWTYPE;k uuid;digest text;ref text:=btrim(p_ref);evidence text:=btrim(p_evidence);authorization_value text:=btrim(p_authorization);
BEGIN
 IF NOT ff_private.ff360_manager_context(p_branch) THEN RAISE EXCEPTION 'inventory count manager scope required' USING ERRCODE='42501';END IF;
 IF NOT EXISTS(SELECT 1 FROM ff_private.ff360_inventory_dev_gate WHERE singleton AND enabled AND acceptance_ref IS NOT NULL) THEN RAISE EXCEPTION 'inventory development gate disabled' USING ERRCODE='55000';END IF;
 IF p_request IS NULL OR p_warehouse IS NULL OR p_material IS NULL OR p_kind IS NULL OR p_kind NOT IN ('daily','periodic','surprise') OR p_book_updated_at IS NULL OR NOT isfinite(p_book_updated_at)
 OR p_expected_book IS NULL OR p_expected_book::text IN ('NaN','Infinity','-Infinity') OR p_expected_book NOT BETWEEN 0 AND 100000000000 OR p_expected_book<>round(p_expected_book,6)
 OR p_actual IS NULL OR p_actual::text IN ('NaN','Infinity','-Infinity') OR p_actual NOT BETWEEN 0 AND 100000000000 OR p_actual<>round(p_actual,6)
 OR coalesce(length(ref),0) NOT BETWEEN 1 AND 160 OR coalesce(length(evidence),0) NOT BETWEEN 5 AND 300 OR coalesce(length(authorization_value),0) NOT BETWEEN 5 AND 300 THEN RAISE EXCEPTION 'invalid count evidence or snapshot' USING ERRCODE='22023';END IF;
 digest:=encode(extensions.digest(jsonb_build_object('scope',p_branch,'warehouse',p_warehouse,'material',p_material,'kind',p_kind,'ref',ref,'book',p_expected_book,'book_epoch',extract(epoch from p_book_updated_at),'actual',p_actual,'evidence',evidence,'authorization',authorization_value)::text,'sha256'),'hex');
 PERFORM pg_advisory_xact_lock(hashtextextended('ff360-stock-count:'||p_request::text,0));
 SELECT * INTO old FROM ff_private.ff360_inventory_count_observations WHERE request_id=p_request;
 IF FOUND THEN
  IF old.recorded_by IS DISTINCT FROM auth.uid() OR old.request_hash IS DISTINCT FROM digest THEN RAISE EXCEPTION 'count request conflict' USING ERRCODE='23505';END IF;
  RETURN old.id;
 END IF;
 SELECT * INTO m FROM ff_private.ff360_inventory_materials WHERE id=p_material AND active FOR SHARE;
 IF NOT FOUND THEN RAISE EXCEPTION 'active material required' USING ERRCODE='22023';END IF;
 SELECT * INTO w FROM ff_private.ff360_inventory_warehouses WHERE id=p_warehouse AND active FOR SHARE;
 IF NOT FOUND OR (w.branch_id IS NOT NULL AND NOT ff_private.ff360_is_operating_branch(w.branch_id)) OR (p_branch IS NOT NULL AND w.branch_id IS DISTINCT FROM p_branch) THEN RAISE EXCEPTION 'warehouse outside count scope' USING ERRCODE='42501';END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended('ff360-inventory-balance:'||w.id::text||':'||m.id::text,0));
 SELECT * INTO b FROM ff_private.ff360_inventory_balances WHERE warehouse_id=w.id AND material_id=m.id FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'explicit approved opening required' USING ERRCODE='55000';END IF;
 INSERT INTO ff_private.ff360_inventory_count_observations(request_id,request_hash,scope_branch_id,warehouse_id,material_id,opening_movement_id,count_reference,count_kind,unit_snapshot,book_quantity,counted_quantity,book_updated_at,evidence_ref,authorization_ref,recorded_by)
 VALUES(p_request,digest,p_branch,w.id,m.id,b.opening_movement_id,ref,p_kind,m.base_unit,p_expected_book,p_actual,p_book_updated_at,evidence,authorization_value,auth.uid()) RETURNING id INTO k;
 RETURN k;
END $fn$;
REVOKE ALL ON FUNCTION ff_private.ff360_inventory_record_count_dev(uuid,uuid,uuid,uuid,text,text,numeric,timestamptz,numeric,text,text) FROM PUBLIC,anon,authenticated,service_role;
CREATE VIEW ff_private.ff360_inventory_count_review WITH (security_invoker=true) AS
SELECT id,warehouse_id,material_id,scope_branch_id,count_kind,count_reference,unit_snapshot,book_quantity,counted_quantity,difference,book_updated_at,recorded_at,business_date,
 CASE WHEN difference=0 THEN 'matched' ELSE 'variance_observed' END AS observation_status
FROM ff_private.ff360_inventory_count_observations;
REVOKE ALL ON ff_private.ff360_inventory_count_review FROM PUBLIC,anon,authenticated,service_role;
-- Fixture only; manager context simulated in SQL, all mutations including gate change rolled back.
DO $qa$
DECLARE actor_key uuid;session_key uuid;branch_key uuid;other_branch uuid;mat uuid;wh uuid;req uuid;cnt uuid;cnt2 uuid;book_at timestamptz;new_at timestamptz;before_gate boolean;prefix text:='QA-COUNT-'||gen_random_uuid()::text;hits integer:=0;rejected boolean;
BEGIN
 SELECT p.user_id,s.id INTO actor_key,session_key FROM public.ff_profiles p JOIN auth.sessions s ON s.user_id=p.user_id WHERE p.role='manager' AND p.active AND (s.not_after IS NULL OR s.not_after>now()) ORDER BY s.created_at DESC LIMIT 1;
 SELECT id INTO STRICT branch_key FROM public.ff_branches WHERE code='cairo' AND active;
 SELECT id INTO other_branch FROM public.ff_branches WHERE id<>branch_key AND ff_private.ff360_is_operating_branch(id) ORDER BY id LIMIT 1;
 SELECT enabled INTO STRICT before_gate FROM ff_private.ff360_inventory_dev_gate WHERE singleton;
 IF actor_key IS NULL OR other_branch IS NULL OR before_gate THEN RAISE EXCEPTION 'safe count fixture unavailable';END IF;
 rejected:=false;BEGIN PERFORM ff_private.ff360_inventory_record_count_dev(gen_random_uuid(),branch_key,gen_random_uuid(),gen_random_uuid(),'daily','QA',0,now(),0,'QA evidence','QA authorization');EXCEPTION WHEN insufficient_privilege THEN rejected:=true;END;
 IF NOT rejected THEN RAISE EXCEPTION 'unbound context accepted';END IF;hits:=hits+1;
 BEGIN
 PERFORM set_config('request.jwt.claim.sub',actor_key::text,true);PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',actor_key,'session_id',session_key,'role','authenticated')::text,true);
 rejected:=false;BEGIN PERFORM ff_private.ff360_inventory_record_count_dev(gen_random_uuid(),branch_key,gen_random_uuid(),gen_random_uuid(),'daily','QA',0,now(),0,'QA evidence','QA authorization');EXCEPTION WHEN object_not_in_prerequisite_state THEN rejected:=true;END;
 IF NOT rejected THEN RAISE EXCEPTION 'closed gate accepted';END IF;hits:=hits+1;
 UPDATE ff_private.ff360_inventory_dev_gate SET enabled=true,acceptance_ref='QA rollback only' WHERE singleton;
 INSERT INTO ff_private.ff360_inventory_materials(material_code,name,material_kind,base_unit,approval_ref) VALUES(upper(prefix),'QA count material','raw','kg','QA fixture only') RETURNING id INTO mat;
 INSERT INTO ff_private.ff360_inventory_warehouses(warehouse_code,name,warehouse_kind,branch_id,approval_ref) VALUES(upper(prefix),'QA count warehouse','branch',branch_key,'QA fixture only') RETURNING id INTO wh;
 rejected:=false;BEGIN PERFORM ff_private.ff360_inventory_record_count_dev(gen_random_uuid(),branch_key,wh,mat,'daily',prefix||'-NOOPEN',0,now(),0,'QA evidence','QA authorization');EXCEPTION WHEN object_not_in_prerequisite_state THEN rejected:=true;END;
 IF NOT rejected THEN RAISE EXCEPTION 'missing opening accepted';END IF;hits:=hits+1;
 PERFORM ff_private.ff360_inventory_move_dev(gen_random_uuid(),branch_key,'opening',mat,NULL,wh,10,prefix||'-OPEN','QA explicit opening','QA fixture only');
 SET CONSTRAINTS ALL IMMEDIATE;
 SELECT updated_at INTO STRICT book_at FROM ff_private.ff360_inventory_balances WHERE warehouse_id=wh AND material_id=mat;
 req:=gen_random_uuid();
 cnt:=ff_private.ff360_inventory_record_count_dev(req,branch_key,wh,mat,'daily',prefix||'-COUNT',10,book_at,8,'QA evidence','QA authorization');
 IF NOT EXISTS(SELECT 1 FROM ff_private.ff360_inventory_count_review WHERE id=cnt AND difference=-2 AND observation_status='variance_observed') OR NOT EXISTS(SELECT 1 FROM ff_private.ff360_inventory_balances WHERE warehouse_id=wh AND material_id=mat AND quantity=10) OR (SELECT count(*) FROM ff_private.ff360_inventory_movements WHERE material_id=mat)<>1 THEN RAISE EXCEPTION 'count changed stock or lost variance';END IF;hits:=hits+1;
 IF ff_private.ff360_inventory_record_count_dev(req,branch_key,wh,mat,'daily',prefix||'-COUNT',10,book_at,8,'QA evidence','QA authorization') IS DISTINCT FROM cnt THEN RAISE EXCEPTION 'replay mismatch';END IF;hits:=hits+1;
 rejected:=false;BEGIN PERFORM ff_private.ff360_inventory_record_count_dev(req,branch_key,wh,mat,'daily',prefix||'-COUNT',10,book_at,9,'QA evidence','QA authorization');EXCEPTION WHEN unique_violation THEN rejected:=true;END;
 IF NOT rejected THEN RAISE EXCEPTION 'changed replay accepted';END IF;hits:=hits+1;
 rejected:=false;BEGIN PERFORM ff_private.ff360_inventory_record_count_dev(gen_random_uuid(),other_branch,wh,mat,'daily',prefix||'-BRANCH',10,book_at,8,'QA evidence','QA authorization');EXCEPTION WHEN insufficient_privilege THEN rejected:=true;END;
 IF NOT rejected THEN RAISE EXCEPTION 'wrong branch accepted';END IF;hits:=hits+1;
 rejected:=false;BEGIN PERFORM ff_private.ff360_inventory_record_count_dev(gen_random_uuid(),branch_key,wh,mat,'daily',prefix||'-BADQTY',9,book_at,8,'QA evidence','QA authorization');EXCEPTION WHEN serialization_failure THEN rejected:=true;END;
 IF NOT rejected THEN RAISE EXCEPTION 'wrong book quantity accepted';END IF;hits:=hits+1;
 SET CONSTRAINTS ALL DEFERRED;
 PERFORM ff_private.ff360_inventory_move_dev(gen_random_uuid(),branch_key,'issue',mat,wh,NULL,2,prefix||'-ISSUE','QA issue only','QA fixture only');
 SET CONSTRAINTS ALL IMMEDIATE;
 SELECT updated_at INTO STRICT new_at FROM ff_private.ff360_inventory_balances WHERE warehouse_id=wh AND material_id=mat;
 rejected:=false;BEGIN PERFORM ff_private.ff360_inventory_record_count_dev(gen_random_uuid(),branch_key,wh,mat,'surprise',prefix||'-STALE',8,book_at,8,'QA evidence','QA authorization');EXCEPTION WHEN serialization_failure THEN rejected:=true;END;
 IF NOT rejected THEN RAISE EXCEPTION 'stale revision accepted';END IF;hits:=hits+1;
 cnt2:=ff_private.ff360_inventory_record_count_dev(gen_random_uuid(),branch_key,wh,mat,'surprise',prefix||'-NEW',8,new_at,8,'QA evidence','QA authorization');
 IF NOT EXISTS(SELECT 1 FROM ff_private.ff360_inventory_count_review WHERE id=cnt2 AND difference=0 AND observation_status='matched') THEN RAISE EXCEPTION 'matched observation absent';END IF;hits:=hits+1;
 rejected:=false;BEGIN UPDATE ff_private.ff360_inventory_count_observations SET counted_quantity=7 WHERE id=cnt;EXCEPTION WHEN object_not_in_prerequisite_state THEN rejected:=true;END;
 IF NOT rejected THEN RAISE EXCEPTION 'count rewrite accepted';END IF;hits:=hits+1;
 rejected:=false;BEGIN DELETE FROM ff_private.ff360_inventory_count_observations WHERE id=cnt;EXCEPTION WHEN object_not_in_prerequisite_state THEN rejected:=true;END;
 IF NOT rejected THEN RAISE EXCEPTION 'count delete accepted';END IF;hits:=hits+1;
 IF hits<>12 THEN RAISE EXCEPTION 'QA count mismatch';END IF;
 RAISE EXCEPTION USING ERRCODE='F8Q04',MESSAGE='fixture rollback';
 EXCEPTION WHEN SQLSTATE 'F8Q04' THEN NULL;END;
 IF EXISTS(SELECT 1 FROM ff_private.ff360_inventory_count_observations WHERE id IN(cnt,cnt2)) OR EXISTS(SELECT 1 FROM ff_private.ff360_inventory_materials WHERE id=mat) OR EXISTS(SELECT 1 FROM ff_private.ff360_inventory_warehouses WHERE id=wh) OR EXISTS(SELECT 1 FROM ff_private.ff360_inventory_movements WHERE material_id=mat) OR (SELECT enabled FROM ff_private.ff360_inventory_dev_gate WHERE singleton) IS DISTINCT FROM before_gate THEN RAISE EXCEPTION 'fixture residue';END IF;
 IF EXISTS(SELECT 1 FROM unnest(ARRAY['anon','authenticated','service_role']) r WHERE has_table_privilege(r,'ff_private.ff360_inventory_count_observations','SELECT,INSERT,UPDATE,DELETE') OR has_table_privilege(r,'ff_private.ff360_inventory_count_review','SELECT') OR has_function_privilege(r,'ff_private.ff360_inventory_record_count_dev(uuid,uuid,uuid,uuid,text,text,numeric,timestamptz,numeric,text,text)','EXECUTE')) THEN RAISE EXCEPTION 'unexpected client grant';END IF;
END $qa$;

