-- Applied migration 20261204091146
-- F7 storage integrity: reinforce existing private invoice, collection and refund commands.
-- No new permission, policy, actual data, commercial numbering or gate change.
SET LOCAL lock_timeout='3s';
LOCK TABLE ff_private.ff360_pos_invoices,ff_private.ff360_pos_collections,ff_private.ff360_pos_refunds IN SHARE ROW EXCLUSIVE MODE;
DO $qa$ BEGIN
 IF EXISTS(SELECT 1 FROM ff_private.ff360_pos_invoices) OR EXISTS(SELECT 1 FROM ff_private.ff360_pos_collections) OR EXISTS(SELECT 1 FROM ff_private.ff360_pos_refunds) OR NOT EXISTS(SELECT 1 FROM ff_private.ff360_financial_dev_gate WHERE singleton AND NOT enabled) THEN RAISE EXCEPTION 'review nonempty transaction history or active gate separately';END IF;
END $qa$;
CREATE FUNCTION ff_private.ff360_pos_snapshot_amount_valid(p_lines jsonb,p_subtotal numeric,p_fee numeric)
RETURNS boolean LANGUAGE plpgsql IMMUTABLE SET search_path TO '' AS $fn$
DECLARE x jsonb;q numeric;p numeric;t numeric;total numeric:=0;
BEGIN
 IF jsonb_typeof(p_lines) IS DISTINCT FROM 'array' OR p_subtotal IS NULL OR p_fee IS NULL OR p_subtotal::text IN ('NaN','Infinity','-Infinity') OR p_fee::text IN ('NaN','Infinity','-Infinity') OR p_subtotal<0 OR p_fee<0 OR p_subtotal<>round(p_subtotal,2) OR p_fee<>round(p_fee,2) THEN RETURN false;END IF;
 IF jsonb_array_length(p_lines) NOT BETWEEN 1 AND 100 OR octet_length(p_lines::text)>250000 THEN RETURN false;END IF;
 FOR x IN SELECT value FROM jsonb_array_elements(p_lines) LOOP
  IF jsonb_typeof(x) IS DISTINCT FROM 'object' OR jsonb_typeof(x->'name') IS DISTINCT FROM 'string' OR length(btrim(x->>'name'))=0 OR jsonb_typeof(x->'quantity') IS DISTINCT FROM 'number' OR jsonb_typeof(x->'unit_price') IS DISTINCT FROM 'number' OR jsonb_typeof(x->'line_total') IS DISTINCT FROM 'number' THEN RETURN false;END IF;
  q:=(x->>'quantity')::numeric;p:=(x->>'unit_price')::numeric;t:=(x->>'line_total')::numeric;
  IF q NOT BETWEEN 1 AND 100 OR q<>trunc(q) OR p<0 OR p<>round(p,2) OR t<>q*p THEN RETURN false;END IF;
  total:=total+t;
 END LOOP;
 RETURN total=p_subtotal AND total+p_fee<10000000000000000;
