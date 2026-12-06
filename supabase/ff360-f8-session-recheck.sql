-- F8: private accounting/inventory/purchase scope revalidation, existing independent gates and lock order retained.
BEGIN;
DO $guard$ BEGIN
 IF position('ff360_pos_draft_scope_current(p_branch)' in pg_get_functiondef('ff_private.ff360_financial_dev_guard(uuid)'::regprocedure))=0 THEN RAISE EXCEPTION 'PR246 dependency missing';END IF;
 IF md5(pg_get_functiondef('ff_private.ff360_master_editor_authorized(uuid,uuid)'::regprocedure))<>'58624fe87e3402d48286c4ec3cbf355b' THEN RAISE EXCEPTION 'manager auth changed';END IF;
 IF md5(pg_get_functiondef('ff_private.ff360_count_adjustment_guard()'::regprocedure))<>'271bd432201c908e89fdb08e635dd6e9' THEN RAISE EXCEPTION 'baseline changed: ff360_count_adjustment_guard';END IF;
 IF md5(pg_get_functiondef('ff_private.ff360_dispatch_stock_dev(uuid,text,uuid,uuid,uuid,numeric,text,text)'::regprocedure))<>'b5bd0b1c117061546da42ba398c82fbe' THEN RAISE EXCEPTION 'baseline changed: ff360_dispatch_stock_dev';END IF;
 IF md5(pg_get_functiondef('ff_private.ff360_gl_post_cash_voucher_dev(uuid,uuid,uuid,uuid,text)'::regprocedure))<>'a2b6429ead16a4ded064cd516f049c43' THEN RAISE EXCEPTION 'baseline changed: ff360_gl_post_cash_voucher_dev';END IF;
 IF md5(pg_get_functiondef('ff_private.ff360_gl_post_dev(uuid,uuid,date,text,uuid,text,text,text,jsonb)'::regprocedure))<>'e62bf39577bf955825575e7719d8f0aa' THEN RAISE EXCEPTION 'baseline changed: ff360_gl_post_dev';END IF;
 IF md5(pg_get_functiondef('ff_private.ff360_gl_post_purchase_match_dev(uuid,uuid,uuid,uuid,text)'::regprocedure))<>'e30a7bab7773e05b1464e8edb2358bd4' THEN RAISE EXCEPTION 'baseline changed: ff360_gl_post_purchase_match_dev';END IF;
 IF md5(pg_get_functiondef('ff_private.ff360_gl_reverse_dev(uuid,uuid,uuid,date,text,text)'::regprocedure))<>'e7e176064633a619ed160a301cf041d7' THEN RAISE EXCEPTION 'baseline changed: ff360_gl_reverse_dev';END IF;
 IF md5(pg_get_functiondef('ff_private.ff360_inventory_adjust_count_dev(uuid,uuid,uuid,text,text)'::regprocedure))<>'5f78845591f08ca58b8af7870e21d6c5' THEN RAISE EXCEPTION 'baseline changed: ff360_inventory_adjust_count_dev';END IF;
 IF md5(pg_get_functiondef('ff_private.ff360_inventory_count_snapshot_guard()'::regprocedure))<>'f4b64bdd1c40a653ef9925a12c0cbe23' THEN RAISE EXCEPTION 'baseline changed: ff360_inventory_count_snapshot_guard';END IF;
 IF md5(pg_get_functiondef('ff_private.ff360_inventory_limit_revision_guard()'::regprocedure))<>'355b4cbf5cc5c5fa4974011582ea372a' THEN RAISE EXCEPTION 'baseline changed: ff360_inventory_limit_revision_guard';END IF;
 IF md5(pg_get_functiondef('ff_private.ff360_inventory_move_dev(uuid,uuid,text,uuid,uuid,uuid,numeric,text,text,text)'::regprocedure))<>'2701fed08c6675c729a54b30152df06e' THEN RAISE EXCEPTION 'baseline changed: ff360_inventory_move_dev';END IF;
 IF md5(pg_get_functiondef('ff_private.ff360_inventory_record_count_dev(uuid,uuid,uuid,uuid,text,text,numeric,timestamp with time zone,numeric,text,text)'::regprocedure))<>'4c73dd83b93ad12367c0afd8d3d97ddb' THEN RAISE EXCEPTION 'baseline changed: ff360_inventory_record_count_dev';END IF;
 IF md5(pg_get_functiondef('ff_private.ff360_inventory_record_limit_dev(uuid,uuid,uuid,uuid,text,numeric,numeric,text,text,uuid)'::regprocedure))<>'8943e766b87b183c40cea7ea96922226' THEN RAISE EXCEPTION 'baseline changed: ff360_inventory_record_limit_dev';END IF;
 IF md5(pg_get_functiondef('ff_private.ff360_purchase_dev_guard(uuid)'::regprocedure))<>'65f7cbeb476550e3506bfbbdd485427a' THEN RAISE EXCEPTION 'baseline changed: ff360_purchase_dev_guard';END IF;
 IF md5(pg_get_functiondef('ff_private.ff360_purchase_lot_guard()'::regprocedure))<>'e9ccdb88231bccdcb1346408d30c19a0' THEN RAISE EXCEPTION 'baseline changed: ff360_purchase_lot_guard';END IF;
 IF md5(pg_get_functiondef('ff_private.ff360_purchase_match_invoice_dev(uuid,uuid,uuid,text,date,numeric,text,text,uuid[])'::regprocedure))<>'f09edc7a23f45c1efb51ef23c4be81b8' THEN RAISE EXCEPTION 'baseline changed: ff360_purchase_match_invoice_dev';END IF;
 IF md5(pg_get_functiondef('ff_private.ff360_purchase_order_dev(uuid,uuid,uuid,uuid,text,text,jsonb)'::regprocedure))<>'6788fbd1a9df619066cc0157d8fb3c9d' THEN RAISE EXCEPTION 'baseline changed: ff360_purchase_order_dev';END IF;
 IF md5(pg_get_functiondef('ff_private.ff360_purchase_receive_measured_dev(uuid,uuid,uuid,numeric,text,text,text,jsonb)'::regprocedure))<>'3e1a7fc4fe1dcbf7038fae0722ce9836' THEN RAISE EXCEPTION 'baseline changed: ff360_purchase_receive_measured_dev';END IF;
 IF md5(pg_get_functiondef('ff_private.ff360_receive_dispatched_stock_dev(uuid,uuid,numeric,text,text)'::regprocedure))<>'866be32d3852e644d411248f5144ec98' THEN RAISE EXCEPTION 'baseline changed: ff360_receive_dispatched_stock_dev';END IF;
 IF md5(pg_get_functiondef('ff_private.ff360_record_purchase_lots_dev(uuid,uuid,uuid,jsonb,text,text,uuid)'::regprocedure))<>'c030189430696194e2cc76c260be3e9e' THEN RAISE EXCEPTION 'baseline changed: ff360_record_purchase_lots_dev';END IF;
 IF md5(pg_get_functiondef('ff_private.ff360_record_supplier_payment_dev(uuid,uuid,uuid,uuid,date,numeric,text,text,text)'::regprocedure))<>'8e5de5f2e125169c47a4cda0f5acf239' THEN RAISE EXCEPTION 'baseline changed: ff360_record_supplier_payment_dev';END IF;
 CREATE TEMP TABLE ff360_f8_scope_before ON COMMIT DROP AS SELECT oid,proacl,proowner,provolatile,prosecdef,proconfig FROM pg_proc WHERE oid IN ('ff_private.ff360_count_adjustment_guard()'::regprocedure,'ff_private.ff360_dispatch_stock_dev(uuid,text,uuid,uuid,uuid,numeric,text,text)'::regprocedure,'ff_private.ff360_gl_post_cash_voucher_dev(uuid,uuid,uuid,uuid,text)'::regprocedure,'ff_private.ff360_gl_post_dev(uuid,uuid,date,text,uuid,text,text,text,jsonb)'::regprocedure,'ff_private.ff360_gl_post_purchase_match_dev(uuid,uuid,uuid,uuid,text)'::regprocedure,'ff_private.ff360_gl_reverse_dev(uuid,uuid,uuid,date,text,text)'::regprocedure,'ff_private.ff360_inventory_adjust_count_dev(uuid,uuid,uuid,text,text)'::regprocedure,'ff_private.ff360_inventory_count_snapshot_guard()'::regprocedure,'ff_private.ff360_inventory_limit_revision_guard()'::regprocedure,'ff_private.ff360_inventory_move_dev(uuid,uuid,text,uuid,uuid,uuid,numeric,text,text,text)'::regprocedure,'ff_private.ff360_inventory_record_count_dev(uuid,uuid,uuid,uuid,text,text,numeric,timestamp with time zone,numeric,text,text)'::regprocedure,'ff_private.ff360_inventory_record_limit_dev(uuid,uuid,uuid,uuid,text,numeric,numeric,text,text,uuid)'::regprocedure,'ff_private.ff360_purchase_dev_guard(uuid)'::regprocedure,'ff_private.ff360_purchase_lot_guard()'::regprocedure,'ff_private.ff360_purchase_match_invoice_dev(uuid,uuid,uuid,text,date,numeric,text,text,uuid[])'::regprocedure,'ff_private.ff360_purchase_order_dev(uuid,uuid,uuid,uuid,text,text,jsonb)'::regprocedure,'ff_private.ff360_purchase_receive_measured_dev(uuid,uuid,uuid,numeric,text,text,text,jsonb)'::regprocedure,'ff_private.ff360_receive_dispatched_stock_dev(uuid,uuid,numeric,text,text)'::regprocedure,'ff_private.ff360_record_purchase_lots_dev(uuid,uuid,uuid,jsonb,text,text,uuid)'::regprocedure,'ff_private.ff360_record_supplier_payment_dev(uuid,uuid,uuid,uuid,date,numeric,text,text,text)'::regprocedure);
