-- F8 / Decision 87. Consolidated final definition for clean installations.
-- Applied to development DB via migrations 20261204041746 and 20261204041830.
-- Protects NEW purchase orders only. Historical invoices, receipts and settlements untouched.
-- No commercial gate activation. Both reference shapes must contain the exact supplier UUID.
-- For environments with both migrations already applied, do not rerun this file.
BEGIN;
CREATE OR REPLACE FUNCTION ff_private.ff360_require_current_purchase_supplier(p_supplier uuid)
 RETURNS void
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
DECLARE st ff_private.ff360_supplier_sync_state%ROWTYPE; r ff_private.ff360_purchase_supplier_refs%ROWTYPE;
BEGIN
 SELECT * INTO st FROM ff_private.ff360_supplier_sync_state WHERE singleton FOR SHARE;
 IF NOT FOUND OR st.revision IS NULL OR st.revision<1 OR st.requested_revision IS NULL OR st.requested_revision>st.revision THEN
  RAISE EXCEPTION 'supplier source revision pending or unavailable' USING ERRCODE='55000';
 END IF;
 SELECT * INTO r FROM ff_private.ff360_purchase_supplier_refs WHERE supplier_id=p_supplier FOR SHARE;
 IF NOT FOUND OR NOT r.source_present OR NOT r.verified OR nullif(btrim(r.verification_ref),'') IS NULL
    OR r.source_revision IS DISTINCT FROM st.revision
    OR r.knowledge_source IS DISTINCT FROM 'Fresh Fries Knowledge Hub'
    OR (r.knowledge_record_ref IS DISTINCT FROM ('kh.الموردون/'||p_supplier::text)
        AND r.knowledge_record_ref IS DISTINCT FROM ('kh.الموردون/'||nullif(btrim(r.master_data->>'source_code'),'')||'/'||p_supplier::text))
    OR r.master_data->>'relationship_status' IS DISTINCT FROM 'نشط' THEN
  RAISE EXCEPTION 'supplier not eligible for new purchase' USING ERRCODE='22023';
 END IF;
END $function$;
REVOKE ALL ON FUNCTION ff_private.ff360_require_current_purchase_supplier(uuid) FROM PUBLIC,anon,authenticated;
CREATE OR REPLACE FUNCTION ff_private.ff360_purchase_order_supplier_source_guard()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
BEGIN
 PERFORM ff_private.ff360_require_current_purchase_supplier(NEW.supplier_id);
 RETURN NEW;
END $function$;
REVOKE ALL ON FUNCTION ff_private.ff360_purchase_order_supplier_source_guard() FROM PUBLIC,anon,authenticated;
CREATE TRIGGER ff360_po_current_supplier_guard BEFORE INSERT ON ff_private.ff360_purchase_orders
FOR EACH ROW EXECUTE FUNCTION ff_private.ff360_purchase_order_supplier_source_guard();
COMMIT;