END $fn$;
REVOKE ALL ON FUNCTION ff_private.ff360_pos_snapshot_amount_valid(jsonb,numeric,numeric) FROM PUBLIC,anon,authenticated,service_role;
CREATE FUNCTION ff_private.ff360_pos_storage_integrity()
RETURNS trigger LANGUAGE plpgsql SET search_path TO '' AS $fn$
DECLARE s ff_private.ff360_cashbox_shifts%ROWTYPE;d ff_private.ff360_pos_drafts%ROWTYPE;i ff_private.ff360_pos_invoices%ROWTYPE;c ff_private.ff360_pos_collections%ROWTYPE;paid numeric;refunded numeric;available numeric;h text;
BEGIN
 PERFORM ff_private.ff360_financial_dev_guard(NEW.branch_id);
 -- Keep existing shift -> invoice -> collection/draft lock order; preserve immutable histories.
 IF TG_TABLE_NAME='ff360_pos_invoices' THEN
  IF NEW.issued_by IS DISTINCT FROM auth.uid() THEN RAISE EXCEPTION 'invoice actor mismatch' USING ERRCODE='42501';END IF;
 ELSIF TG_TABLE_NAME='ff360_pos_collections' THEN
  IF NEW.collected_by IS DISTINCT FROM auth.uid() THEN RAISE EXCEPTION 'collection actor mismatch' USING ERRCODE='42501';END IF;
 ELSIF TG_TABLE_NAME='ff360_pos_refunds' THEN
  IF NEW.approved_by IS DISTINCT FROM auth.uid() THEN RAISE EXCEPTION 'refund actor mismatch' USING ERRCODE='42501';END IF;
 ELSE RAISE EXCEPTION 'unexpected financial storage target' USING ERRCODE='42501';END IF;
 SELECT * INTO s FROM ff_private.ff360_cashbox_shifts WHERE id=NEW.shift_id AND branch_id=NEW.branch_id AND state='open' FOR UPDATE;
 IF NOT FOUND OR s.business_date IS DISTINCT FROM public.ff_business_date(now()) THEN RAISE EXCEPTION 'current open shift required' USING ERRCODE='55000';END IF;
 IF TG_TABLE_NAME='ff360_pos_invoices' THEN
  SELECT * INTO d FROM ff_private.ff360_pos_drafts WHERE id=NEW.draft_id AND branch_id=NEW.branch_id FOR UPDATE;
  IF NOT FOUND OR ROW(d.channel,d.items_subtotal,d.delivery_fee,d.lines) IS DISTINCT FROM ROW(NEW.channel,NEW.items_subtotal,NEW.delivery_fee,NEW.lines) OR NEW.business_date IS DISTINCT FROM s.business_date OR NEW.technical_number IS DISTINCT FROM 'DEV-'||NEW.id::text OR NOT ff_private.ff360_pos_snapshot_amount_valid(NEW.lines,NEW.items_subtotal,NEW.delivery_fee) THEN RAISE EXCEPTION 'invoice differs from scoped source snapshot' USING ERRCODE='22023';END IF;
  IF d.channel='local' THEN
   SELECT snapshot_hash INTO STRICT h FROM ff_private.ff360_menu_sync_state WHERE singleton FOR SHARE;
   IF h IS DISTINCT FROM d.catalog_hash THEN RAISE EXCEPTION 'catalog revision changed' USING ERRCODE='22023';END IF;
  END IF;
  RETURN NEW;
 END IF;
 IF NEW.amount IS NULL OR NEW.amount::text IN ('NaN','Infinity','-Infinity') OR NEW.amount<=0 OR NEW.method NOT IN ('cash','wallet','bank') OR (NEW.method='cash' AND NEW.external_ref IS NOT NULL) OR (NEW.method<>'cash' AND (coalesce(length(btrim(NEW.external_ref)),0) NOT BETWEEN 1 AND 160 OR NEW.external_ref IS DISTINCT FROM btrim(NEW.external_ref))) THEN RAISE EXCEPTION 'invalid financial amount or reference' USING ERRCODE='22023';END IF;
 SELECT * INTO i FROM ff_private.ff360_pos_invoices WHERE id=NEW.invoice_id AND branch_id=NEW.branch_id FOR UPDATE;
 IF NOT FOUND OR i.total IS NULL OR i.total::text IN ('NaN','Infinity','-Infinity') THEN RAISE EXCEPTION 'scoped invoice unavailable' USING ERRCODE='42501';END IF;
 IF TG_TABLE_NAME='ff360_pos_collections' THEN
  SELECT coalesce(sum(amount),0) INTO paid FROM ff_private.ff360_pos_collections WHERE invoice_id=i.id;
  IF paid::text IN ('NaN','Infinity','-Infinity') OR paid+NEW.amount>i.total THEN RAISE EXCEPTION 'collection exceeds invoice amount' USING ERRCODE='22023';END IF;
 ELSE
  SELECT * INTO c FROM ff_private.ff360_pos_collections WHERE id=NEW.collection_id AND invoice_id=i.id AND branch_id=i.branch_id FOR UPDATE;
  IF NOT FOUND OR c.method IS DISTINCT FROM NEW.method OR c.amount::text IN ('NaN','Infinity','-Infinity') OR (NEW.external_ref IS NOT NULL AND NEW.external_ref=c.external_ref) OR coalesce(length(btrim(NEW.reason)),0) NOT BETWEEN 5 AND 500 OR coalesce(length(btrim(NEW.approval_ref)),0) NOT BETWEEN 5 AND 300 THEN RAISE EXCEPTION 'refund original collection or approval invalid' USING ERRCODE='22023';END IF;
  SELECT coalesce(sum(amount),0) INTO refunded FROM ff_private.ff360_pos_refunds WHERE collection_id=c.id;
  IF refunded::text IN ('NaN','Infinity','-Infinity') OR refunded+NEW.amount>c.amount THEN RAISE EXCEPTION 'refund exceeds original collection' USING ERRCODE='22023';END IF;
  IF c.method='cash' THEN
   available:=ff_private.ff360_cashbox_available_cash(s.id);
   IF available IS NULL OR available::text IN ('NaN','Infinity','-Infinity') OR available<NEW.amount THEN RAISE EXCEPTION 'insufficient development cash in refund shift' USING ERRCODE='22023';END IF;
  END IF;
 END IF;
 RETURN NEW;