END $guard$;
CREATE FUNCTION ff_private.ff360_inventory_session_guard(p_branch uuid) RETURNS void LANGUAGE plpgsql VOLATILE SET search_path TO '' AS $scope$
DECLARE actor uuid:=auth.uid(); claim text:=auth.jwt()->>'session_id';
BEGIN
 IF current_user<>'postgres' OR actor IS NULL OR claim IS NULL OR claim !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' THEN RAISE EXCEPTION 'inventory manager scope required' USING ERRCODE='42501';END IF;
 IF ff_private.ff360_manager_context(p_branch) IS DISTINCT FROM true OR ff_private.ff360_master_editor_authorized(actor,claim::uuid) IS DISTINCT FROM true THEN RAISE EXCEPTION 'inventory manager scope required' USING ERRCODE='42501';END IF;
 IF NOT EXISTS(SELECT FROM ff_private.ff360_inventory_dev_gate WHERE singleton AND enabled AND acceptance_ref IS NOT NULL) THEN RAISE EXCEPTION 'inventory development gate disabled' USING ERRCODE='55000';END IF;
END $scope$;
REVOKE ALL ON FUNCTION ff_private.ff360_inventory_session_guard(uuid) FROM PUBLIC,anon,authenticated,service_role;
CREATE OR REPLACE FUNCTION ff_private.ff360_count_adjustment_guard()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
DECLARE c ff_private.ff360_inventory_count_observations%ROWTYPE; b ff_private.ff360_inventory_balances%ROWTYPE; m ff_private.ff360_inventory_materials%ROWTYPE; w ff_private.ff360_inventory_warehouses%ROWTYPE; count_key uuid;
BEGIN
 IF NEW.count_observation_id IS NULL AND NEW.source_ref NOT LIKE 'COUNT:%' THEN RETURN NEW;END IF;
 PERFORM ff_private.ff360_inventory_session_guard(NEW.scope_branch_id);
 IF NEW.created_by IS DISTINCT FROM auth.uid() THEN RAISE EXCEPTION 'inventory actor mismatch' USING ERRCODE='42501';END IF;
 IF NEW.movement_kind IS DISTINCT FROM 'adjustment' OR NEW.source_ref !~ '^COUNT:[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' THEN RAISE EXCEPTION 'invalid reserved count link' USING ERRCODE='22023';END IF;
 count_key:=substring(NEW.source_ref from 7)::uuid;
 IF NEW.count_observation_id IS NOT NULL AND NEW.count_observation_id IS DISTINCT FROM count_key THEN RAISE EXCEPTION 'count link mismatch' USING ERRCODE='22023';END IF;
 NEW.count_observation_id:=count_key;
 SELECT * INTO c FROM ff_private.ff360_inventory_count_observations WHERE id=count_key;
 IF NOT FOUND OR c.environment<>'development' OR NEW.material_id IS DISTINCT FROM c.material_id OR NEW.unit_snapshot IS DISTINCT FROM c.unit_snapshot OR NOT ff_private.ff360_count_adjustment_matches(c.warehouse_id,c.difference,NEW.from_warehouse_id,NEW.to_warehouse_id,NEW.quantity) OR coalesce(length(btrim(NEW.approval_ref)),0) NOT BETWEEN 5 AND 300 OR btrim(NEW.approval_ref)=btrim(c.authorization_ref) THEN RAISE EXCEPTION 'count variance or independent approval mismatch' USING ERRCODE='22023';END IF;
 SELECT * INTO m FROM ff_private.ff360_inventory_materials WHERE id=c.material_id AND active FOR SHARE;
 IF NOT FOUND OR m.base_unit IS DISTINCT FROM c.unit_snapshot THEN RAISE EXCEPTION 'count material no longer eligible' USING ERRCODE='22023';END IF;
 SELECT * INTO w FROM ff_private.ff360_inventory_warehouses WHERE id=c.warehouse_id AND active FOR SHARE;
 IF NOT FOUND OR (w.branch_id IS NOT NULL AND NOT ff_private.ff360_is_operating_branch(w.branch_id)) OR (NEW.scope_branch_id IS NOT NULL AND NEW.scope_branch_id IS DISTINCT FROM w.branch_id) THEN RAISE EXCEPTION 'count outside warehouse scope' USING ERRCODE='42501';END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended('ff360-inventory-balance:'||w.id::text||':'||m.id::text,0));
 PERFORM ff_private.ff360_inventory_session_guard(NEW.scope_branch_id);
 SELECT * INTO b FROM ff_private.ff360_inventory_balances WHERE warehouse_id=w.id AND material_id=m.id FOR UPDATE;
 IF NOT FOUND OR b.quantity IS DISTINCT FROM c.book_quantity OR b.updated_at IS DISTINCT FROM c.book_updated_at OR b.opening_movement_id IS DISTINCT FROM c.opening_movement_id THEN RAISE EXCEPTION 'book changed after count; recount required' USING ERRCODE='40001';END IF;
 IF NOT EXISTS(SELECT 1 FROM ff_private.ff360_inventory_reconciliation r WHERE r.warehouse_id=w.id AND r.material_id=m.id AND r.consistent) THEN RAISE EXCEPTION 'book reconciliation required' USING ERRCODE='55000';END IF;
 PERFORM ff_private.ff360_inventory_session_guard(NEW.scope_branch_id); RETURN NEW;
END $function$
;
CREATE OR REPLACE FUNCTION ff_private.ff360_dispatch_stock_dev(p_request uuid, p_ref text, p_material uuid, p_from uuid, p_to uuid, p_quantity numeric, p_evidence text, p_approval text)
 RETURNS uuid
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
DECLARE old ff_private.ff360_stock_dispatches%ROWTYPE;m ff_private.ff360_inventory_materials%ROWTYPE;w ff_private.ff360_inventory_warehouses%ROWTYPE;wh_key uuid;move_key uuid;key_id uuid;digest text;ref text:=btrim(p_ref);evidence text:=btrim(p_evidence);approval text:=btrim(p_approval);
BEGIN
 PERFORM ff_private.ff360_purchase_dev_guard(NULL);
 IF p_request IS NULL OR p_material IS NULL OR p_from IS NULL OR p_to IS NULL OR p_from=p_to OR p_quantity IS NULL OR p_quantity::text IN ('NaN','Infinity','-Infinity') OR p_quantity<=0 OR p_quantity>100000000000 OR p_quantity<>round(p_quantity,6) OR coalesce(length(ref),0) NOT BETWEEN 1 AND 160 OR coalesce(length(evidence),0) NOT BETWEEN 5 AND 300 OR coalesce(length(approval),0) NOT BETWEEN 5 AND 300 THEN RAISE EXCEPTION 'explicit dispatch quantity and evidence required' USING ERRCODE='22023';END IF;
 digest:=encode(extensions.digest(jsonb_build_object('ref',ref,'material',p_material,'from',p_from,'to',p_to,'qty',p_quantity,'evidence',evidence,'approval',approval)::text,'sha256'),'hex');
 PERFORM pg_advisory_xact_lock(hashtextextended('ff360-dispatch:'||p_request::text,0));
 PERFORM ff_private.ff360_purchase_dev_guard(NULL);
 SELECT * INTO old FROM ff_private.ff360_stock_dispatches WHERE request_id=p_request;
 IF FOUND THEN IF old.request_hash IS DISTINCT FROM digest OR old.dispatched_by IS DISTINCT FROM auth.uid() THEN RAISE EXCEPTION 'dispatch request conflict' USING ERRCODE='23505';END IF;PERFORM ff_private.ff360_purchase_dev_guard(NULL); RETURN old.id;END IF;
 SELECT * INTO m FROM ff_private.ff360_inventory_materials WHERE id=p_material AND active FOR SHARE;
 IF NOT FOUND THEN RAISE EXCEPTION 'material unavailable' USING ERRCODE='22023';END IF;
 FOR wh_key IN SELECT x FROM unnest(ARRAY[p_from,p_to]) t(x) ORDER BY x LOOP
  SELECT * INTO w FROM ff_private.ff360_inventory_warehouses WHERE id=wh_key AND active FOR SHARE;
  IF NOT FOUND OR (w.branch_id IS NOT NULL AND NOT ff_private.ff360_is_operating_branch(w.branch_id)) THEN RAISE EXCEPTION 'warehouse unavailable' USING ERRCODE='42501';END IF;
  IF NOT EXISTS(SELECT 1 FROM ff_private.ff360_inventory_balances WHERE warehouse_id=wh_key AND material_id=p_material) THEN RAISE EXCEPTION 'explicit openings required in both warehouses' USING ERRCODE='55000';END IF;
 END LOOP;
 move_key:=ff_private.ff360_inventory_move_dev(p_request,NULL,'issue',p_material,p_from,NULL,p_quantity,'TRANSIT-DISPATCH:'||p_request::text,'Dispatch confirmed, stock in transit',approval);
 PERFORM ff_private.ff360_purchase_dev_guard(NULL);
 INSERT INTO ff_private.ff360_stock_dispatches(request_id,request_hash,shipment_ref,material_id,from_warehouse_id,to_warehouse_id,quantity,unit_snapshot,issue_movement_id,dispatched_by,evidence_ref,approval_ref)
 VALUES(p_request,digest,ref,p_material,p_from,p_to,p_quantity,m.base_unit,move_key,auth.uid(),evidence,approval) RETURNING id INTO key_id;
 PERFORM ff_private.ff360_purchase_dev_guard(NULL); RETURN key_id;
