-- Applied migration 20261204064123; statements recovered from migration history.
-- F8 / FIN-02 decisions 90,101: measured package quantities without assumed factors.
-- Existing fixed-factor requests, source linkage, price per ordered purchase unit and idempotency preserved.
-- No import of material master data, no persistent gate activation, no grants or commercial records.
-- Variable price per measured base unit is explicitly outside this migration.
ALTER TABLE ff_private.ff360_inventory_unit_conversions ADD COLUMN measurement_mode text NOT NULL DEFAULT 'fixed';
ALTER TABLE ff_private.ff360_inventory_unit_conversions ALTER COLUMN factor DROP NOT NULL;
ALTER TABLE ff_private.ff360_inventory_unit_conversions ADD CONSTRAINT ff360_conversion_mode_contract CHECK (
 (measurement_mode='fixed' AND factor IS NOT NULL AND factor>0 AND factor::text NOT IN ('NaN','Infinity','-Infinity'))
 OR (measurement_mode IN ('measured_count','measured_quantity') AND factor IS NULL)
);
ALTER TABLE ff_private.ff360_purchase_order_lines ADD COLUMN measurement_mode text NOT NULL DEFAULT 'fixed';
ALTER TABLE ff_private.ff360_purchase_order_lines ALTER COLUMN unit_factor DROP NOT NULL;
ALTER TABLE ff_private.ff360_purchase_order_lines ALTER COLUMN ordered_base_quantity DROP NOT NULL;
ALTER TABLE ff_private.ff360_purchase_order_lines ADD CONSTRAINT ff360_po_measurement_contract CHECK (
 ordered_quantity::text NOT IN ('NaN','Infinity','-Infinity') AND
 ((measurement_mode='fixed' AND unit_factor IS NOT NULL AND unit_factor>0 AND unit_factor::text NOT IN ('NaN','Infinity','-Infinity')
 AND ordered_base_quantity IS NOT NULL AND ordered_base_quantity=ordered_quantity*unit_factor AND ordered_base_quantity>0 AND ordered_base_quantity::text NOT IN ('NaN','Infinity','-Infinity'))
 OR (measurement_mode IN ('measured_count','measured_quantity') AND unit_factor IS NULL AND ordered_base_quantity IS NULL
 AND purchase_unit<>base_unit AND ordered_quantity=trunc(ordered_quantity)))
);
ALTER TABLE ff_private.ff360_purchase_receipts ADD COLUMN package_measurements jsonb;
ALTER TABLE ff_private.ff360_purchase_receipts ADD CONSTRAINT ff360_receipt_measurements_shape CHECK (
 CASE WHEN package_measurements IS NULL THEN true WHEN jsonb_typeof(package_measurements)='array' THEN jsonb_array_length(package_measurements) BETWEEN 1 AND 1000 ELSE false END
);
CREATE OR REPLACE FUNCTION ff_private.ff360_conversion_snapshot_guard()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
DECLARE actual text;
BEGIN
 SELECT base_unit INTO actual FROM ff_private.ff360_inventory_materials WHERE id=NEW.material_id FOR SHARE;
 IF NOT FOUND OR NEW.base_unit_snapshot IS DISTINCT FROM actual THEN
  RAISE EXCEPTION 'conversion base unit does not match material' USING ERRCODE='23514';
 END IF;
 IF (NEW.measurement_mode='fixed' AND (NEW.factor IS NULL OR NEW.factor::text IN ('NaN','Infinity','-Infinity') OR NEW.factor<=0)) OR (NEW.measurement_mode IN ('measured_count','measured_quantity') AND NEW.factor IS NOT NULL) OR NEW.measurement_mode NOT IN ('fixed','measured_count','measured_quantity') THEN
  RAISE EXCEPTION 'finite positive conversion factor required' USING ERRCODE='23514';
 END IF;
 RETURN NEW;