END $fn$;
REVOKE ALL ON FUNCTION ff_private.ff360_pos_storage_integrity() FROM PUBLIC,anon,authenticated,service_role;
CREATE TRIGGER ff360_00_invoice_storage_integrity BEFORE INSERT ON ff_private.ff360_pos_invoices FOR EACH ROW EXECUTE FUNCTION ff_private.ff360_pos_storage_integrity();
CREATE TRIGGER ff360_00_collection_storage_integrity BEFORE INSERT ON ff_private.ff360_pos_collections FOR EACH ROW EXECUTE FUNCTION ff_private.ff360_pos_storage_integrity();
CREATE TRIGGER ff360_00_refund_storage_integrity BEFORE INSERT ON ff_private.ff360_pos_refunds FOR EACH ROW EXECUTE FUNCTION ff_private.ff360_pos_storage_integrity();
DO $qa$
DECLARE j jsonb:='[{"name":"QA line","quantity":2,"unit_price":12.25,"line_total":24.50}]'; denied boolean;h int:=0;u uuid:=gen_random_uuid();
BEGIN
 IF NOT ff_private.ff360_pos_snapshot_amount_valid(j,24.50,3) THEN RAISE EXCEPTION 'valid snapshot rejected';END IF;h:=h+1;
 IF ff_private.ff360_pos_snapshot_amount_valid(j,24.51,3) THEN RAISE EXCEPTION 'subtotal mismatch accepted';END IF;h:=h+1;
 IF ff_private.ff360_pos_snapshot_amount_valid(jsonb_set(j,'{0,line_total}','24.51'),24.51,3) THEN RAISE EXCEPTION 'line mismatch accepted';END IF;h:=h+1;
 IF ff_private.ff360_pos_snapshot_amount_valid(jsonb_set(j,'{0,quantity}','1.5'),24.5,3) OR ff_private.ff360_pos_snapshot_amount_valid(jsonb_set(j,'{0,unit_price}','12.251'),24.5,3) THEN RAISE EXCEPTION 'invalid precision accepted';END IF;h:=h+1;
 IF ff_private.ff360_pos_snapshot_amount_valid(j,'NaN'::numeric,0) OR ff_private.ff360_pos_snapshot_amount_valid(j,24.5,-1) THEN RAISE EXCEPTION 'invalid amount accepted';END IF;h:=h+1;
 IF ff_private.ff360_pos_snapshot_amount_valid('[]',0,0) OR ff_private.ff360_pos_snapshot_amount_valid('[{"name":" ","quantity":1,"unit_price":0,"line_total":0}]',0,0) THEN RAISE EXCEPTION 'invalid line accepted';END IF;h:=h+1;
 IF NOT ff_private.ff360_pos_snapshot_amount_valid('[{"name":"QA free item","quantity":1,"unit_price":0,"line_total":0}]',0,0) THEN RAISE EXCEPTION 'zero priced line unsupported';END IF;h:=h+1;
 denied:=false;BEGIN INSERT INTO ff_private.ff360_pos_invoices(id,draft_id,request_id,shift_id,branch_id,issued_by,business_date,channel,technical_number,items_subtotal,delivery_fee,lines) VALUES(u,u,u,u,u,u,current_date,'local','DEV-'||u::text,24.5,3,j);EXCEPTION WHEN insufficient_privilege THEN denied:=true;END;
 IF NOT denied THEN RAISE EXCEPTION 'unbound direct invoice accepted';END IF;h:=h+1;
 denied:=false;BEGIN INSERT INTO ff_private.ff360_pos_collections(request_id,invoice_id,shift_id,branch_id,collected_by,method,amount) VALUES(u,u,u,u,u,'cash',1);EXCEPTION WHEN insufficient_privilege THEN denied:=true;END;
 IF NOT denied THEN RAISE EXCEPTION 'unbound direct collection accepted';END IF;h:=h+1;
 denied:=false;BEGIN INSERT INTO ff_private.ff360_pos_refunds(request_id,collection_id,invoice_id,shift_id,branch_id,approved_by,amount,method,reason,approval_ref) VALUES(u,u,u,u,u,u,1,'cash','QA reason','QA approval');EXCEPTION WHEN insufficient_privilege THEN denied:=true;END;
 IF NOT denied THEN RAISE EXCEPTION 'unbound direct refund accepted';END IF;h:=h+1;
 IF (SELECT count(*) FROM pg_trigger WHERE tgname IN ('ff360_00_invoice_storage_integrity','ff360_00_collection_storage_integrity','ff360_00_refund_storage_integrity') AND tgenabled='O')<>3 THEN RAISE EXCEPTION 'guard coverage mismatch';END IF;h:=h+1;
 IF EXISTS(SELECT 1 FROM unnest(ARRAY['anon','authenticated','service_role']) r WHERE has_function_privilege(r,'ff_private.ff360_pos_storage_integrity()','EXECUTE') OR has_function_privilege(r,'ff_private.ff360_pos_snapshot_amount_valid(jsonb,numeric,numeric)','EXECUTE')) THEN RAISE EXCEPTION 'unexpected client grant';END IF;h:=h+1;
 IF EXISTS(SELECT 1 FROM ff_private.ff360_pos_invoices) OR EXISTS(SELECT 1 FROM ff_private.ff360_pos_collections) OR EXISTS(SELECT 1 FROM ff_private.ff360_pos_refunds) OR NOT EXISTS(SELECT 1 FROM ff_private.ff360_financial_dev_gate WHERE singleton AND NOT enabled) THEN RAISE EXCEPTION 'unexpected financial rows or gate activation';END IF;h:=h+1;
 IF h<>13 THEN RAISE EXCEPTION 'QA count mismatch';END IF;
END $qa$;