END $function$
;
CREATE OR REPLACE FUNCTION ff_private.ff360_gl_post_cash_voucher_dev(p_request uuid, p_branch uuid, p_voucher uuid, p_map uuid, p_approval text)
 RETURNS uuid
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
DECLARE v ff_private.ff360_cashbox_vouchers%ROWTYPE; m ff_private.ff360_voucher_gl_maps%ROWTYPE; ca ff_private.ff360_gl_accounts%ROWTYPE; co ff_private.ff360_gl_accounts%ROWTYPE; old ff_private.ff360_gl_entries%ROWTYPE; dt date; k uuid; digest text; approval text:=btrim(p_approval);
BEGIN
 PERFORM ff_private.ff360_gl_dev_guard(p_branch);
 IF p_request IS NULL OR p_branch IS NULL OR p_voucher IS NULL OR p_map IS NULL OR coalesce(length(approval),0) NOT BETWEEN 5 AND 300 THEN RAISE EXCEPTION 'explicit mapping and approval required' USING ERRCODE='22023';END IF;
 digest:=encode(extensions.digest(jsonb_build_object('branch',p_branch,'voucher',p_voucher,'map',p_map,'approval',approval)::text,'sha256'),'hex');
 PERFORM pg_advisory_xact_lock(hashtextextended('ff360-gl:'||p_request::text,0));
 PERFORM ff_private.ff360_gl_dev_guard(p_branch);
 SELECT * INTO old FROM ff_private.ff360_gl_entries WHERE request_id=p_request;
 IF FOUND THEN IF old.request_hash IS DISTINCT FROM digest OR old.created_by IS DISTINCT FROM auth.uid() OR old.source_kind<>'cash_voucher' OR NOT old.sealed THEN RAISE EXCEPTION 'voucher posting conflict' USING ERRCODE='23505';END IF;PERFORM ff_private.ff360_gl_dev_guard(p_branch); RETURN old.id;END IF;
 SELECT * INTO v FROM ff_private.ff360_cashbox_vouchers WHERE id=p_voucher AND branch_id=p_branch FOR SHARE;
 IF NOT FOUND THEN RAISE EXCEPTION 'voucher unavailable in branch' USING ERRCODE='22023';END IF;
 SELECT * INTO m FROM ff_private.ff360_voucher_gl_maps WHERE id=p_map AND branch_id=p_branch AND active AND direction=v.direction AND purpose=v.purpose FOR SHARE;
 IF NOT FOUND THEN RAISE EXCEPTION 'approved voucher mapping unavailable' USING ERRCODE='22023';END IF;
 SELECT * INTO ca FROM ff_private.ff360_gl_accounts WHERE id=m.cash_account_id AND active AND account_class='asset' FOR SHARE;
 IF NOT FOUND THEN RAISE EXCEPTION 'cash account unavailable' USING ERRCODE='22023';END IF;
 SELECT * INTO co FROM ff_private.ff360_gl_accounts WHERE id=m.counter_account_id AND active AND (v.purpose<>'operating_expense' OR account_class='expense') AND (v.purpose<>'owner_withdrawal' OR account_class IN ('asset','equity')) FOR SHARE;
 IF NOT FOUND THEN RAISE EXCEPTION 'counter account unavailable' USING ERRCODE='22023';END IF;
 SELECT business_date INTO STRICT dt FROM ff_private.ff360_cashbox_shifts WHERE id=v.shift_id AND branch_id=p_branch;
 PERFORM ff_private.ff360_gl_dev_guard(p_branch);
 INSERT INTO ff_private.ff360_gl_entries(request_id,request_hash,branch_id,business_date,created_by,description,approval_ref,source_kind,source_cash_voucher_id,source_voucher_map_id)
 VALUES(p_request,digest,p_branch,dt,auth.uid(),'Approved cash voucher - development only',approval,'cash_voucher',v.id,m.id) RETURNING id INTO k;
 IF v.direction='in' THEN
 PERFORM ff_private.ff360_gl_dev_guard(p_branch);
 INSERT INTO ff_private.ff360_gl_lines(entry_id,line_no,account_id,account_code_snapshot,account_name_snapshot,debit,credit) VALUES(k,1,ca.id,ca.code,ca.name,v.amount,0),(k,2,co.id,co.code,co.name,0,v.amount);
 ELSE
 PERFORM ff_private.ff360_gl_dev_guard(p_branch);
 INSERT INTO ff_private.ff360_gl_lines(entry_id,line_no,account_id,account_code_snapshot,account_name_snapshot,debit,credit) VALUES(k,1,co.id,co.code,co.name,v.amount,0),(k,2,ca.id,ca.code,ca.name,0,v.amount);
 END IF;
 UPDATE ff_private.ff360_gl_entries SET sealed=true WHERE id=k;PERFORM ff_private.ff360_gl_dev_guard(p_branch); RETURN k;
END $function$
;
CREATE OR REPLACE FUNCTION ff_private.ff360_gl_post_dev(p_request uuid, p_branch uuid, p_day date, p_kind text, p_source uuid, p_manual_ref text, p_description text, p_approval text, p_lines jsonb)
 RETURNS uuid
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
DECLARE actor uuid:=auth.uid(); old ff_private.ff360_gl_entries%ROWTYPE; entry_key uuid; digest text; dr numeric;cr numeric; src_amount numeric; src_day date; ref text:=nullif(btrim(p_manual_ref),''); description_value text:=btrim(p_description); approval_value text:=btrim(p_approval);
BEGIN
 PERFORM ff_private.ff360_gl_dev_guard(p_branch);
 IF p_request IS NULL OR p_day IS NULL OR p_day>public.ff_business_date(now()) OR p_day<date '2020-01-01' OR p_kind IS NULL OR p_kind NOT IN ('invoice','collection','refund','manual') OR coalesce(length(description_value),0) NOT BETWEEN 5 AND 500 OR coalesce(length(approval_value),0) NOT BETWEEN 5 AND 300 OR jsonb_typeof(p_lines) IS DISTINCT FROM 'array' OR jsonb_array_length(p_lines) NOT BETWEEN 2 AND 100 OR octet_length(p_lines::text)>100000 THEN RAISE EXCEPTION 'invalid journal request' USING ERRCODE='22023';END IF;
 IF (p_kind='manual' AND (p_source IS NOT NULL OR coalesce(length(ref),0) NOT BETWEEN 1 AND 160)) OR (p_kind<>'manual' AND (p_source IS NULL OR ref IS NOT NULL)) THEN RAISE EXCEPTION 'journal source reference required' USING ERRCODE='22023';END IF;
 digest:=encode(extensions.digest(jsonb_build_object('branch',p_branch,'date',p_day,'kind',p_kind,'source',p_source,'manual_ref',ref,'description',description_value,'approval',approval_value,'lines',p_lines)::text,'sha256'),'hex');
 PERFORM pg_advisory_xact_lock(hashtextextended('ff360-gl:'||p_request::text,0));
 PERFORM ff_private.ff360_gl_dev_guard(p_branch);
 SELECT * INTO old FROM ff_private.ff360_gl_entries WHERE request_id=p_request;
 IF FOUND THEN
  IF old.created_by IS DISTINCT FROM actor OR old.request_hash IS DISTINCT FROM digest OR NOT old.sealed THEN RAISE EXCEPTION 'journal request conflict' USING ERRCODE='23505';END IF;
  PERFORM ff_private.ff360_gl_dev_guard(p_branch); RETURN old.id;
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
 PERFORM ff_private.ff360_gl_dev_guard(p_branch);
 INSERT INTO ff_private.ff360_gl_entries(request_id,branch_id,business_date,created_by,description,approval_ref,source_kind,source_invoice_id,source_collection_id,source_refund_id,manual_ref,request_hash)
 VALUES(p_request,p_branch,p_day,actor,description_value,approval_value,p_kind,CASE WHEN p_kind='invoice' THEN p_source END,CASE WHEN p_kind='collection' THEN p_source END,CASE WHEN p_kind='refund' THEN p_source END,ref,digest) RETURNING id INTO entry_key;
 PERFORM ff_private.ff360_gl_dev_guard(p_branch);
 INSERT INTO ff_private.ff360_gl_lines(entry_id,line_no,account_id,account_code_snapshot,account_name_snapshot,debit,credit)
 SELECT entry_key,n,a.id,a.code,a.name,(j->>'debit')::numeric,(j->>'credit')::numeric FROM jsonb_array_elements(p_lines) WITH ORDINALITY e(j,n) JOIN ff_private.ff360_gl_accounts a ON a.id=(j->>'account_id')::uuid;
 UPDATE ff_private.ff360_gl_entries SET sealed=true WHERE id=entry_key;
 PERFORM ff_private.ff360_gl_dev_guard(p_branch); RETURN entry_key;
