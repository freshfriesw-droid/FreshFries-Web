-- F8/F10: private authoritative supplier snapshot; no source data edit or implicit approval.
BEGIN;
CREATE TABLE kh.ff360_supplier_sync_source(
 singleton boolean PRIMARY KEY DEFAULT true CHECK(singleton), revision bigint NOT NULL DEFAULT 1 CHECK(revision>0),
 changed_at timestamptz NOT NULL DEFAULT clock_timestamp(), reader_fingerprint text NOT NULL CHECK(reader_fingerprint ~ '^[0-9a-f]{64}$'));
ALTER TABLE kh.ff360_supplier_sync_source ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON kh.ff360_supplier_sync_source FROM PUBLIC,anon,authenticated,service_role;
CREATE FUNCTION kh.ff360_supplier_sync_bump() RETURNS trigger LANGUAGE plpgsql SET search_path TO '' AS $fn$
BEGIN UPDATE kh.ff360_supplier_sync_source SET revision=revision+1,changed_at=clock_timestamp() WHERE singleton;RETURN NULL;END $fn$;
CREATE TRIGGER ff360_supplier_sync_bump AFTER INSERT OR UPDATE OR DELETE ON kh."الموردون" FOR EACH STATEMENT EXECUTE FUNCTION kh.ff360_supplier_sync_bump();
CREATE FUNCTION kh.ff360_supplier_snapshot(p_fingerprint text) RETURNS jsonb LANGUAGE plpgsql STABLE SET search_path TO '' AS $fn$
DECLARE st kh.ff360_supplier_sync_source%ROWTYPE; r jsonb;
BEGIN
 SELECT * INTO STRICT st FROM kh.ff360_supplier_sync_source WHERE singleton;
 IF p_fingerprint IS DISTINCT FROM st.reader_fingerprint THEN RAISE EXCEPTION 'supplier reader not authorized' USING ERRCODE='42501';END IF;
 SELECT coalesce(jsonb_agg(jsonb_build_object('supplier_id',ff360_supplier_id,'name',"اسم_المورد",'trade_name',"الاسم_التجاري",'materials',"المادة_أو_البيان",'phone',"الهاتف",'whatsapp',"واتساب",'address',"العنوان",'payment_method',"طريقة_السداد",'relationship_status',"حالة_التعامل",'notes',"ملاحظات_إضافية",'financial_dealing_type',"نوع_التعامل_المالي",'source_code',"رمز_المصدر") ORDER BY ff360_supplier_id),'[]'::jsonb) INTO r FROM kh."الموردون";
 RETURN jsonb_build_object('schema_version',1,'source','bnlwciukxfpsmdbjhclr','revision',st.revision,'changed_at',st.changed_at,'rows',r,'hash',encode(extensions.digest(r::text,'sha256'),'hex'));
END $fn$;
REVOKE ALL ON FUNCTION kh.ff360_supplier_sync_bump(),kh.ff360_supplier_snapshot(text) FROM PUBLIC,anon,authenticated,service_role;
COMMIT;