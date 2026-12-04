-- Applied migration 20261204093141
-- F8, decision 39: versioned receipt lot/date evidence, not an inventory-lot balance.
-- Explicit lot dates and actual base quantity; no automatic expiry threshold, quarantine, allocation or stock posting.
CREATE TABLE ff_private.ff360_purchase_lot_evidence (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
 request_id uuid NOT NULL UNIQUE,
 request_hash text NOT NULL CHECK(request_hash ~ '^[0-9a-f]{64}$'),
 receipt_id uuid NOT NULL REFERENCES ff_private.ff360_purchase_receipts(id),
 scope_branch_id uuid REFERENCES public.ff_branches(id),
 warehouse_id uuid NOT NULL REFERENCES ff_private.ff360_inventory_warehouses(id),
 material_id uuid NOT NULL REFERENCES ff_private.ff360_inventory_materials(id),
 unit_snapshot text NOT NULL CHECK(length(btrim(unit_snapshot)) BETWEEN 1 AND 40),
 receipt_base_quantity numeric NOT NULL CHECK(receipt_base_quantity>0 AND receipt_base_quantity<=100000000000 AND receipt_base_quantity=round(receipt_base_quantity,6)),
 received_on date NOT NULL CHECK(isfinite(received_on)),
 lots jsonb NOT NULL CHECK(jsonb_typeof(lots)='array' AND jsonb_array_length(lots) BETWEEN 1 AND 1000),
 source_ref text NOT NULL CHECK(length(btrim(source_ref)) BETWEEN 5 AND 300),
 approval_ref text NOT NULL CHECK(length(btrim(approval_ref)) BETWEEN 5 AND 300),
 recorded_by uuid NOT NULL REFERENCES public.ff_profiles(user_id),
 recorded_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 supersedes uuid UNIQUE REFERENCES ff_private.ff360_purchase_lot_evidence(id),
 environment text NOT NULL DEFAULT 'development' CHECK(environment='development')
);
CREATE UNIQUE INDEX ff360_purchase_lot_initial ON ff_private.ff360_purchase_lot_evidence(receipt_id) WHERE supersedes IS NULL;
ALTER TABLE ff_private.ff360_purchase_lot_evidence ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON ff_private.ff360_purchase_lot_evidence FROM PUBLIC,anon,authenticated,service_role;
CREATE FUNCTION ff_private.ff360_canonical_receipt_lots(p_lots jsonb,p_quantity numeric,p_received_on date)
RETURNS jsonb LANGUAGE plpgsql IMMUTABLE SET search_path TO '' AS $fn$
DECLARE x jsonb;code text;q numeric;expiry date;production date;expiry_text text;production_text text;total numeric:=0;codes text[]:='{}';out_rows jsonb:='[]';normalized jsonb;
BEGIN
 IF jsonb_typeof(p_lots) IS DISTINCT FROM 'array' OR p_quantity IS NULL OR p_quantity::text IN ('NaN','Infinity','-Infinity') OR p_quantity<=0 OR p_quantity>100000000000 OR p_quantity<>round(p_quantity,6) OR p_received_on IS NULL OR NOT isfinite(p_received_on) THEN RAISE EXCEPTION 'invalid receipt lot input' USING ERRCODE='22023';END IF;
 IF jsonb_array_length(p_lots) NOT BETWEEN 1 AND 1000 OR octet_length(p_lots::text)>500000 THEN RAISE EXCEPTION 'invalid receipt lot size' USING ERRCODE='22023';END IF;
 FOR x IN SELECT value FROM jsonb_array_elements(p_lots) LOOP
  IF jsonb_typeof(x) IS DISTINCT FROM 'object' OR jsonb_typeof(x->'lot_code') IS DISTINCT FROM 'string' OR jsonb_typeof(x->'quantity') IS DISTINCT FROM 'number' OR jsonb_typeof(x->'expiry_on') IS DISTINCT FROM 'string' OR (x?'production_on' AND jsonb_typeof(x->'production_on') NOT IN ('null','string')) OR EXISTS(SELECT 1 FROM jsonb_object_keys(x) AS k WHERE k NOT IN ('lot_code','quantity','production_on','expiry_on')) THEN RAISE EXCEPTION 'invalid lot fields' USING ERRCODE='22023';END IF;
  code:=btrim(x->>'lot_code');q:=(x->>'quantity')::numeric;expiry_text:=x->>'expiry_on';production_text:=x->>'production_on';
  IF length(code) NOT BETWEEN 1 AND 120 OR code ~ '[[:cntrl:]]' OR code=ANY(codes) OR q<=0 OR q>100000000000 OR q<>round(q,6) OR expiry_text !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' OR (production_text IS NOT NULL AND production_text !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$') THEN RAISE EXCEPTION 'invalid or duplicate lot' USING ERRCODE='22023';END IF;
  BEGIN expiry:=expiry_text::date;production:=production_text::date;
  EXCEPTION WHEN datetime_field_overflow OR invalid_datetime_format THEN RAISE EXCEPTION 'invalid lot calendar date' USING ERRCODE='22023';END;
  IF NOT isfinite(expiry) OR (production IS NOT NULL AND (NOT isfinite(production) OR production>p_received_on OR production>expiry)) THEN RAISE EXCEPTION 'inconsistent lot dates' USING ERRCODE='22023';END IF;
  codes:=array_append(codes,code);total:=total+q;
  out_rows:=out_rows||jsonb_build_array(jsonb_build_object('lot_code',code,'quantity',trim_scale(q),'production_on',production_text,'expiry_on',expiry_text));
 END LOOP;
 IF total<>p_quantity THEN RAISE EXCEPTION 'lot quantities must equal actual received base quantity' USING ERRCODE='22023';END IF;
 SELECT jsonb_agg(value ORDER BY value->>'lot_code' COLLATE "C") INTO normalized FROM jsonb_array_elements(out_rows);
 RETURN normalized;