END $function$
;
CREATE OR REPLACE FUNCTION ff_private.ff360_gl_post_purchase_match_dev(p_request uuid, p_branch uuid, p_match uuid, p_map uuid, p_approval text)
 RETURNS uuid
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
DECLARE old ff_private.ff360_gl_entries%ROWTYPE;i ff_private.ff360_purchase_invoice_matches%ROWTYPE;m ff_private.ff360_purchase_gl_maps%ROWTYPE;d ff_private.ff360_gl_accounts%ROWTYPE;c ff_private.ff360_gl_accounts%ROWTYPE;digest text;key_id uuid;approval text:=btrim(p_approval);
BEGIN
 PERFORM ff_private.ff360_gl_dev_guard(p_branch);
 IF p_request IS NULL OR p_branch IS NULL OR p_match IS NULL OR p_map IS NULL OR coalesce(length(approval),0) NOT BETWEEN 5 AND 300 THEN RAISE EXCEPTION 'explicit branch, match, account mapping and approval required' USING ERRCODE='22023';END IF;
 digest:=encode(extensions.digest(jsonb_build_object('branch',p_branch,'match',p_match,'map',p_map,'approval',approval)::text,'sha256'),'hex');
 PERFORM pg_advisory_xact_lock(hashtextextended('ff360-gl:'||p_request::text,0));
 PERFORM ff_private.ff360_gl_dev_guard(p_branch);
 SELECT * INTO old FROM ff_private.ff360_gl_entries WHERE request_id=p_request;
 IF FOUND THEN IF old.request_hash IS DISTINCT FROM digest OR old.created_by IS DISTINCT FROM auth.uid() OR old.source_kind<>'purchase_match' OR NOT old.sealed THEN RAISE EXCEPTION 'purchase journal replay conflict' USING ERRCODE='23505';END IF;PERFORM ff_private.ff360_gl_dev_guard(p_branch); RETURN old.id;END IF;
 SELECT * INTO i FROM ff_private.ff360_purchase_invoice_matches WHERE id=p_match AND sealed AND branch_id=p_branch FOR SHARE;
 IF NOT FOUND OR i.invoice_date>public.ff_business_date(now()) THEN RAISE EXCEPTION 'matched branch invoice not eligible' USING ERRCODE='22023';END IF;
 SELECT * INTO m FROM ff_private.ff360_purchase_gl_maps WHERE id=p_map AND branch_id=p_branch AND active FOR SHARE;
 IF NOT FOUND THEN RAISE EXCEPTION 'approved branch account mapping required' USING ERRCODE='22023';END IF;
 SELECT * INTO d FROM ff_private.ff360_gl_accounts WHERE id=m.debit_account_id AND active AND account_class IN ('asset','expense') FOR SHARE;
 IF NOT FOUND THEN RAISE EXCEPTION 'purchase debit account unavailable' USING ERRCODE='22023';END IF;
 SELECT * INTO c FROM ff_private.ff360_gl_accounts WHERE id=m.payable_account_id AND active AND account_class='liability' FOR SHARE;
 IF NOT FOUND THEN RAISE EXCEPTION 'payable account unavailable' USING ERRCODE='22023';END IF;
 PERFORM ff_private.ff360_gl_dev_guard(p_branch);
 INSERT INTO ff_private.ff360_gl_entries(request_id,branch_id,business_date,created_by,description,approval_ref,source_kind,source_purchase_match_id,source_purchase_map_id,request_hash)
 VALUES(p_request,p_branch,i.invoice_date,auth.uid(),'Matched supplier invoice - development only',approval,'purchase_match',i.id,m.id,digest) RETURNING id INTO key_id;
 PERFORM ff_private.ff360_gl_dev_guard(p_branch);
 INSERT INTO ff_private.ff360_gl_lines(entry_id,line_no,account_id,account_code_snapshot,account_name_snapshot,debit,credit)
 VALUES(key_id,1,d.id,d.code,d.name,i.invoice_total,0),(key_id,2,c.id,c.code,c.name,0,i.invoice_total);
 UPDATE ff_private.ff360_gl_entries SET sealed=true WHERE id=key_id;
 PERFORM ff_private.ff360_gl_dev_guard(p_branch); RETURN key_id;
END $function$
;
CREATE OR REPLACE FUNCTION ff_private.ff360_gl_reverse_dev(p_request uuid, p_branch uuid, p_entry uuid, p_day date, p_reason text, p_approval text)
 RETURNS uuid
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
DECLARE e ff_private.ff360_gl_entries%ROWTYPE;old ff_private.ff360_gl_entries%ROWTYPE;entry_key uuid;digest text;reason_value text:=btrim(p_reason);approval_value text:=btrim(p_approval);
BEGIN
 PERFORM ff_private.ff360_gl_dev_guard(p_branch);
 IF p_request IS NULL OR p_entry IS NULL OR p_day IS NULL OR p_day>public.ff_business_date(now()) OR coalesce(length(reason_value),0) NOT BETWEEN 5 AND 500 OR coalesce(length(approval_value),0) NOT BETWEEN 5 AND 300 THEN RAISE EXCEPTION 'reversal reason, date and approval required' USING ERRCODE='22023';END IF;
 digest:=encode(extensions.digest(jsonb_build_object('branch',p_branch,'entry',p_entry,'day',p_day,'reason',reason_value,'approval',approval_value)::text,'sha256'),'hex');
 PERFORM pg_advisory_xact_lock(hashtextextended('ff360-gl:'||p_request::text,0));
 PERFORM ff_private.ff360_gl_dev_guard(p_branch);
 SELECT * INTO old FROM ff_private.ff360_gl_entries WHERE request_id=p_request;
 IF FOUND THEN
  IF old.created_by IS DISTINCT FROM auth.uid() OR old.request_hash IS DISTINCT FROM digest OR NOT old.sealed THEN RAISE EXCEPTION 'reversal request conflict' USING ERRCODE='23505';END IF;
  PERFORM ff_private.ff360_gl_dev_guard(p_branch); RETURN old.id;
 END IF;
 SELECT * INTO e FROM ff_private.ff360_gl_entries WHERE id=p_entry AND branch_id=p_branch AND sealed FOR UPDATE;
 IF NOT FOUND OR e.source_kind='reversal' OR p_day<e.business_date THEN RAISE EXCEPTION 'reversal source not eligible' USING ERRCODE='22023';END IF;
 IF e.source_kind='purchase_match' AND ff_private.ff360_supplier_paid_amount(e.id)>0 THEN RAISE EXCEPTION 'reverse active supplier payments first' USING ERRCODE='55000';END IF;
 PERFORM ff_private.ff360_gl_dev_guard(p_branch);
 INSERT INTO ff_private.ff360_gl_entries(request_id,branch_id,business_date,created_by,description,approval_ref,source_kind,reversal_of,request_hash)
 VALUES(p_request,p_branch,p_day,auth.uid(),reason_value,approval_value,'reversal',e.id,digest) RETURNING id INTO entry_key;
 PERFORM ff_private.ff360_gl_dev_guard(p_branch);
 INSERT INTO ff_private.ff360_gl_lines(entry_id,line_no,account_id,account_code_snapshot,account_name_snapshot,debit,credit)
 SELECT entry_key,line_no,account_id,account_code_snapshot,account_name_snapshot,credit,debit FROM ff_private.ff360_gl_lines WHERE entry_id=e.id ORDER BY line_no;
 UPDATE ff_private.ff360_gl_entries SET sealed=true WHERE id=entry_key;
 PERFORM ff_private.ff360_gl_dev_guard(p_branch); RETURN entry_key;
END $function$
;
CREATE OR REPLACE FUNCTION ff_private.ff360_inventory_adjust_count_dev(p_request uuid, p_branch uuid, p_count uuid, p_reason text, p_approval text)
 RETURNS uuid
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
DECLARE c ff_private.ff360_inventory_count_observations%ROWTYPE;
BEGIN
 PERFORM ff_private.ff360_inventory_session_guard(p_branch);
 SELECT * INTO c FROM ff_private.ff360_inventory_count_observations WHERE id=p_count;
 IF NOT FOUND OR c.difference IS NULL OR c.difference=0 THEN RAISE EXCEPTION 'nonzero count variance required' USING ERRCODE='22023';END IF;
 PERFORM ff_private.ff360_inventory_session_guard(p_branch);
 RETURN ff_private.ff360_inventory_move_dev(p_request,p_branch,'adjustment',c.material_id,CASE WHEN c.difference<0 THEN c.warehouse_id END,CASE WHEN c.difference>0 THEN c.warehouse_id END,trim_scale(abs(c.difference)),'COUNT:'||c.id::text,p_reason,p_approval);
END $function$
;
CREATE OR REPLACE FUNCTION ff_private.ff360_inventory_count_snapshot_guard()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
DECLARE m ff_private.ff360_inventory_materials%ROWTYPE;w ff_private.ff360_inventory_warehouses%ROWTYPE;b ff_private.ff360_inventory_balances%ROWTYPE;
BEGIN
 PERFORM ff_private.ff360_inventory_session_guard(NEW.scope_branch_id);
 IF NEW.recorded_by IS DISTINCT FROM auth.uid() THEN RAISE EXCEPTION 'inventory actor mismatch' USING ERRCODE='42501';END IF;
 SELECT * INTO m FROM ff_private.ff360_inventory_materials WHERE id=NEW.material_id AND active FOR SHARE;
 IF NOT FOUND OR m.base_unit IS DISTINCT FROM NEW.unit_snapshot THEN RAISE EXCEPTION 'active material and matching unit required' USING ERRCODE='22023';END IF;
 SELECT * INTO w FROM ff_private.ff360_inventory_warehouses WHERE id=NEW.warehouse_id AND active FOR SHARE;
 IF NOT FOUND OR (w.branch_id IS NOT NULL AND NOT ff_private.ff360_is_operating_branch(w.branch_id)) OR (NEW.scope_branch_id IS NOT NULL AND w.branch_id IS DISTINCT FROM NEW.scope_branch_id) THEN RAISE EXCEPTION 'warehouse outside count scope' USING ERRCODE='42501';END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended('ff360-inventory-balance:'||w.id::text||':'||m.id::text,0));
 PERFORM ff_private.ff360_inventory_session_guard(NEW.scope_branch_id);
 SELECT * INTO b FROM ff_private.ff360_inventory_balances WHERE warehouse_id=w.id AND material_id=m.id FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'explicit approved opening required' USING ERRCODE='55000';END IF;
 IF b.quantity IS DISTINCT FROM NEW.book_quantity OR b.updated_at IS DISTINCT FROM NEW.book_updated_at OR b.opening_movement_id IS DISTINCT FROM NEW.opening_movement_id THEN RAISE EXCEPTION 'book snapshot changed; recount required' USING ERRCODE='40001';END IF;
 IF NOT EXISTS(SELECT 1 FROM ff_private.ff360_inventory_reconciliation r WHERE r.warehouse_id=w.id AND r.material_id=m.id AND r.consistent) THEN RAISE EXCEPTION 'book ledger reconciliation required' USING ERRCODE='55000';END IF;
 NEW.recorded_at:=clock_timestamp();NEW.business_date:=public.ff_business_date(NEW.recorded_at);
 PERFORM ff_private.ff360_inventory_session_guard(NEW.scope_branch_id); RETURN NEW;
