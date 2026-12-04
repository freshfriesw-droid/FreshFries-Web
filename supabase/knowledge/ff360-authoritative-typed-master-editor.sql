-- Typed authoritative write path for supplier and employee reference fields.
-- No transaction, permission, salary, approval or arbitrary SQL writes.
BEGIN;
CREATE TABLE kh.ff360_master_edit_receipts(
 request_id uuid PRIMARY KEY,request_hash text NOT NULL CHECK(request_hash ~ '^[0-9a-f]{64}$'),actor_id uuid NOT NULL,
 domain text NOT NULL CHECK(domain IN ('supplier','employee')),record_key text NOT NULL,result jsonb NOT NULL,created_at timestamptz NOT NULL DEFAULT clock_timestamp());
ALTER TABLE kh.ff360_master_edit_receipts ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON kh.ff360_master_edit_receipts FROM PUBLIC,anon,authenticated,service_role;
CREATE FUNCTION kh.ff360_apply_master_edit(p jsonb,p_signature text) RETURNS jsonb LANGUAGE plpgsql SET search_path TO '' AS $fn$
DECLARE secret_key text;expected_signature text;req uuid;actor_key uuid;epoch bigint;domain text;operation text;id_key text;expected_hash text;fields jsonb;merged jsonb;old_data jsonb;k text;row_key text;source_code text;request_hash text;old_receipt kh.ff360_master_edit_receipts%ROWTYPE;result jsonb;rev bigint;next_code int;
BEGIN
 IF jsonb_typeof(p) IS DISTINCT FROM 'object' OR octet_length(p::text)>40000 OR p_signature IS NULL OR p_signature !~ '^[a-f0-9]{64}$' THEN RAISE EXCEPTION 'invalid master edit envelope' USING ERRCODE='42501';END IF;
 SELECT decrypted_secret INTO STRICT secret_key FROM vault.decrypted_secrets WHERE name='ff360_master_edit_verification_key';
 expected_signature:=encode(extensions.hmac('ff360-master-edit-v1:'||p::text,secret_key,'sha256'),'hex');
 IF expected_signature IS DISTINCT FROM p_signature THEN RAISE EXCEPTION 'invalid master edit signature' USING ERRCODE='42501';END IF;
 epoch:=(p->>'issued_at')::bigint;req:=(p->>'request_id')::uuid;actor_key:=(p->>'actor_id')::uuid;domain:=p->>'domain';operation:=p->>'operation';id_key:=p->>'record_key';expected_hash:=p->>'expected_hash';fields:=p->'fields';
 IF epoch IS NULL OR abs(extract(epoch from clock_timestamp())-epoch)>180 OR req IS NULL OR actor_key IS NULL OR domain NOT IN ('supplier','employee') OR operation NOT IN ('create','update') OR jsonb_typeof(fields) IS DISTINCT FROM 'object' OR fields='{}'::jsonb OR (operation='create' AND (id_key IS NOT NULL OR expected_hash IS NOT NULL)) OR (operation='update' AND (id_key IS NULL OR expected_hash IS NULL OR expected_hash !~ '^[a-f0-9]{64}$')) THEN RAISE EXCEPTION 'invalid edit request' USING ERRCODE='22023';END IF;
 request_hash:=encode(extensions.digest((p-'issued_at')::text,'sha256'),'hex');
 PERFORM pg_advisory_xact_lock(hashtextextended('ff360-master-edit:'||req::text,0));
 SELECT * INTO old_receipt FROM kh.ff360_master_edit_receipts WHERE request_id=req;
 IF FOUND THEN IF old_receipt.request_hash IS DISTINCT FROM request_hash THEN RAISE EXCEPTION 'edit request conflict' USING ERRCODE='23505';END IF;RETURN old_receipt.result;END IF;
 FOR k IN SELECT jsonb_object_keys(fields) LOOP
 IF coalesce(jsonb_typeof(fields->k),'missing') NOT IN ('string','null') OR length(fields->>k)>4000 OR
 (domain='supplier' AND k NOT IN ('name','trade_name','materials','phone','whatsapp','address','payment_method','relationship_status','notes','financial_dealing_type')) OR
 (domain='employee' AND k NOT IN ('name','branch','duties','phone','regular_hours','weekly_rest')) THEN RAISE EXCEPTION 'field outside allowed reference scope' USING ERRCODE='22023';END IF;
 END LOOP;
 source_code:='FF360-MASTER-EDIT-'||req::text;
 IF operation='update' THEN
 IF domain='supplier' THEN
 PERFORM 1 FROM kh."الموردون" WHERE ff360_supplier_id=id_key::uuid FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'supplier unavailable' USING ERRCODE='22023';END IF;
 SELECT jsonb_build_object('name',"اسم_المورد",'trade_name',"الاسم_التجاري",'materials',"المادة_أو_البيان",'phone',"الهاتف",'whatsapp',"واتساب",'address',"العنوان",'payment_method',"طريقة_السداد",'relationship_status',"حالة_التعامل",'notes',"ملاحظات_إضافية",'financial_dealing_type',"نوع_التعامل_المالي",'source_code',"رمز_المصدر") INTO STRICT old_data FROM kh."الموردون" WHERE ff360_supplier_id=id_key::uuid;
 ELSE
 PERFORM 1 FROM kh."الموظفون" WHERE "الرقم_الوظيفي"=id_key FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'employee unavailable' USING ERRCODE='22023';END IF;
 SELECT jsonb_build_object('name',"الاسم",'branch',"الفرع_أو_الإدارة",'duties',"الوظيفة_والمهام",'phone',"الهاتف",'regular_hours',"الدوام_الاعتيادي",'weekly_rest',"الإجازة_الأسبوعية",'data_source',"مصدر_البيانات",'schedule_source',"مصدر_الدوام") INTO STRICT old_data FROM kh."الموظفون" WHERE "الرقم_الوظيفي"=id_key;
 END IF;
 IF encode(extensions.digest(old_data::text,'sha256'),'hex') IS DISTINCT FROM expected_hash THEN RAISE EXCEPTION 'source changed; refresh before editing' USING ERRCODE='40001';END IF;
 ELSE old_data:='{}'::jsonb;END IF;
 merged:=old_data||fields;
 IF coalesce(length(btrim(merged->>'name')),0) NOT BETWEEN 1 AND 300 OR (domain='supplier' AND coalesce(length(btrim(merged->>'phone')),0) NOT BETWEEN 1 AND 300) OR (domain='employee' AND (coalesce(length(btrim(merged->>'branch')),0) NOT BETWEEN 1 AND 300 OR coalesce(length(btrim(merged->>'duties')),0) NOT BETWEEN 1 AND 1000)) THEN RAISE EXCEPTION 'required reference field missing' USING ERRCODE='22023';END IF;
 PERFORM set_config('kh.change_reason','Owner interface reference edit '||req::text,true);
 INSERT INTO kh."البنود_والمعلومات"("رقم_القسم","رمز_البند","العنوان","المحتوى","الحالة")
 VALUES(CASE WHEN domain='supplier' THEN 12 ELSE 10 END,source_code,'تعديل مرجعي من واجهة الإدارة',jsonb_build_object('request_id',req,'actor_id',actor_key,'domain',domain,'operation',operation,'scope','reference_only','purchase_or_account_approval',false),'معتمد');
 IF domain='supplier' THEN
 IF operation='create' THEN
 INSERT INTO kh."الموردون"("اسم_المورد","الهاتف","المادة_أو_البيان","الاسم_التجاري","واتساب","العنوان","طريقة_السداد","حالة_التعامل","ملاحظات_إضافية","نوع_التعامل_المالي","رمز_المصدر")
 VALUES(merged->>'name',merged->>'phone',merged->>'materials',merged->>'trade_name',merged->>'whatsapp',merged->>'address',merged->>'payment_method',merged->>'relationship_status',merged->>'notes',merged->>'financial_dealing_type',source_code) RETURNING ff360_supplier_id::text INTO row_key;
 ELSE
 UPDATE kh."الموردون" SET "اسم_المورد"=merged->>'name',"الهاتف"=merged->>'phone',"المادة_أو_البيان"=merged->>'materials',"الاسم_التجاري"=merged->>'trade_name',"واتساب"=merged->>'whatsapp',"العنوان"=merged->>'address',"طريقة_السداد"=merged->>'payment_method',"حالة_التعامل"=merged->>'relationship_status',"ملاحظات_إضافية"=merged->>'notes',"نوع_التعامل_المالي"=merged->>'financial_dealing_type' WHERE ff360_supplier_id=id_key::uuid RETURNING ff360_supplier_id::text INTO row_key;
 END IF;
 ELSE
 IF operation='create' THEN
 PERFORM pg_advisory_xact_lock(hashtextextended('ff360-employee-code',0));
 SELECT coalesce(max(substring("الرقم_الوظيفي" from 8)::int),0)+1 INTO next_code FROM kh."الموظفون" WHERE "الرقم_الوظيفي" ~ '^FF-EMP-[0-9]{4}$';
 IF next_code>9999 THEN RAISE EXCEPTION 'employee code capacity reached' USING ERRCODE='22023';END IF;
 row_key:='FF-EMP-'||lpad(next_code::text,4,'0');
 INSERT INTO kh."الموظفون"("الرقم_الوظيفي","الاسم","الفرع_أو_الإدارة","الوظيفة_والمهام","الهاتف","الدوام_الاعتيادي","الإجازة_الأسبوعية","مصدر_البيانات","مصدر_الدوام")
 VALUES(row_key,merged->>'name',merged->>'branch',merged->>'duties',merged->>'phone',merged->>'regular_hours',merged->>'weekly_rest',source_code,source_code);
 ELSE
 UPDATE kh."الموظفون" SET "الاسم"=merged->>'name',"الفرع_أو_الإدارة"=merged->>'branch',"الوظيفة_والمهام"=merged->>'duties',"الهاتف"=merged->>'phone',"الدوام_الاعتيادي"=merged->>'regular_hours',"الإجازة_الأسبوعية"=merged->>'weekly_rest',"مصدر_البيانات"=source_code,"مصدر_الدوام"=CASE WHEN fields ? 'regular_hours' OR fields ? 'weekly_rest' THEN source_code ELSE "مصدر_الدوام" END WHERE "الرقم_الوظيفي"=id_key RETURNING "الرقم_الوظيفي" INTO row_key;
 END IF;
 END IF;
 SELECT revision INTO STRICT rev FROM kh.ff360_supplier_sync_source WHERE singleton;
 result:=jsonb_build_object('saved',true,'record_key',row_key,'revision',rev,'source','knowledge_hub','purchase_or_account_approval',false);
 INSERT INTO kh.ff360_master_edit_receipts(request_id,request_hash,actor_id,domain,record_key,result) VALUES(req,request_hash,actor_key,domain,row_key,result);
 RETURN result;