END $fn$;
REVOKE ALL ON FUNCTION ff_private.ff360_canonical_receipt_lots(jsonb,numeric,date) FROM PUBLIC,anon,authenticated,service_role;
CREATE FUNCTION ff_private.ff360_purchase_lot_hash(p_receipt uuid,p_branch uuid,p_warehouse uuid,p_material uuid,p_unit text,p_quantity numeric,p_received_on date,p_lots jsonb,p_source text,p_approval text,p_actor uuid,p_supersedes uuid)
RETURNS text LANGUAGE sql IMMUTABLE SET search_path TO '' AS $fn$
SELECT encode(extensions.digest(jsonb_build_object('receipt',p_receipt,'scope',p_branch,'warehouse',p_warehouse,'material',p_material,'unit',p_unit,'quantity',trim_scale(p_quantity),'received_on',p_received_on,'lots',p_lots,'source',btrim(p_source),'approval',btrim(p_approval),'actor',p_actor,'supersedes',p_supersedes)::text,'sha256'),'hex')
$fn$;
REVOKE ALL ON FUNCTION ff_private.ff360_purchase_lot_hash(uuid,uuid,uuid,uuid,text,numeric,date,jsonb,text,text,uuid,uuid) FROM PUBLIC,anon,authenticated,service_role;
CREATE FUNCTION ff_private.ff360_purchase_lot_guard() RETURNS trigger LANGUAGE plpgsql SET search_path TO '' AS $fn$
DECLARE r ff_private.ff360_purchase_receipts%ROWTYPE;l ff_private.ff360_purchase_order_lines%ROWTYPE;o ff_private.ff360_purchase_orders%ROWTYPE;m ff_private.ff360_inventory_movements%ROWTYPE;w ff_private.ff360_inventory_warehouses%ROWTYPE;prior ff_private.ff360_purchase_lot_evidence%ROWTYPE;canonical jsonb;
BEGIN
 PERFORM ff_private.ff360_purchase_dev_guard(NEW.scope_branch_id);
 IF NEW.recorded_by IS DISTINCT FROM auth.uid() THEN RAISE EXCEPTION 'lot evidence actor mismatch' USING ERRCODE='42501';END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended('ff360-lot-request:'||NEW.request_id::text,0));
 PERFORM pg_advisory_xact_lock(hashtextextended('ff360-lot-receipt:'||NEW.receipt_id::text,0));
 SELECT * INTO r FROM ff_private.ff360_purchase_receipts WHERE id=NEW.receipt_id;
 IF NOT FOUND THEN RAISE EXCEPTION 'receipt unavailable' USING ERRCODE='42501';END IF;
 SELECT * INTO STRICT l FROM ff_private.ff360_purchase_order_lines WHERE id=r.order_line_id;
 SELECT * INTO STRICT o FROM ff_private.ff360_purchase_orders WHERE id=l.order_id;
 SELECT * INTO STRICT m FROM ff_private.ff360_inventory_movements WHERE id=r.stock_movement_id;
 SELECT * INTO STRICT w FROM ff_private.ff360_inventory_warehouses WHERE id=o.warehouse_id;
 IF (w.branch_id IS NOT NULL AND NOT ff_private.ff360_is_operating_branch(w.branch_id)) OR (NEW.scope_branch_id IS NOT NULL AND w.branch_id IS DISTINCT FROM NEW.scope_branch_id) THEN RAISE EXCEPTION 'receipt outside authorized warehouse scope' USING ERRCODE='42501';END IF;
 IF ROW(NEW.warehouse_id,NEW.material_id,NEW.unit_snapshot,NEW.receipt_base_quantity,NEW.received_on) IS DISTINCT FROM ROW(o.warehouse_id,l.material_id,l.base_unit,r.received_base_quantity,(r.received_at AT TIME ZONE 'Asia/Aden')::date) OR m.movement_kind IS DISTINCT FROM 'receipt' OR m.to_warehouse_id IS DISTINCT FROM o.warehouse_id OR m.material_id IS DISTINCT FROM l.material_id OR m.unit_snapshot IS DISTINCT FROM l.base_unit OR m.quantity IS DISTINCT FROM r.received_base_quantity THEN RAISE EXCEPTION 'lot evidence differs from actual receipt' USING ERRCODE='23514';END IF;
 canonical:=ff_private.ff360_canonical_receipt_lots(NEW.lots,NEW.receipt_base_quantity,NEW.received_on);
 IF NEW.lots IS DISTINCT FROM canonical OR NEW.source_ref IS DISTINCT FROM btrim(NEW.source_ref) OR NEW.approval_ref IS DISTINCT FROM btrim(NEW.approval_ref) OR NEW.request_hash IS DISTINCT FROM ff_private.ff360_purchase_lot_hash(NEW.receipt_id,NEW.scope_branch_id,NEW.warehouse_id,NEW.material_id,NEW.unit_snapshot,NEW.receipt_base_quantity,NEW.received_on,canonical,NEW.source_ref,NEW.approval_ref,NEW.recorded_by,NEW.supersedes) THEN RAISE EXCEPTION 'lot evidence canonical hash mismatch' USING ERRCODE='23514';END IF;
 IF NEW.supersedes IS NOT NULL THEN
  SELECT * INTO prior FROM ff_private.ff360_purchase_lot_evidence WHERE id=NEW.supersedes FOR UPDATE;
  IF NOT FOUND OR prior.receipt_id IS DISTINCT FROM NEW.receipt_id OR EXISTS(SELECT 1 FROM ff_private.ff360_purchase_lot_evidence WHERE supersedes=prior.id) THEN RAISE EXCEPTION 'lot revision must supersede current same-receipt evidence' USING ERRCODE='22023';END IF;
 END IF;
 NEW.recorded_at:=clock_timestamp();RETURN NEW;