END $function$
;
CREATE OR REPLACE FUNCTION ff_private.ff360_inventory_limit_revision_guard()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
DECLARE m ff_private.ff360_inventory_materials%ROWTYPE;w ff_private.ff360_inventory_warehouses%ROWTYPE;prior ff_private.ff360_inventory_limit_revisions%ROWTYPE;
BEGIN
 PERFORM ff_private.ff360_inventory_session_guard(NEW.scope_branch_id);
 IF NEW.recorded_by IS DISTINCT FROM auth.uid() THEN RAISE EXCEPTION 'inventory actor mismatch' USING ERRCODE='42501';END IF;
 IF NEW.request_hash IS DISTINCT FROM ff_private.ff360_inventory_limit_request_hash(NEW.scope_branch_id,NEW.warehouse_id,NEW.material_id,NEW.unit_snapshot,NEW.minimum_quantity,NEW.maximum_quantity,NEW.source_ref,NEW.approval_ref,NEW.recorded_by,NEW.supersedes) THEN RAISE EXCEPTION 'inventory limit request hash mismatch' USING ERRCODE='23514';END IF;
 IF NEW.source_ref IS DISTINCT FROM btrim(NEW.source_ref) OR NEW.approval_ref IS DISTINCT FROM btrim(NEW.approval_ref) THEN RAISE EXCEPTION 'canonical source and approval refs required' USING ERRCODE='22023';END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended('ff360-inventory-limit-request:'||NEW.request_id::text,0));
 PERFORM ff_private.ff360_inventory_session_guard(NEW.scope_branch_id);
 SELECT * INTO m FROM ff_private.ff360_inventory_materials WHERE id=NEW.material_id AND active FOR SHARE;
 IF NOT FOUND OR m.base_unit IS DISTINCT FROM NEW.unit_snapshot THEN RAISE EXCEPTION 'active material and matching stock unit required' USING ERRCODE='22023';END IF;
 SELECT * INTO w FROM ff_private.ff360_inventory_warehouses WHERE id=NEW.warehouse_id AND active FOR SHARE;
 IF NOT FOUND OR (w.branch_id IS NOT NULL AND NOT ff_private.ff360_is_operating_branch(w.branch_id)) OR (NEW.scope_branch_id IS NOT NULL AND NEW.scope_branch_id IS DISTINCT FROM w.branch_id) THEN RAISE EXCEPTION 'warehouse outside authorized scope' USING ERRCODE='42501';END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended('ff360-inventory-limit:'||w.id::text||':'||m.id::text,0));
 PERFORM ff_private.ff360_inventory_session_guard(NEW.scope_branch_id);
 IF NEW.supersedes IS NOT NULL THEN
  SELECT * INTO prior FROM ff_private.ff360_inventory_limit_revisions WHERE id=NEW.supersedes FOR UPDATE;
  IF NOT FOUND OR ROW(prior.warehouse_id,prior.material_id) IS DISTINCT FROM ROW(NEW.warehouse_id,NEW.material_id) OR EXISTS(SELECT 1 FROM ff_private.ff360_inventory_limit_revisions WHERE supersedes=prior.id) THEN RAISE EXCEPTION 'limit revision must supersede current same-pair record' USING ERRCODE='22023';END IF;
 END IF;
 NEW.recorded_at:=clock_timestamp();
 PERFORM ff_private.ff360_inventory_session_guard(NEW.scope_branch_id); RETURN NEW;
END $function$
;
CREATE OR REPLACE FUNCTION ff_private.ff360_inventory_move_dev(p_request uuid, p_branch uuid, p_kind text, p_material uuid, p_from uuid, p_to uuid, p_quantity numeric, p_ref text, p_reason text, p_approval text)
 RETURNS uuid
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
DECLARE actor uuid:=auth.uid(); old ff_private.ff360_inventory_movements%ROWTYPE; material ff_private.ff360_inventory_materials%ROWTYPE; w ff_private.ff360_inventory_warehouses%ROWTYPE; row_balance ff_private.ff360_inventory_balances%ROWTYPE; id_key uuid;digest text;ref text:=btrim(p_ref);reason_value text:=btrim(p_reason);approval_value text:=btrim(p_approval);warehouse_key uuid;required_count int;
BEGIN
 PERFORM ff_private.ff360_inventory_session_guard(p_branch);
 IF p_request IS NULL OR p_material IS NULL OR p_kind IS NULL OR p_kind NOT IN ('opening','receipt','issue','transfer','waste','adjustment') OR p_quantity IS NULL OR p_quantity::text IN ('NaN','Infinity','-Infinity') OR p_quantity NOT BETWEEN 0 AND 100000000000 OR p_quantity<>round(p_quantity,6) OR coalesce(length(ref),0) NOT BETWEEN 1 AND 160 OR coalesce(length(reason_value),0) NOT BETWEEN 5 AND 500 OR coalesce(length(approval_value),0) NOT BETWEEN 5 AND 300 THEN RAISE EXCEPTION 'invalid inventory movement' USING ERRCODE='22023';END IF;
 IF NOT ((p_kind='opening' AND p_from IS NULL AND p_to IS NOT NULL) OR (p_kind='receipt' AND p_from IS NULL AND p_to IS NOT NULL AND p_quantity>0) OR (p_kind IN ('issue','waste') AND p_from IS NOT NULL AND p_to IS NULL AND p_quantity>0) OR (p_kind='transfer' AND p_from IS NOT NULL AND p_to IS NOT NULL AND p_from<>p_to AND p_quantity>0) OR (p_kind='adjustment' AND ((p_from IS NULL)<>(p_to IS NULL)) AND p_quantity>0)) THEN RAISE EXCEPTION 'invalid movement direction' USING ERRCODE='22023';END IF;
 digest:=encode(extensions.digest(jsonb_build_object('scope',p_branch,'kind',p_kind,'material',p_material,'from',p_from,'to',p_to,'quantity',p_quantity,'source',ref,'reason',reason_value,'approval',approval_value)::text,'sha256'),'hex');
 PERFORM pg_advisory_xact_lock(hashtextextended('ff360-inventory:'||p_request::text,0));
 PERFORM ff_private.ff360_inventory_session_guard(p_branch);
 SELECT * INTO old FROM ff_private.ff360_inventory_movements WHERE request_id=p_request;
 IF FOUND THEN
  IF old.created_by IS DISTINCT FROM actor OR old.request_hash IS DISTINCT FROM digest THEN RAISE EXCEPTION 'inventory request conflict' USING ERRCODE='23505';END IF;
  PERFORM ff_private.ff360_inventory_session_guard(p_branch); RETURN old.id;
 END IF;
 SELECT * INTO material FROM ff_private.ff360_inventory_materials WHERE id=p_material AND active FOR SHARE;
 IF NOT FOUND THEN RAISE EXCEPTION 'approved material unavailable' USING ERRCODE='22023';END IF;
 -- Lock warehouses and their balances in the same deterministic order to serialize overlapping movements.
 FOR warehouse_key IN SELECT DISTINCT x FROM unnest(ARRAY[p_from,p_to]) t(x) WHERE x IS NOT NULL ORDER BY x LOOP
  SELECT * INTO w FROM ff_private.ff360_inventory_warehouses WHERE id=warehouse_key AND active FOR SHARE;
  IF NOT FOUND OR (w.branch_id IS NOT NULL AND NOT ff_private.ff360_is_operating_branch(w.branch_id)) OR (p_branch IS NOT NULL AND w.branch_id IS DISTINCT FROM p_branch) THEN RAISE EXCEPTION 'warehouse outside branch scope' USING ERRCODE='42501';END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended('ff360-inventory-balance:'||warehouse_key::text||':'||p_material::text,0));
 PERFORM ff_private.ff360_inventory_session_guard(p_branch);
  SELECT * INTO row_balance FROM ff_private.ff360_inventory_balances WHERE warehouse_id=warehouse_key AND material_id=p_material FOR UPDATE;
  IF p_kind='opening' AND FOUND THEN RAISE EXCEPTION 'opening already recorded' USING ERRCODE='23505';END IF;
  IF p_kind<>'opening' AND NOT FOUND THEN RAISE EXCEPTION 'explicit approved opening required' USING ERRCODE='55000';END IF;
  IF p_kind<>'opening' AND warehouse_key=p_from AND row_balance.quantity<p_quantity THEN RAISE EXCEPTION 'insufficient stock' USING ERRCODE='22023';END IF;
 END LOOP;
 PERFORM ff_private.ff360_inventory_session_guard(p_branch);
 INSERT INTO ff_private.ff360_inventory_movements(request_id,request_hash,scope_branch_id,material_id,movement_kind,from_warehouse_id,to_warehouse_id,quantity,unit_snapshot,source_ref,reason,approval_ref,created_by,business_date)
 VALUES(p_request,digest,p_branch,p_material,p_kind,p_from,p_to,p_quantity,material.base_unit,ref,reason_value,approval_value,actor,public.ff_business_date(now())) RETURNING id INTO id_key;
 IF p_kind='opening' THEN
 PERFORM ff_private.ff360_inventory_session_guard(p_branch);
  INSERT INTO ff_private.ff360_inventory_balances(warehouse_id,material_id,opening_movement_id,quantity) VALUES(p_to,p_material,id_key,p_quantity);
 ELSE
  IF p_from IS NOT NULL THEN UPDATE ff_private.ff360_inventory_balances SET quantity=quantity-p_quantity,updated_at=clock_timestamp() WHERE warehouse_id=p_from AND material_id=p_material;END IF;
  IF p_to IS NOT NULL THEN UPDATE ff_private.ff360_inventory_balances SET quantity=quantity+p_quantity,updated_at=clock_timestamp() WHERE warehouse_id=p_to AND material_id=p_material;END IF;
 END IF;
 PERFORM ff_private.ff360_inventory_session_guard(p_branch); RETURN id_key;