END $fn$;
REVOKE ALL ON FUNCTION kh.ff360_apply_master_edit(jsonb,text) FROM PUBLIC,anon,authenticated,service_role;
DO $qa$
DECLARE k text;p jsonb;sig text;res jsonb;id text;h text;n bigint;
BEGIN
 SELECT decrypted_secret INTO STRICT k FROM vault.decrypted_secrets WHERE name='ff360_master_edit_verification_key';
 SELECT count(*) INTO n FROM kh."الموردون";
 BEGIN
 p:=jsonb_build_object('request_id',gen_random_uuid(),'actor_id',gen_random_uuid(),'issued_at',floor(extract(epoch from now()))::bigint,'domain','supplier','operation','create','record_key',NULL,'expected_hash',NULL,'fields',jsonb_build_object('name','QA synthetic supplier only','phone','QA synthetic phone'));
 BEGIN PERFORM kh.ff360_apply_master_edit(p,repeat('0',64));RAISE EXCEPTION 'forged write accepted';EXCEPTION WHEN insufficient_privilege THEN NULL;END;
 sig:=encode(extensions.hmac('ff360-master-edit-v1:'||p::text,k,'sha256'),'hex');
 res:=kh.ff360_apply_master_edit(p,sig);id:=res->>'record_key';
 IF id IS NULL OR NOT EXISTS(SELECT 1 FROM kh."الموردون" WHERE ff360_supplier_id=id::uuid) THEN RAISE EXCEPTION 'create failed';END IF;
 IF kh.ff360_apply_master_edit(p,sig) IS DISTINCT FROM res THEN RAISE EXCEPTION 'replay failed';END IF;
 SELECT encode(extensions.digest((x-'supplier_id')::text,'sha256'),'hex') INTO STRICT h FROM kh.ff360_supplier_sync_source s CROSS JOIN LATERAL jsonb_array_elements(kh.ff360_supplier_snapshot(s.reader_fingerprint)->'rows') a(x) WHERE x->>'supplier_id'=id;
 p:=p||jsonb_build_object('request_id',gen_random_uuid(),'operation','update','record_key',id,'expected_hash',h,'fields',jsonb_build_object('trade_name','QA revised'));
 sig:=encode(extensions.hmac('ff360-master-edit-v1:'||p::text,k,'sha256'),'hex');
 PERFORM kh.ff360_apply_master_edit(p,sig);
 IF NOT EXISTS(SELECT 1 FROM kh."الموردون" WHERE ff360_supplier_id=id::uuid AND "الاسم_التجاري"='QA revised') THEN RAISE EXCEPTION 'update failed';END IF;
 p:=p||jsonb_build_object('request_id',gen_random_uuid());sig:=encode(extensions.hmac('ff360-master-edit-v1:'||p::text,k,'sha256'),'hex');
 BEGIN PERFORM kh.ff360_apply_master_edit(p,sig);RAISE EXCEPTION 'stale source accepted';EXCEPTION WHEN serialization_failure THEN NULL;END;
 RAISE EXCEPTION USING ERRCODE='ZX001',MESSAGE='rollback master write fixture';
 EXCEPTION WHEN SQLSTATE 'ZX001' THEN NULL;END;
 IF (SELECT count(*) FROM kh."الموردون")<>n OR EXISTS(SELECT 1 FROM kh.ff360_master_edit_receipts) THEN RAISE EXCEPTION 'fixture residue';END IF;
END $qa$;
COMMIT;