END $fn$;
REVOKE ALL ON FUNCTION ff_private.ff360_purchase_lot_guard() FROM PUBLIC,anon,authenticated,service_role;
CREATE TRIGGER ff360_purchase_lot_guard BEFORE INSERT ON ff_private.ff360_purchase_lot_evidence FOR EACH ROW EXECUTE FUNCTION ff_private.ff360_purchase_lot_guard();
CREATE TRIGGER ff360_purchase_lot_immutable BEFORE UPDATE OR DELETE ON ff_private.ff360_purchase_lot_evidence FOR EACH ROW EXECUTE FUNCTION ff_private.ff360_financial_immutable();
CREATE FUNCTION ff_private.ff360_record_purchase_lots_dev(p_request uuid,p_branch uuid,p_receipt uuid,p_lots jsonb,p_source text,p_approval text,p_supersedes uuid DEFAULT NULL)
RETURNS uuid LANGUAGE plpgsql SET search_path TO '' AS $fn$
DECLARE s record;canonical jsonb;digest text;actor uuid:=auth.uid();prior ff_private.ff360_purchase_lot_evidence%ROWTYPE;result uuid;
BEGIN
 PERFORM ff_private.ff360_purchase_dev_guard(p_branch);
 IF p_request IS NULL OR p_receipt IS NULL OR coalesce(length(btrim(p_source)),0) NOT BETWEEN 5 AND 300 OR coalesce(length(btrim(p_approval)),0) NOT BETWEEN 5 AND 300 THEN RAISE EXCEPTION 'explicit lot source and approval required' USING ERRCODE='22023';END IF;
 SELECT o.warehouse_id,l.material_id,l.base_unit,r.received_base_quantity,(r.received_at AT TIME ZONE 'Asia/Aden')::date AS received_on,w.branch_id INTO s
 FROM ff_private.ff360_purchase_receipts r JOIN ff_private.ff360_purchase_order_lines l ON l.id=r.order_line_id JOIN ff_private.ff360_purchase_orders o ON o.id=l.order_id JOIN ff_private.ff360_inventory_warehouses w ON w.id=o.warehouse_id WHERE r.id=p_receipt;
 IF NOT FOUND OR (s.branch_id IS NOT NULL AND NOT ff_private.ff360_is_operating_branch(s.branch_id)) OR (p_branch IS NOT NULL AND s.branch_id IS DISTINCT FROM p_branch) THEN RAISE EXCEPTION 'receipt outside scope' USING ERRCODE='42501';END IF;
 canonical:=ff_private.ff360_canonical_receipt_lots(p_lots,s.received_base_quantity,s.received_on);
 digest:=ff_private.ff360_purchase_lot_hash(p_receipt,p_branch,s.warehouse_id,s.material_id,s.base_unit,s.received_base_quantity,s.received_on,canonical,p_source,p_approval,actor,p_supersedes);
 PERFORM pg_advisory_xact_lock(hashtextextended('ff360-lot-request:'||p_request::text,0));
 SELECT * INTO prior FROM ff_private.ff360_purchase_lot_evidence WHERE request_id=p_request;
 IF FOUND THEN IF prior.recorded_by IS DISTINCT FROM actor OR prior.request_hash IS DISTINCT FROM digest THEN RAISE EXCEPTION 'lot evidence request conflict' USING ERRCODE='23505';END IF;RETURN prior.id;END IF;
 INSERT INTO ff_private.ff360_purchase_lot_evidence(request_id,request_hash,receipt_id,scope_branch_id,warehouse_id,material_id,unit_snapshot,receipt_base_quantity,received_on,lots,source_ref,approval_ref,recorded_by,supersedes)
 VALUES(p_request,digest,p_receipt,p_branch,s.warehouse_id,s.material_id,s.base_unit,s.received_base_quantity,s.received_on,canonical,btrim(p_source),btrim(p_approval),actor,p_supersedes) RETURNING id INTO result;
 RETURN result;