END $function$
;
CREATE OR REPLACE FUNCTION ff_private.ff360_inventory_record_count_dev(p_request uuid, p_branch uuid, p_warehouse uuid, p_material uuid, p_kind text, p_ref text, p_expected_book numeric, p_book_updated_at timestamp with time zone, p_actual numeric, p_evidence text, p_authorization text)
 RETURNS uuid
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
DECLARE old ff_private.ff360_inventory_count_observations%ROWTYPE;b ff_private.ff360_inventory_balances%ROWTYPE;m ff_private.ff360_inventory_materials%ROWTYPE;w ff_private.ff360_inventory_warehouses%ROWTYPE;k uuid;digest text;ref text:=btrim(p_ref);evidence text:=btrim(p_evidence);authorization_value text:=btrim(p_authorization);
BEGIN
 PERFORM ff_private.ff360_inventory_session_guard(p_branch);
 IF p_request IS NULL OR p_warehouse IS NULL OR p_material IS NULL OR p_kind IS NULL OR p_kind NOT IN ('daily','periodic','surprise') OR p_book_updated_at IS NULL OR NOT isfinite(p_book_updated_at)
 OR p_expected_book IS NULL OR p_expected_book::text IN ('NaN','Infinity','-Infinity') OR p_expected_book NOT BETWEEN 0 AND 100000000000 OR p_expected_book<>round(p_expected_book,6)
 OR p_actual IS NULL OR p_actual::text IN ('NaN','Infinity','-Infinity') OR p_actual NOT BETWEEN 0 AND 100000000000 OR p_actual<>round(p_actual,6)
 OR coalesce(length(ref),0) NOT BETWEEN 1 AND 160 OR coalesce(length(evidence),0) NOT BETWEEN 5 AND 300 OR coalesce(length(authorization_value),0) NOT BETWEEN 5 AND 300 THEN RAISE EXCEPTION 'invalid count evidence or snapshot' USING ERRCODE='22023';END IF;
 digest:=encode(extensions.digest(jsonb_build_object('scope',p_branch,'warehouse',p_warehouse,'material',p_material,'kind',p_kind,'ref',ref,'book',p_expected_book,'book_epoch',extract(epoch from p_book_updated_at),'actual',p_actual,'evidence',evidence,'authorization',authorization_value)::text,'sha256'),'hex');
 PERFORM pg_advisory_xact_lock(hashtextextended('ff360-stock-count:'||p_request::text,0));
 PERFORM ff_private.ff360_inventory_session_guard(p_branch);
 SELECT * INTO old FROM ff_private.ff360_inventory_count_observations WHERE request_id=p_request;
 IF FOUND THEN
  IF old.recorded_by IS DISTINCT FROM auth.uid() OR old.request_hash IS DISTINCT FROM digest THEN RAISE EXCEPTION 'count request conflict' USING ERRCODE='23505';END IF;
  PERFORM ff_private.ff360_inventory_session_guard(p_branch); RETURN old.id;
 END IF;
 SELECT * INTO m FROM ff_private.ff360_inventory_materials WHERE id=p_material AND active FOR SHARE;
 IF NOT FOUND THEN RAISE EXCEPTION 'active material required' USING ERRCODE='22023';END IF;
 SELECT * INTO w FROM ff_private.ff360_inventory_warehouses WHERE id=p_warehouse AND active FOR SHARE;
 IF NOT FOUND OR (w.branch_id IS NOT NULL AND NOT ff_private.ff360_is_operating_branch(w.branch_id)) OR (p_branch IS NOT NULL AND w.branch_id IS DISTINCT FROM p_branch) THEN RAISE EXCEPTION 'warehouse outside count scope' USING ERRCODE='42501';END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended('ff360-inventory-balance:'||w.id::text||':'||m.id::text,0));
 PERFORM ff_private.ff360_inventory_session_guard(p_branch);
 SELECT * INTO b FROM ff_private.ff360_inventory_balances WHERE warehouse_id=w.id AND material_id=m.id FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'explicit approved opening required' USING ERRCODE='55000';END IF;
 PERFORM ff_private.ff360_inventory_session_guard(p_branch);
 INSERT INTO ff_private.ff360_inventory_count_observations(request_id,request_hash,scope_branch_id,warehouse_id,material_id,opening_movement_id,count_reference,count_kind,unit_snapshot,book_quantity,counted_quantity,book_updated_at,evidence_ref,authorization_ref,recorded_by)
 VALUES(p_request,digest,p_branch,w.id,m.id,b.opening_movement_id,ref,p_kind,m.base_unit,p_expected_book,p_actual,p_book_updated_at,evidence,authorization_value,auth.uid()) RETURNING id INTO k;
 PERFORM ff_private.ff360_inventory_session_guard(p_branch); RETURN k;
END $function$
;
CREATE OR REPLACE FUNCTION ff_private.ff360_inventory_record_limit_dev(p_request uuid, p_branch uuid, p_warehouse uuid, p_material uuid, p_unit text, p_min numeric, p_max numeric, p_source text, p_approval text, p_supersedes uuid DEFAULT NULL::uuid)
 RETURNS uuid
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
DECLARE actor uuid:=auth.uid(); old ff_private.ff360_inventory_limit_revisions%ROWTYPE; digest text; result uuid;
BEGIN
 PERFORM ff_private.ff360_inventory_session_guard(p_branch);
 IF p_request IS NULL THEN RAISE EXCEPTION 'request identity required' USING ERRCODE='22023';END IF;
 digest:=ff_private.ff360_inventory_limit_request_hash(p_branch,p_warehouse,p_material,p_unit,p_min,p_max,p_source,p_approval,actor,p_supersedes);
 PERFORM pg_advisory_xact_lock(hashtextextended('ff360-inventory-limit-request:'||p_request::text,0));
 PERFORM ff_private.ff360_inventory_session_guard(p_branch);
 SELECT * INTO old FROM ff_private.ff360_inventory_limit_revisions WHERE request_id=p_request;
 IF FOUND THEN
  IF old.recorded_by IS DISTINCT FROM actor OR old.request_hash IS DISTINCT FROM digest THEN RAISE EXCEPTION 'inventory limit request conflict' USING ERRCODE='23505';END IF;
  PERFORM ff_private.ff360_inventory_session_guard(p_branch); RETURN old.id;
 END IF;
 PERFORM ff_private.ff360_inventory_session_guard(p_branch);
 INSERT INTO ff_private.ff360_inventory_limit_revisions(request_id,request_hash,scope_branch_id,warehouse_id,material_id,unit_snapshot,minimum_quantity,maximum_quantity,source_ref,approval_ref,recorded_by,supersedes)
 VALUES(p_request,digest,p_branch,p_warehouse,p_material,p_unit,trim_scale(p_min),trim_scale(p_max),btrim(p_source),btrim(p_approval),actor,p_supersedes)
 RETURNING id INTO result;
 PERFORM ff_private.ff360_inventory_session_guard(p_branch); RETURN result;
END $function$
;
CREATE OR REPLACE FUNCTION ff_private.ff360_purchase_dev_guard(p_branch uuid)
 RETURNS void
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
BEGIN
 PERFORM ff_private.ff360_inventory_session_guard(p_branch);
END $function$
;
CREATE OR REPLACE FUNCTION ff_private.ff360_purchase_lot_guard()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
DECLARE r ff_private.ff360_purchase_receipts%ROWTYPE;l ff_private.ff360_purchase_order_lines%ROWTYPE;o ff_private.ff360_purchase_orders%ROWTYPE;m ff_private.ff360_inventory_movements%ROWTYPE;w ff_private.ff360_inventory_warehouses%ROWTYPE;prior ff_private.ff360_purchase_lot_evidence%ROWTYPE;canonical jsonb;
BEGIN
 PERFORM ff_private.ff360_purchase_dev_guard(NEW.scope_branch_id);
 IF NEW.recorded_by IS DISTINCT FROM auth.uid() THEN RAISE EXCEPTION 'lot evidence actor mismatch' USING ERRCODE='42501';END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended('ff360-lot-request:'||NEW.request_id::text,0));
 PERFORM ff_private.ff360_purchase_dev_guard(NEW.scope_branch_id);
 PERFORM pg_advisory_xact_lock(hashtextextended('ff360-lot-receipt:'||NEW.receipt_id::text,0));
 PERFORM ff_private.ff360_purchase_dev_guard(NEW.scope_branch_id);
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
 NEW.recorded_at:=clock_timestamp();PERFORM ff_private.ff360_purchase_dev_guard(NEW.scope_branch_id); RETURN NEW;