END $function$
;
CREATE FUNCTION ff_private.ff360_receipt_base_quantity(p_mode text,p_factor numeric,p_qty numeric,p_measurements jsonb)
RETURNS numeric LANGUAGE plpgsql IMMUTABLE SET search_path TO '' AS $fn$
DECLARE item jsonb; amount numeric; total numeric:=0;
BEGIN
 IF p_qty IS NULL OR p_qty::text IN ('NaN','Infinity','-Infinity') OR p_qty<=0 OR p_qty>1000000000 OR p_qty<>round(p_qty,6) THEN RAISE EXCEPTION 'invalid purchase quantity' USING ERRCODE='22023';END IF;
 IF p_mode='fixed' THEN
  IF p_measurements IS NOT NULL OR p_factor IS NULL OR p_factor::text IN ('NaN','Infinity','-Infinity') OR p_factor<=0 THEN RAISE EXCEPTION 'fixed conversion requires factor only' USING ERRCODE='22023';END IF;
  total:=p_qty*p_factor;
 ELSIF p_mode IN ('measured_count','measured_quantity') THEN
  IF p_factor IS NOT NULL OR p_qty<>trunc(p_qty) OR p_qty>1000 OR jsonb_typeof(p_measurements) IS DISTINCT FROM 'array' THEN RAISE EXCEPTION 'individual package measurements required' USING ERRCODE='22023';END IF;
  IF jsonb_array_length(p_measurements)<>p_qty THEN RAISE EXCEPTION 'package measurement count mismatch' USING ERRCODE='22023';END IF;
  FOR item IN SELECT value FROM jsonb_array_elements(p_measurements) LOOP
   IF jsonb_typeof(item) IS DISTINCT FROM 'number' THEN RAISE EXCEPTION 'numeric actual measurement required' USING ERRCODE='22023';END IF;
   amount:=(item#>>'{}')::numeric;
   IF amount<=0 OR amount>100000000000 OR amount<>round(amount,6) OR (p_mode='measured_count' AND amount<>trunc(amount)) THEN RAISE EXCEPTION 'invalid actual package measurement' USING ERRCODE='22023';END IF;
   total:=total+amount;
  END LOOP;
 ELSE RAISE EXCEPTION 'unknown measurement mode' USING ERRCODE='22023';END IF;
 IF total<=0 OR total>100000000000 OR total<>round(total,6) THEN RAISE EXCEPTION 'unsupported base quantity' USING ERRCODE='22023';END IF;
 RETURN total;
END $fn$;
REVOKE ALL ON FUNCTION ff_private.ff360_receipt_base_quantity(text,numeric,numeric,jsonb) FROM PUBLIC,anon,authenticated,service_role;
CREATE OR REPLACE FUNCTION ff_private.ff360_purchase_order_dev(p_request uuid, p_branch uuid, p_supplier uuid, p_warehouse uuid, p_ref text, p_approval text, p_lines jsonb)
 RETURNS uuid
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
DECLARE w ff_private.ff360_inventory_warehouses%ROWTYPE;m ff_private.ff360_inventory_materials%ROWTYPE;c ff_private.ff360_inventory_unit_conversions%ROWTYPE;old ff_private.ff360_purchase_orders%ROWTYPE;row_value record;factor numeric;mode_value text;qty numeric;price numeric;unit_value text;id_key uuid;digest text;ref text:=btrim(p_ref);approval text:=btrim(p_approval);
BEGIN
 PERFORM ff_private.ff360_purchase_dev_guard(p_branch);
 IF p_request IS NULL OR p_supplier IS NULL OR p_warehouse IS NULL OR coalesce(length(ref),0) NOT BETWEEN 1 AND 160 OR coalesce(length(approval),0) NOT BETWEEN 5 AND 300 OR jsonb_typeof(p_lines) IS DISTINCT FROM 'array' OR jsonb_array_length(p_lines) NOT BETWEEN 1 AND 100 OR octet_length(p_lines::text)>100000 THEN RAISE EXCEPTION 'invalid purchase authorization' USING ERRCODE='22023';END IF;
 digest:=encode(extensions.digest(jsonb_build_object('scope',p_branch,'supplier',p_supplier,'warehouse',p_warehouse,'ref',ref,'approval',approval,'lines',p_lines)::text,'sha256'),'hex');
 PERFORM pg_advisory_xact_lock(hashtextextended('ff360-purchase-order:'||p_request::text,0));
 SELECT * INTO old FROM ff_private.ff360_purchase_orders WHERE request_id=p_request;
 IF FOUND THEN IF old.approved_by IS DISTINCT FROM auth.uid() OR old.request_hash IS DISTINCT FROM digest THEN RAISE EXCEPTION 'purchase order request conflict' USING ERRCODE='23505';END IF;RETURN old.id;END IF;
 IF NOT EXISTS(SELECT 1 FROM ff_private.ff360_purchase_supplier_refs WHERE supplier_id=p_supplier AND verified AND verification_ref IS NOT NULL) THEN RAISE EXCEPTION 'supplier identity not verified' USING ERRCODE='22023';END IF;
 SELECT * INTO w FROM ff_private.ff360_inventory_warehouses WHERE id=p_warehouse AND active FOR SHARE;
 IF NOT FOUND OR w.branch_id IS DISTINCT FROM p_branch OR (w.branch_id IS NOT NULL AND NOT ff_private.ff360_is_operating_branch(w.branch_id)) THEN RAISE EXCEPTION 'warehouse outside order scope' USING ERRCODE='42501';END IF;
 INSERT INTO ff_private.ff360_purchase_orders(request_id,request_hash,supplier_id,warehouse_id,branch_id,order_reference,approval_ref,approved_by,business_date)
 VALUES(p_request,digest,p_supplier,p_warehouse,p_branch,ref,approval,auth.uid(),public.ff_business_date(now())) RETURNING id INTO id_key;
 FOR row_value IN SELECT j,n FROM jsonb_array_elements(p_lines) WITH ORDINALITY e(j,n) LOOP
 IF jsonb_typeof(row_value.j) IS DISTINCT FROM 'object' OR jsonb_typeof(row_value.j->'material_id') IS DISTINCT FROM 'string' OR jsonb_typeof(row_value.j->'unit') IS DISTINCT FROM 'string' OR jsonb_typeof(row_value.j->'qty') IS DISTINCT FROM 'number' OR jsonb_typeof(row_value.j->'unit_price') IS DISTINCT FROM 'number' THEN RAISE EXCEPTION 'invalid purchase line' USING ERRCODE='22023';END IF;
 SELECT * INTO m FROM ff_private.ff360_inventory_materials WHERE id=(row_value.j->>'material_id')::uuid AND active FOR SHARE;
 IF NOT FOUND THEN RAISE EXCEPTION 'material unavailable' USING ERRCODE='22023';END IF;
 qty:=(row_value.j->>'qty')::numeric;price:=(row_value.j->>'unit_price')::numeric;unit_value:=btrim(row_value.j->>'unit');
 IF qty<=0 OR qty>1000000000 OR qty<>round(qty,6) OR price<0 OR price>100000000000 OR price<>round(price,2) OR length(unit_value) NOT BETWEEN 1 AND 40 THEN RAISE EXCEPTION 'invalid purchase amount' USING ERRCODE='22023';END IF;
 factor:=1;mode_value:='fixed';
 IF unit_value<>m.base_unit THEN
 SELECT * INTO c FROM ff_private.ff360_inventory_unit_conversions WHERE material_id=m.id AND purchase_unit=unit_value AND base_unit_snapshot=m.base_unit FOR SHARE;
 IF NOT FOUND THEN RAISE EXCEPTION 'approved unit conversion required' USING ERRCODE='22023';END IF;factor:=c.factor;mode_value:=c.measurement_mode;END IF;
 IF (mode_value='fixed' AND (qty*factor<>round(qty*factor,6) OR qty*factor>100000000000)) OR (mode_value<>'fixed' AND qty<>trunc(qty)) THEN RAISE EXCEPTION 'unit conversion exceeds supported precision' USING ERRCODE='22023';END IF;
 INSERT INTO ff_private.ff360_purchase_order_lines(order_id,line_no,material_id,purchase_unit,base_unit,unit_factor,ordered_quantity,ordered_base_quantity,quoted_unit_price,measurement_mode)
 VALUES(id_key,row_value.n,m.id,unit_value,m.base_unit,factor,qty,qty*factor,price,mode_value);
 END LOOP;RETURN id_key;
END $function$
;
CREATE FUNCTION ff_private.ff360_purchase_receive_measured_dev(p_request uuid, p_branch uuid, p_line uuid, p_quantity numeric, p_ref text, p_evidence text, p_approval text, p_measurements jsonb)
 RETURNS uuid
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
DECLARE l ff_private.ff360_purchase_order_lines%ROWTYPE;o ff_private.ff360_purchase_orders%ROWTYPE;old ff_private.ff360_purchase_receipts%ROWTYPE;ref text:=btrim(p_ref);evidence text:=btrim(p_evidence);approval text:=btrim(p_approval);digest text;payload jsonb;received numeric;actual_base numeric;movement uuid;id_key uuid;
BEGIN
 PERFORM ff_private.ff360_purchase_dev_guard(p_branch);
 IF p_request IS NULL OR p_line IS NULL OR p_quantity IS NULL OR p_quantity::text IN ('NaN','Infinity','-Infinity') OR p_quantity<=0 OR p_quantity>1000000000 OR p_quantity<>round(p_quantity,6) OR coalesce(length(ref),0) NOT BETWEEN 1 AND 160 OR coalesce(length(evidence),0) NOT BETWEEN 5 AND 300 OR coalesce(length(approval),0) NOT BETWEEN 5 AND 300 THEN RAISE EXCEPTION 'invalid receipt evidence or quantity' USING ERRCODE='22023';END IF;
 payload:=jsonb_build_object('branch',p_branch,'line',p_line,'qty',p_quantity,'ref',ref,'evidence',evidence,'approval',approval);
 IF p_measurements IS NOT NULL THEN
  IF octet_length(p_measurements::text)>100000 THEN RAISE EXCEPTION 'measurement payload too large' USING ERRCODE='22023';END IF;
  payload:=payload||jsonb_build_object('package_measurements',p_measurements);
 END IF;
 digest:=encode(extensions.digest(payload::text,'sha256'),'hex');
 PERFORM pg_advisory_xact_lock(hashtextextended('ff360-purchase-receipt:'||p_request::text,0));
 SELECT * INTO old FROM ff_private.ff360_purchase_receipts WHERE request_id=p_request;
 IF FOUND THEN IF old.received_by IS DISTINCT FROM auth.uid() OR old.request_hash IS DISTINCT FROM digest THEN RAISE EXCEPTION 'receipt request conflict' USING ERRCODE='23505';END IF;RETURN old.id;END IF;
 SELECT * INTO l FROM ff_private.ff360_purchase_order_lines WHERE id=p_line FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'purchase line unavailable' USING ERRCODE='42501';END IF;
 SELECT * INTO o FROM ff_private.ff360_purchase_orders WHERE id=l.order_id AND branch_id IS NOT DISTINCT FROM p_branch;
 IF NOT FOUND THEN RAISE EXCEPTION 'purchase line outside branch scope' USING ERRCODE='42501';END IF;
 SELECT coalesce(sum(received_quantity),0) INTO received FROM ff_private.ff360_purchase_receipts WHERE order_line_id=l.id;
 IF received+p_quantity>l.ordered_quantity THEN RAISE EXCEPTION 'receipt exceeds authorized quantity or precision' USING ERRCODE='22023';END IF;
 IF NOT EXISTS(SELECT 1 FROM ff_private.ff360_inventory_materials WHERE id=l.material_id AND active AND base_unit=l.base_unit) THEN RAISE EXCEPTION 'material base unit changed' USING ERRCODE='22023';END IF;
 actual_base:=ff_private.ff360_receipt_base_quantity(l.measurement_mode,l.unit_factor,p_quantity,p_measurements);
 movement:=ff_private.ff360_inventory_move_dev(p_request,p_branch,'receipt',l.material_id,NULL,o.warehouse_id,actual_base,'PO-RECEIPT:'||p_request::text,'Receipt against authorized purchase',approval);
 INSERT INTO ff_private.ff360_purchase_receipts(request_id,request_hash,order_line_id,stock_movement_id,receipt_reference,received_quantity,received_base_quantity,evidence_ref,approval_ref,received_by,package_measurements)
 VALUES(p_request,digest,l.id,movement,ref,p_quantity,actual_base,evidence,approval,auth.uid(),p_measurements) RETURNING id INTO id_key;
 RETURN id_key;
END $function$
;
REVOKE ALL ON FUNCTION ff_private.ff360_purchase_receive_measured_dev(uuid,uuid,uuid,numeric,text,text,text,jsonb) FROM PUBLIC,anon,authenticated,service_role;
CREATE OR REPLACE FUNCTION ff_private.ff360_purchase_receive_dev(p_request uuid,p_branch uuid,p_line uuid,p_quantity numeric,p_ref text,p_evidence text,p_approval text)
RETURNS uuid LANGUAGE plpgsql SET search_path TO '' AS $fn$
BEGIN
 RETURN ff_private.ff360_purchase_receive_measured_dev(p_request,p_branch,p_line,p_quantity,p_ref,p_evidence,p_approval,NULL);
END $fn$;
CREATE OR REPLACE FUNCTION ff_private.ff360_purchase_validate_receipt_link()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
DECLARE r ff_private.ff360_purchase_receipts%ROWTYPE; m ff_private.ff360_inventory_movements%ROWTYPE; l ff_private.ff360_purchase_order_lines%ROWTYPE; o ff_private.ff360_purchase_orders%ROWTYPE; received numeric;expected_base numeric;
BEGIN
 IF TG_TABLE_NAME='ff360_inventory_movements' THEN
  IF NEW.source_ref NOT LIKE 'PO-RECEIPT:%' THEN RETURN NULL;END IF;
  SELECT * INTO r FROM ff_private.ff360_purchase_receipts WHERE stock_movement_id=NEW.id;
 ELSE
  SELECT * INTO r FROM ff_private.ff360_purchase_receipts WHERE id=NEW.id;
 END IF;
 IF NOT FOUND THEN RAISE EXCEPTION 'purchase receipt or stock movement missing' USING ERRCODE='23514';END IF;
 SELECT * INTO STRICT l FROM ff_private.ff360_purchase_order_lines WHERE id=r.order_line_id;
 SELECT * INTO STRICT o FROM ff_private.ff360_purchase_orders WHERE id=l.order_id;
 SELECT * INTO STRICT m FROM ff_private.ff360_inventory_movements WHERE id=r.stock_movement_id;
 SELECT sum(received_quantity) INTO received FROM ff_private.ff360_purchase_receipts WHERE order_line_id=l.id;
 BEGIN expected_base:=ff_private.ff360_receipt_base_quantity(l.measurement_mode,l.unit_factor,r.received_quantity,r.package_measurements);
 EXCEPTION WHEN invalid_parameter_value THEN RAISE EXCEPTION 'invalid receipt measurement snapshot' USING ERRCODE='23514';END;
 IF m.movement_kind IS DISTINCT FROM 'receipt' OR m.request_id IS DISTINCT FROM r.request_id OR m.source_ref IS DISTINCT FROM 'PO-RECEIPT:'||r.request_id::text
 OR m.scope_branch_id IS DISTINCT FROM o.branch_id OR m.material_id IS DISTINCT FROM l.material_id OR m.from_warehouse_id IS NOT NULL OR m.to_warehouse_id IS DISTINCT FROM o.warehouse_id
 OR m.unit_snapshot IS DISTINCT FROM l.base_unit OR m.quantity IS DISTINCT FROM r.received_base_quantity OR r.received_base_quantity IS DISTINCT FROM expected_base
 OR m.created_by IS DISTINCT FROM r.received_by OR m.approval_ref IS DISTINCT FROM r.approval_ref OR received>l.ordered_quantity THEN
 RAISE EXCEPTION 'purchase receipt and stock movement mismatch' USING ERRCODE='23514';END IF;
 RETURN NULL;
END $function$
;
-- Synthetic fixture; uses existing authorized manager context as SQL role simulation only.
-- Gate change and all test data are local to the rolled-back subtransaction, never committed.
DO $qa$
DECLARE manager_key uuid;session_key uuid;branch_key uuid;sup uuid;mat uuid;wh uuid;po uuid;line_key uuid;fixed_line uuid;receipt_key uuid;second_key uuid;fixed_key uuid;request_key uuid;invoice_key uuid;prefix text:='QA-MEASURE-'||gen_random_uuid()::text;payload jsonb;rejected boolean;hits integer:=0;before_gate boolean;
BEGIN
 SELECT p.user_id,s.id INTO manager_key,session_key FROM public.ff_profiles p JOIN auth.sessions s ON s.user_id=p.user_id WHERE p.role='manager' AND p.active AND (s.not_after IS NULL OR s.not_after>now()) ORDER BY s.created_at DESC LIMIT 1;
 SELECT id INTO STRICT branch_key FROM public.ff_branches WHERE code='cairo' AND active;
 SELECT r.supplier_id INTO sup FROM ff_private.ff360_purchase_supplier_refs r JOIN ff_private.ff360_supplier_sync_state s ON s.singleton WHERE r.verified AND r.source_present AND r.source_revision=s.revision AND s.revision=s.requested_revision AND r.master_data->>'relationship_status'='نشط' ORDER BY r.supplier_id LIMIT 1;
 SELECT enabled INTO STRICT before_gate FROM ff_private.ff360_inventory_dev_gate WHERE singleton;
 IF manager_key IS NULL OR sup IS NULL OR before_gate THEN RAISE EXCEPTION 'safe development fixture unavailable';END IF;
 BEGIN
 PERFORM set_config('request.jwt.claim.sub',manager_key::text,true);
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',manager_key,'session_id',session_key,'role','authenticated')::text,true);
 UPDATE ff_private.ff360_inventory_dev_gate SET enabled=true,acceptance_ref='QA rollback only' WHERE singleton;
 INSERT INTO ff_private.ff360_inventory_materials(material_code,name,material_kind,base_unit,approval_ref) VALUES(upper(prefix),'QA measured package','raw','piece','QA fixture only') RETURNING id INTO mat;
 INSERT INTO ff_private.ff360_inventory_warehouses(warehouse_code,name,warehouse_kind,branch_id,approval_ref) VALUES(upper(prefix),'QA measured warehouse','branch',branch_key,'QA fixture only') RETURNING id INTO wh;
 INSERT INTO ff_private.ff360_inventory_unit_conversions(material_id,purchase_unit,base_unit_snapshot,factor,approval_ref,measurement_mode) VALUES(mat,'carton','piece',NULL,'QA fixture only','measured_count');
 INSERT INTO ff_private.ff360_inventory_unit_conversions(material_id,purchase_unit,base_unit_snapshot,factor,approval_ref) VALUES(mat,'pack','piece',5,'QA fixture only');
 PERFORM ff_private.ff360_inventory_move_dev(gen_random_uuid(),branch_key,'opening',mat,NULL,wh,0,prefix||'-OPEN','QA explicit opening','QA fixture only');
 SET CONSTRAINTS ALL IMMEDIATE;
 SET CONSTRAINTS ALL DEFERRED;
 rejected:=false;
 BEGIN PERFORM ff_private.ff360_purchase_order_dev(gen_random_uuid(),branch_key,sup,wh,prefix||'-BAD','QA fixture only',jsonb_build_array(jsonb_build_object('material_id',mat,'unit','carton','qty',1.5,'unit_price',100)));EXCEPTION WHEN invalid_parameter_value THEN rejected:=true;END;
 IF NOT rejected THEN RAISE EXCEPTION 'fractional carton order accepted';END IF;hits:=hits+1;
 payload:=jsonb_build_array(jsonb_build_object('material_id',mat,'unit','carton','qty',3,'unit_price',100),jsonb_build_object('material_id',mat,'unit','pack','qty',2,'unit_price',50));
 po:=ff_private.ff360_purchase_order_dev(gen_random_uuid(),branch_key,sup,wh,prefix||'-PO','QA fixture only',payload);
 SELECT id INTO STRICT line_key FROM ff_private.ff360_purchase_order_lines WHERE order_id=po AND measurement_mode='measured_count' AND unit_factor IS NULL AND ordered_base_quantity IS NULL;
 SELECT id INTO STRICT fixed_line FROM ff_private.ff360_purchase_order_lines WHERE order_id=po AND measurement_mode='fixed' AND unit_factor=5 AND ordered_base_quantity=10;
 hits:=hits+1;
 rejected:=false;
 BEGIN PERFORM ff_private.ff360_purchase_receive_dev(gen_random_uuid(),branch_key,line_key,1,prefix||'-MISSING','QA evidence','QA fixture only');EXCEPTION WHEN invalid_parameter_value THEN rejected:=true;END;
 IF NOT rejected THEN RAISE EXCEPTION 'unmeasured carton accepted';END IF;hits:=hits+1;
 rejected:=false;
 BEGIN PERFORM ff_private.ff360_purchase_receive_measured_dev(gen_random_uuid(),branch_key,line_key,2,prefix||'-WRONG','QA evidence','QA fixture only','[8]'::jsonb);EXCEPTION WHEN invalid_parameter_value THEN rejected:=true;END;
 IF NOT rejected THEN RAISE EXCEPTION 'wrong package count accepted';END IF;hits:=hits+1;
 rejected:=false;
 BEGIN PERFORM ff_private.ff360_purchase_receive_measured_dev(gen_random_uuid(),branch_key,line_key,1,prefix||'-FRACTION','QA evidence','QA fixture only','[8.5]'::jsonb);EXCEPTION WHEN invalid_parameter_value THEN rejected:=true;END;
 IF NOT rejected THEN RAISE EXCEPTION 'fractional count accepted';END IF;hits:=hits+1;
 request_key:=gen_random_uuid();
 receipt_key:=ff_private.ff360_purchase_receive_measured_dev(request_key,branch_key,line_key,2,prefix||'-R1','QA evidence','QA fixture only','[8,9]'::jsonb);
 SET CONSTRAINTS ALL IMMEDIATE;
 IF NOT EXISTS(SELECT 1 FROM ff_private.ff360_purchase_receipts WHERE id=receipt_key AND received_base_quantity=17 AND package_measurements='[8,9]'::jsonb) OR NOT EXISTS(SELECT 1 FROM ff_private.ff360_inventory_balances WHERE warehouse_id=wh AND material_id=mat AND quantity=17) THEN RAISE EXCEPTION 'measured stock mismatch';END IF;hits:=hits+1;
 IF ff_private.ff360_purchase_receive_measured_dev(request_key,branch_key,line_key,2,prefix||'-R1','QA evidence','QA fixture only','[8,9]'::jsonb) IS DISTINCT FROM receipt_key THEN RAISE EXCEPTION 'replay mismatch';END IF;hits:=hits+1;
 rejected:=false;
 BEGIN PERFORM ff_private.ff360_purchase_receive_measured_dev(request_key,branch_key,line_key,2,prefix||'-R1','QA evidence','QA fixture only','[8,10]'::jsonb);EXCEPTION WHEN unique_violation THEN rejected:=true;END;
 IF NOT rejected THEN RAISE EXCEPTION 'changed measurement replay accepted';END IF;hits:=hits+1;
 SET CONSTRAINTS ALL DEFERRED;
 rejected:=false;
 BEGIN PERFORM ff_private.ff360_purchase_receive_measured_dev(gen_random_uuid(),branch_key,line_key,2,prefix||'-OVER','QA evidence','QA fixture only','[7,7]'::jsonb);EXCEPTION WHEN invalid_parameter_value THEN rejected:=true;END;
 IF NOT rejected THEN RAISE EXCEPTION 'overreceipt accepted';END IF;hits:=hits+1;
 second_key:=ff_private.ff360_purchase_receive_measured_dev(gen_random_uuid(),branch_key,line_key,1,prefix||'-R2','QA evidence','QA fixture only','[7]'::jsonb);
 fixed_key:=ff_private.ff360_purchase_receive_dev(gen_random_uuid(),branch_key,fixed_line,2,prefix||'-FIXED','QA evidence','QA fixture only');
 SET CONSTRAINTS ALL IMMEDIATE;
 IF NOT EXISTS(SELECT 1 FROM ff_private.ff360_inventory_balances WHERE warehouse_id=wh AND material_id=mat AND quantity=34) OR NOT EXISTS(SELECT 1 FROM ff_private.ff360_purchase_receipts WHERE id=fixed_key AND received_base_quantity=10 AND package_measurements IS NULL) THEN RAISE EXCEPTION 'fixed regression or cumulative stock mismatch';END IF;hits:=hits+1;
 SET CONSTRAINTS ALL DEFERRED;
 invoice_key:=ff_private.ff360_purchase_match_invoice_dev(gen_random_uuid(),branch_key,sup,prefix||'-INV',(now() at time zone 'Asia/Aden')::date,400,'QA evidence','QA fixture only',ARRAY[receipt_key,second_key,fixed_key]);
 SET CONSTRAINTS ALL IMMEDIATE;
 IF NOT EXISTS(SELECT 1 FROM ff_private.ff360_purchase_invoice_matches WHERE id=invoice_key AND sealed AND invoice_total=400) THEN RAISE EXCEPTION 'purchase-unit invoice match failed';END IF;hits:=hits+1;
 IF ff_private.ff360_receipt_base_quantity('measured_quantity',NULL,2,'[1.25,1.75]'::jsonb)<>3 THEN RAISE EXCEPTION 'measured weight helper failed';END IF;hits:=hits+1;
 IF hits<>12 THEN RAISE EXCEPTION 'QA count mismatch';END IF;
 RAISE EXCEPTION USING ERRCODE='F8Q02',MESSAGE='fixture rollback';
 EXCEPTION WHEN SQLSTATE 'F8Q02' THEN NULL;END;
 IF EXISTS(SELECT 1 FROM ff_private.ff360_inventory_materials WHERE id=mat) OR EXISTS(SELECT 1 FROM ff_private.ff360_inventory_warehouses WHERE id=wh) OR EXISTS(SELECT 1 FROM ff_private.ff360_purchase_orders WHERE id=po) OR EXISTS(SELECT 1 FROM ff_private.ff360_purchase_receipts WHERE id IN (receipt_key,second_key,fixed_key)) OR EXISTS(SELECT 1 FROM ff_private.ff360_purchase_invoice_matches WHERE id=invoice_key) OR (SELECT enabled FROM ff_private.ff360_inventory_dev_gate WHERE singleton) IS DISTINCT FROM before_gate THEN RAISE EXCEPTION 'fixture or gate residue';END IF;
 IF has_function_privilege('anon','ff_private.ff360_purchase_receive_measured_dev(uuid,uuid,uuid,numeric,text,text,text,jsonb)','EXECUTE') OR has_function_privilege('authenticated','ff_private.ff360_purchase_receive_measured_dev(uuid,uuid,uuid,numeric,text,text,text,jsonb)','EXECUTE') OR has_function_privilege('service_role','ff_private.ff360_purchase_receive_measured_dev(uuid,uuid,uuid,numeric,text,text,text,jsonb)','EXECUTE') THEN RAISE EXCEPTION 'unexpected client execute grant';END IF;
END $qa$;