END $fn$;
REVOKE ALL ON FUNCTION ff_private.ff360_record_purchase_lots_dev(uuid,uuid,uuid,jsonb,text,text,uuid) FROM PUBLIC,anon,authenticated,service_role;
-- Evidence view: date relation at receipt only; not remaining stock or expiry alerts.
CREATE VIEW ff_private.ff360_purchase_lot_date_evidence WITH (security_invoker=true) AS
SELECT e.id AS evidence_id,e.receipt_id,e.warehouse_id,e.material_id,e.unit_snapshot,e.received_on,e.recorded_at,x->>'lot_code' AS lot_code,(x->>'quantity')::numeric AS received_lot_quantity,(x->>'production_on')::date AS production_on,(x->>'expiry_on')::date AS expiry_on,
 CASE WHEN (x->>'expiry_on')::date<e.received_on THEN 'before_receipt_day' WHEN (x->>'expiry_on')::date=e.received_on THEN 'same_receipt_day' ELSE 'after_receipt_day' END AS date_relation
FROM ff_private.ff360_purchase_lot_evidence e CROSS JOIN LATERAL jsonb_array_elements(e.lots) x
WHERE NOT EXISTS(SELECT 1 FROM ff_private.ff360_purchase_lot_evidence n WHERE n.supersedes=e.id);
REVOKE ALL ON ff_private.ff360_purchase_lot_date_evidence FROM PUBLIC,anon,authenticated,service_role;
DO $qa$
DECLARE j jsonb:='[{"lot_code":"B","quantity":3.125,"production_on":null,"expiry_on":"2027-01-01"},{"lot_code":" A ","quantity":2.875,"production_on":"2026-11-01","expiry_on":"2026-12-01"}]';v jsonb;denied boolean;h int:=0;u uuid:=gen_random_uuid();d date:='2026-12-04';bad jsonb;
BEGIN
 v:=ff_private.ff360_canonical_receipt_lots(j,6,d);
 IF v->0->>'lot_code'<>'A' OR v->1->>'lot_code'<>'B' OR (v->0->>'quantity')::numeric<>2.875 OR v->1->'production_on'<>'null'::jsonb THEN RAISE EXCEPTION 'canonical lot evidence mismatch';END IF;h:=h+1;
 IF v IS DISTINCT FROM ff_private.ff360_canonical_receipt_lots(jsonb_build_array(j->1,j->0),6.000000,d) THEN RAISE EXCEPTION 'canonical order mismatch';END IF;h:=h+1;
 FOR bad IN SELECT x FROM jsonb_array_elements(jsonb_build_array(
  jsonb_set(j,'{0,lot_code}','"A"'),jsonb_set(j,'{0,quantity}','3.124999'),jsonb_set(j,'{0,quantity}','0'),jsonb_set(j,'{0,expiry_on}','"2026-02-30"'),jsonb_set(j,'{0,production_on}','"2026-12-05"'),jsonb_set(j,'{1,production_on}','"2026-12-02"'),jsonb_set(j,'{0,quantity}','"NaN"'),jsonb_set(j,'{0,unexpected}','"private"')
 )) x LOOP
  denied:=false;BEGIN PERFORM ff_private.ff360_canonical_receipt_lots(bad,6,d);EXCEPTION WHEN invalid_parameter_value THEN denied:=true;END;
  IF NOT denied THEN RAISE EXCEPTION 'invalid lot fixture accepted';END IF;h:=h+1;
 END LOOP;
 IF ff_private.ff360_purchase_lot_hash(u,NULL,u,u,'kg',6,d,v,'QA source','QA approval',u,NULL) IS DISTINCT FROM ff_private.ff360_purchase_lot_hash(u,NULL,u,u,'kg',6.000000,d,v,' QA source ',' QA approval ',u,NULL) OR ff_private.ff360_purchase_lot_hash(u,NULL,u,u,'kg',6,d,v,'QA source','QA approval',u,NULL)=ff_private.ff360_purchase_lot_hash(u,NULL,u,u,'kg',6,d,v,'QA source','QA changed approval',u,NULL) THEN RAISE EXCEPTION 'lot hash not canonical or approval unbound';END IF;h:=h+1;
 denied:=false;BEGIN PERFORM ff_private.ff360_record_purchase_lots_dev(u,NULL,u,j,'QA source','QA approval',NULL);EXCEPTION WHEN insufficient_privilege THEN denied:=true;END;
 IF NOT denied THEN RAISE EXCEPTION 'unbound lot write accepted';END IF;h:=h+1;
 denied:=false;BEGIN INSERT INTO ff_private.ff360_purchase_lot_evidence(request_id,request_hash,receipt_id,warehouse_id,material_id,unit_snapshot,receipt_base_quantity,received_on,lots,source_ref,approval_ref,recorded_by) VALUES(u,repeat('0',64),u,u,u,'kg',6,d,v,'QA source','QA approval',u);EXCEPTION WHEN insufficient_privilege THEN denied:=true;END;
 IF NOT denied THEN RAISE EXCEPTION 'unbound direct lot write accepted';END IF;h:=h+1;
 IF EXISTS(SELECT 1 FROM unnest(ARRAY['anon','authenticated','service_role']) x WHERE has_table_privilege(x,'ff_private.ff360_purchase_lot_evidence','SELECT,INSERT,UPDATE,DELETE') OR has_table_privilege(x,'ff_private.ff360_purchase_lot_date_evidence','SELECT') OR has_function_privilege(x,'ff_private.ff360_record_purchase_lots_dev(uuid,uuid,uuid,jsonb,text,text,uuid)','EXECUTE') OR has_function_privilege(x,'ff_private.ff360_canonical_receipt_lots(jsonb,numeric,date)','EXECUTE')) THEN RAISE EXCEPTION 'unexpected client grant';END IF;h:=h+1;
 IF EXISTS(SELECT 1 FROM ff_private.ff360_purchase_lot_evidence) OR EXISTS(SELECT 1 FROM ff_private.ff360_purchase_lot_date_evidence) OR NOT EXISTS(SELECT 1 FROM ff_private.ff360_inventory_dev_gate WHERE singleton AND NOT enabled) THEN RAISE EXCEPTION 'unexpected lot or gate change';END IF;h:=h+1;
 IF h<>15 THEN RAISE EXCEPTION 'QA count mismatch';END IF;
END $qa$;