END $function$
;
CREATE OR REPLACE FUNCTION ff_private.ff360_purchase_match_invoice_dev(p_request uuid, p_branch uuid, p_supplier uuid, p_reference text, p_date date, p_total numeric, p_evidence text, p_approval text, p_receipts uuid[])
 RETURNS uuid
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
DECLARE old ff_private.ff360_purchase_invoice_matches%ROWTYPE; ids uuid[];digest text;key_id uuid;cnt bigint;expected numeric;ref text:=btrim(p_reference);evidence text:=btrim(p_evidence);approval text:=btrim(p_approval);rkey uuid;
BEGIN
 PERFORM ff_private.ff360_purchase_dev_guard(p_branch);
 IF p_request IS NULL OR p_supplier IS NULL OR p_date IS NULL OR p_date>(now() at time zone 'Asia/Aden')::date OR p_total IS NULL OR p_total::text IN ('NaN','Infinity','-Infinity') OR p_total<=0 OR p_total<>round(p_total,2) OR coalesce(length(ref),0) NOT BETWEEN 1 AND 160 OR coalesce(length(evidence),0) NOT BETWEEN 5 AND 300 OR coalesce(length(approval),0) NOT BETWEEN 5 AND 300 OR coalesce(cardinality(p_receipts),0) NOT BETWEEN 1 AND 100 THEN RAISE EXCEPTION 'invoice document and receipt evidence required' USING ERRCODE='22023';END IF;
 SELECT array_agg(DISTINCT x ORDER BY x) INTO ids FROM unnest(p_receipts) t(x) WHERE x IS NOT NULL;
 IF cardinality(ids) IS DISTINCT FROM cardinality(p_receipts) THEN RAISE EXCEPTION 'duplicate or empty receipt reference' USING ERRCODE='22023';END IF;
 digest:=encode(extensions.digest(jsonb_build_object('branch',p_branch,'supplier',p_supplier,'invoice',ref,'date',p_date,'total',p_total,'evidence',evidence,'approval',approval,'receipts',ids)::text,'sha256'),'hex');
 PERFORM pg_advisory_xact_lock(hashtextextended('ff360-purchase-invoice:'||p_request::text,0));
 PERFORM ff_private.ff360_purchase_dev_guard(p_branch);
 SELECT * INTO old FROM ff_private.ff360_purchase_invoice_matches WHERE request_id=p_request;
 IF FOUND THEN IF old.request_hash IS DISTINCT FROM digest OR old.reviewed_by IS DISTINCT FROM auth.uid() OR NOT old.sealed THEN RAISE EXCEPTION 'invoice match request conflict' USING ERRCODE='23505';END IF;PERFORM ff_private.ff360_purchase_dev_guard(p_branch); RETURN old.id;END IF;
 IF NOT EXISTS(SELECT 1 FROM ff_private.ff360_purchase_supplier_refs s WHERE s.supplier_id=p_supplier AND s.verified) THEN RAISE EXCEPTION 'verified supplier required' USING ERRCODE='22023';END IF;
 FOREACH rkey IN ARRAY ids LOOP
  PERFORM 1 FROM ff_private.ff360_purchase_receipts WHERE id=rkey FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'receipt unavailable' USING ERRCODE='22023';END IF;
 END LOOP;
 SELECT count(*),sum(round(r.received_quantity*l.quoted_unit_price,2)) INTO cnt,expected
 FROM ff_private.ff360_purchase_receipts r JOIN ff_private.ff360_purchase_order_lines l ON l.id=r.order_line_id JOIN ff_private.ff360_purchase_orders o ON o.id=l.order_id
 WHERE r.id=ANY(ids) AND o.supplier_id=p_supplier AND o.branch_id IS NOT DISTINCT FROM p_branch;
 IF cnt<>cardinality(ids) OR expected IS DISTINCT FROM p_total THEN RAISE EXCEPTION 'invoice quantity or price variance requires separate review' USING ERRCODE='22023';END IF;
 IF EXISTS(SELECT 1 FROM ff_private.ff360_purchase_invoice_match_lines WHERE receipt_id=ANY(ids)) THEN RAISE EXCEPTION 'receipt already matched to invoice' USING ERRCODE='23505';END IF;
 PERFORM ff_private.ff360_purchase_dev_guard(p_branch);
 INSERT INTO ff_private.ff360_purchase_invoice_matches(request_id,request_hash,supplier_id,branch_id,invoice_reference,invoice_date,invoice_total,evidence_ref,approval_ref,reviewed_by)
 VALUES(p_request,digest,p_supplier,p_branch,ref,p_date,p_total,evidence,approval,auth.uid()) RETURNING id INTO key_id;
 PERFORM ff_private.ff360_purchase_dev_guard(p_branch);
 INSERT INTO ff_private.ff360_purchase_invoice_match_lines(match_id,receipt_id,expected_amount)
 SELECT key_id,r.id,round(r.received_quantity*l.quoted_unit_price,2) FROM ff_private.ff360_purchase_receipts r JOIN ff_private.ff360_purchase_order_lines l ON l.id=r.order_line_id WHERE r.id=ANY(ids);
 UPDATE ff_private.ff360_purchase_invoice_matches SET sealed=true WHERE id=key_id;
 PERFORM ff_private.ff360_purchase_dev_guard(p_branch); RETURN key_id;
END $function$
;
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
 PERFORM ff_private.ff360_purchase_dev_guard(p_branch);
 SELECT * INTO old FROM ff_private.ff360_purchase_orders WHERE request_id=p_request;
 IF FOUND THEN IF old.approved_by IS DISTINCT FROM auth.uid() OR old.request_hash IS DISTINCT FROM digest THEN RAISE EXCEPTION 'purchase order request conflict' USING ERRCODE='23505';END IF;PERFORM ff_private.ff360_purchase_dev_guard(p_branch); RETURN old.id;END IF;
 IF NOT EXISTS(SELECT 1 FROM ff_private.ff360_purchase_supplier_refs WHERE supplier_id=p_supplier AND verified AND verification_ref IS NOT NULL) THEN RAISE EXCEPTION 'supplier identity not verified' USING ERRCODE='22023';END IF;
 SELECT * INTO w FROM ff_private.ff360_inventory_warehouses WHERE id=p_warehouse AND active FOR SHARE;
 IF NOT FOUND OR w.branch_id IS DISTINCT FROM p_branch OR (w.branch_id IS NOT NULL AND NOT ff_private.ff360_is_operating_branch(w.branch_id)) THEN RAISE EXCEPTION 'warehouse outside order scope' USING ERRCODE='42501';END IF;
 PERFORM ff_private.ff360_purchase_dev_guard(p_branch);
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
 PERFORM ff_private.ff360_purchase_dev_guard(p_branch);
 INSERT INTO ff_private.ff360_purchase_order_lines(order_id,line_no,material_id,purchase_unit,base_unit,unit_factor,ordered_quantity,ordered_base_quantity,quoted_unit_price,measurement_mode)
 VALUES(id_key,row_value.n,m.id,unit_value,m.base_unit,factor,qty,qty*factor,price,mode_value);
 END LOOP;PERFORM ff_private.ff360_purchase_dev_guard(p_branch); RETURN id_key;
END $function$
;
CREATE OR REPLACE FUNCTION ff_private.ff360_purchase_receive_measured_dev(p_request uuid, p_branch uuid, p_line uuid, p_quantity numeric, p_ref text, p_evidence text, p_approval text, p_measurements jsonb)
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
 PERFORM ff_private.ff360_purchase_dev_guard(p_branch);
 SELECT * INTO old FROM ff_private.ff360_purchase_receipts WHERE request_id=p_request;
 IF FOUND THEN IF old.received_by IS DISTINCT FROM auth.uid() OR old.request_hash IS DISTINCT FROM digest THEN RAISE EXCEPTION 'receipt request conflict' USING ERRCODE='23505';END IF;PERFORM ff_private.ff360_purchase_dev_guard(p_branch); RETURN old.id;END IF;
 SELECT * INTO l FROM ff_private.ff360_purchase_order_lines WHERE id=p_line FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'purchase line unavailable' USING ERRCODE='42501';END IF;
 SELECT * INTO o FROM ff_private.ff360_purchase_orders WHERE id=l.order_id AND branch_id IS NOT DISTINCT FROM p_branch;
 IF NOT FOUND THEN RAISE EXCEPTION 'purchase line outside branch scope' USING ERRCODE='42501';END IF;
 SELECT coalesce(sum(received_quantity),0) INTO received FROM ff_private.ff360_purchase_receipts WHERE order_line_id=l.id;
 IF received+p_quantity>l.ordered_quantity THEN RAISE EXCEPTION 'receipt exceeds authorized quantity or precision' USING ERRCODE='22023';END IF;
 IF NOT EXISTS(SELECT 1 FROM ff_private.ff360_inventory_materials WHERE id=l.material_id AND active AND base_unit=l.base_unit) THEN RAISE EXCEPTION 'material base unit changed' USING ERRCODE='22023';END IF;
 actual_base:=ff_private.ff360_receipt_base_quantity(l.measurement_mode,l.unit_factor,p_quantity,p_measurements);
 movement:=ff_private.ff360_inventory_move_dev(p_request,p_branch,'receipt',l.material_id,NULL,o.warehouse_id,actual_base,'PO-RECEIPT:'||p_request::text,'Receipt against authorized purchase',approval);
 PERFORM ff_private.ff360_purchase_dev_guard(p_branch);
 INSERT INTO ff_private.ff360_purchase_receipts(request_id,request_hash,order_line_id,stock_movement_id,receipt_reference,received_quantity,received_base_quantity,evidence_ref,approval_ref,received_by,package_measurements)
 VALUES(p_request,digest,l.id,movement,ref,p_quantity,actual_base,evidence,approval,auth.uid(),p_measurements) RETURNING id INTO id_key;
 PERFORM ff_private.ff360_purchase_dev_guard(p_branch); RETURN id_key;
END $function$
;
CREATE OR REPLACE FUNCTION ff_private.ff360_receive_dispatched_stock_dev(p_request uuid, p_dispatch uuid, p_quantity numeric, p_evidence text, p_approval text)
 RETURNS uuid
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
DECLARE d ff_private.ff360_stock_dispatches%ROWTYPE;old ff_private.ff360_stock_dispatch_receipts%ROWTYPE;move_key uuid;key_id uuid;digest text;evidence text:=btrim(p_evidence);approval text:=btrim(p_approval);
BEGIN
 PERFORM ff_private.ff360_purchase_dev_guard(NULL);
 IF p_request IS NULL OR p_dispatch IS NULL OR p_quantity IS NULL OR p_quantity::text IN ('NaN','Infinity','-Infinity') OR p_quantity<=0 OR p_quantity<>round(p_quantity,6) OR coalesce(length(evidence),0) NOT BETWEEN 5 AND 300 OR coalesce(length(approval),0) NOT BETWEEN 5 AND 300 THEN RAISE EXCEPTION 'receipt quantity and evidence required' USING ERRCODE='22023';END IF;
 digest:=encode(extensions.digest(jsonb_build_object('dispatch',p_dispatch,'qty',p_quantity,'evidence',evidence,'approval',approval)::text,'sha256'),'hex');
 PERFORM pg_advisory_xact_lock(hashtextextended('ff360-dispatch-receipt:'||p_request::text,0));
 PERFORM ff_private.ff360_purchase_dev_guard(NULL);
 SELECT * INTO old FROM ff_private.ff360_stock_dispatch_receipts WHERE request_id=p_request;
 IF FOUND THEN IF old.request_hash IS DISTINCT FROM digest OR old.received_by IS DISTINCT FROM auth.uid() THEN RAISE EXCEPTION 'dispatch receipt conflict' USING ERRCODE='23505';END IF;PERFORM ff_private.ff360_purchase_dev_guard(NULL); RETURN old.id;END IF;
 SELECT * INTO d FROM ff_private.ff360_stock_dispatches WHERE id=p_dispatch FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'dispatch unavailable' USING ERRCODE='22023';END IF;
 IF EXISTS(SELECT 1 FROM ff_private.ff360_stock_dispatch_receipts WHERE dispatch_id=d.id) THEN RAISE EXCEPTION 'dispatch already received' USING ERRCODE='23505';END IF;
 IF p_quantity IS DISTINCT FROM d.quantity THEN RAISE EXCEPTION 'quantity discrepancy requires separate review' USING ERRCODE='22023';END IF;
 IF NOT EXISTS(SELECT 1 FROM ff_private.ff360_inventory_materials WHERE id=d.material_id AND active AND base_unit=d.unit_snapshot) THEN RAISE EXCEPTION 'material unit changed' USING ERRCODE='22023';END IF;
 move_key:=ff_private.ff360_inventory_move_dev(p_request,NULL,'receipt',d.material_id,NULL,d.to_warehouse_id,d.quantity,'TRANSIT-RECEIVE:'||p_request::text,'Destination receipt confirmed',approval);
 PERFORM ff_private.ff360_purchase_dev_guard(NULL);
 INSERT INTO ff_private.ff360_stock_dispatch_receipts(request_id,request_hash,dispatch_id,receipt_movement_id,received_by,evidence_ref,approval_ref)
 VALUES(p_request,digest,d.id,move_key,auth.uid(),evidence,approval) RETURNING id INTO key_id;
 PERFORM ff_private.ff360_purchase_dev_guard(NULL); RETURN key_id;
END $function$
;
CREATE OR REPLACE FUNCTION ff_private.ff360_record_purchase_lots_dev(p_request uuid, p_branch uuid, p_receipt uuid, p_lots jsonb, p_source text, p_approval text, p_supersedes uuid DEFAULT NULL::uuid)
 RETURNS uuid
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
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
 PERFORM ff_private.ff360_purchase_dev_guard(p_branch);
 SELECT * INTO prior FROM ff_private.ff360_purchase_lot_evidence WHERE request_id=p_request;
 IF FOUND THEN IF prior.recorded_by IS DISTINCT FROM actor OR prior.request_hash IS DISTINCT FROM digest THEN RAISE EXCEPTION 'lot evidence request conflict' USING ERRCODE='23505';END IF;PERFORM ff_private.ff360_purchase_dev_guard(p_branch); RETURN prior.id;END IF;
 PERFORM ff_private.ff360_purchase_dev_guard(p_branch);
 INSERT INTO ff_private.ff360_purchase_lot_evidence(request_id,request_hash,receipt_id,scope_branch_id,warehouse_id,material_id,unit_snapshot,receipt_base_quantity,received_on,lots,source_ref,approval_ref,recorded_by,supersedes)
 VALUES(p_request,digest,p_receipt,p_branch,s.warehouse_id,s.material_id,s.base_unit,s.received_base_quantity,s.received_on,canonical,btrim(p_source),btrim(p_approval),actor,p_supersedes) RETURNING id INTO result;
 PERFORM ff_private.ff360_purchase_dev_guard(p_branch); RETURN result;
END $function$
;
CREATE OR REPLACE FUNCTION ff_private.ff360_record_supplier_payment_dev(p_request uuid, p_branch uuid, p_purchase_journal uuid, p_funding_map uuid, p_day date, p_amount numeric, p_ref text, p_evidence text, p_approval text)
 RETURNS uuid
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
DECLARE j ff_private.ff360_gl_entries%ROWTYPE;old ff_private.ff360_gl_entries%ROWTYPE;i ff_private.ff360_purchase_invoice_matches%ROWTYPE;g ff_private.ff360_purchase_gl_maps%ROWTYPE;f ff_private.ff360_supplier_funding_maps%ROWTYPE;ap ff_private.ff360_gl_accounts%ROWTYPE;fund ff_private.ff360_gl_accounts%ROWTYPE;payment_key uuid;key_id uuid;digest text;ref text:=btrim(p_ref);evidence text:=btrim(p_evidence);approval text:=btrim(p_approval);
BEGIN
 PERFORM ff_private.ff360_gl_dev_guard(p_branch);
 IF p_request IS NULL OR p_branch IS NULL OR p_purchase_journal IS NULL OR p_funding_map IS NULL OR p_day IS NULL OR p_day>public.ff_business_date(now()) OR p_amount IS NULL OR p_amount::text IN ('NaN','Infinity','-Infinity') OR p_amount<=0 OR p_amount<>round(p_amount,2) OR coalesce(length(ref),0) NOT BETWEEN 1 AND 160 OR coalesce(length(evidence),0) NOT BETWEEN 5 AND 300 OR coalesce(length(approval),0) NOT BETWEEN 5 AND 300 THEN RAISE EXCEPTION 'explicit payment evidence required' USING ERRCODE='22023';END IF;
 digest:=encode(extensions.digest(jsonb_build_object('branch',p_branch,'journal',p_purchase_journal,'funding_map',p_funding_map,'day',p_day,'amount',p_amount,'ref',ref,'evidence',evidence,'approval',approval)::text,'sha256'),'hex');
 PERFORM pg_advisory_xact_lock(hashtextextended('ff360-gl:'||p_request::text,0));
 PERFORM ff_private.ff360_gl_dev_guard(p_branch);
 SELECT * INTO old FROM ff_private.ff360_gl_entries WHERE request_id=p_request;
 IF FOUND THEN IF old.request_hash IS DISTINCT FROM digest OR old.created_by IS DISTINCT FROM auth.uid() OR old.source_kind<>'supplier_payment' OR NOT old.sealed THEN RAISE EXCEPTION 'supplier payment replay conflict' USING ERRCODE='23505';END IF;PERFORM ff_private.ff360_gl_dev_guard(p_branch); RETURN old.id;END IF;
 SELECT * INTO j FROM ff_private.ff360_gl_entries WHERE id=p_purchase_journal AND branch_id=p_branch AND source_kind='purchase_match' AND sealed FOR UPDATE;
 IF NOT FOUND OR p_day<j.business_date OR EXISTS(SELECT 1 FROM ff_private.ff360_gl_entries WHERE reversal_of=j.id AND sealed) THEN RAISE EXCEPTION 'active purchase journal required' USING ERRCODE='22023';END IF;
 SELECT * INTO STRICT i FROM ff_private.ff360_purchase_invoice_matches WHERE id=j.source_purchase_match_id AND sealed;
 IF ff_private.ff360_supplier_paid_amount(j.id)+p_amount>i.invoice_total THEN RAISE EXCEPTION 'payment exceeds outstanding supplier invoice' USING ERRCODE='22023';END IF;
 SELECT * INTO STRICT g FROM ff_private.ff360_purchase_gl_maps WHERE id=j.source_purchase_map_id;
 SELECT * INTO f FROM ff_private.ff360_supplier_funding_maps WHERE id=p_funding_map AND branch_id=p_branch AND active FOR SHARE;
 IF NOT FOUND THEN RAISE EXCEPTION 'approved funding mapping required' USING ERRCODE='22023';END IF;
 SELECT * INTO ap FROM ff_private.ff360_gl_accounts WHERE id=g.payable_account_id AND active AND account_class='liability' FOR SHARE;
 IF NOT FOUND THEN RAISE EXCEPTION 'payable account unavailable' USING ERRCODE='22023';END IF;
 SELECT * INTO fund FROM ff_private.ff360_gl_accounts WHERE id=f.funding_account_id AND active AND account_class='asset' FOR SHARE;
 IF NOT FOUND THEN RAISE EXCEPTION 'funding account unavailable' USING ERRCODE='22023';END IF;
 PERFORM ff_private.ff360_gl_dev_guard(p_branch);
 INSERT INTO ff_private.ff360_supplier_payment_evidence(request_id,request_hash,purchase_match_id,purchase_journal_id,branch_id,business_date,funding_map_id,payable_account_id,funding_account_id,method,external_ref,amount,evidence_ref,approval_ref,created_by)
 VALUES(p_request,digest,i.id,j.id,p_branch,p_day,f.id,ap.id,fund.id,f.method,ref,p_amount,evidence,approval,auth.uid()) RETURNING id INTO payment_key;
 PERFORM ff_private.ff360_gl_dev_guard(p_branch);
 INSERT INTO ff_private.ff360_gl_entries(request_id,branch_id,business_date,created_by,description,approval_ref,source_kind,source_supplier_payment_id,request_hash)
 VALUES(p_request,p_branch,p_day,auth.uid(),'Recorded supplier electronic payment evidence - development only',approval,'supplier_payment',payment_key,digest) RETURNING id INTO key_id;
 PERFORM ff_private.ff360_gl_dev_guard(p_branch);
 INSERT INTO ff_private.ff360_gl_lines(entry_id,line_no,account_id,account_code_snapshot,account_name_snapshot,debit,credit)
 VALUES(key_id,1,ap.id,ap.code,ap.name,p_amount,0),(key_id,2,fund.id,fund.code,fund.name,0,p_amount);
 UPDATE ff_private.ff360_gl_entries SET sealed=true WHERE id=key_id;PERFORM ff_private.ff360_gl_dev_guard(p_branch); RETURN key_id;
END $function$
;
DO $guard$ BEGIN
 IF EXISTS(SELECT FROM pg_temp.ff360_f8_scope_before b LEFT JOIN pg_proc p USING(oid) WHERE p.oid IS NULL OR ROW(p.proacl,p.proowner,p.provolatile,p.prosecdef,p.proconfig) IS DISTINCT FROM ROW(b.proacl,b.proowner,b.provolatile,b.prosecdef,b.proconfig)) THEN RAISE EXCEPTION 'F8 attributes changed';END IF;
END $guard$;
COMMIT;
