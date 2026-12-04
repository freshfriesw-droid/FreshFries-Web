BEGIN;
CREATE FUNCTION kh.ff360_employee_master_snapshot() RETURNS jsonb LANGUAGE sql STABLE SET search_path TO '' AS $fn$
WITH payload AS (
 SELECT coalesce(jsonb_agg(jsonb_build_object('employee_code',e."الرقم_الوظيفي",'master',jsonb_build_object('name',e."الاسم",'branch',e."الفرع_أو_الإدارة",'duties',e."الوظيفة_والمهام",'phone',e."الهاتف",'regular_hours',e."الدوام_الاعتيادي",'weekly_rest',e."الإجازة_الأسبوعية",'data_source',e."مصدر_البيانات",'schedule_source',e."مصدر_الدوام"),
 'salary_reference',CASE WHEN s."الرقم_الوظيفي" IS NULL THEN NULL ELSE jsonb_build_object('base_amount',s."المبلغ_الأصلي",'comprehensive_salary',s."الراتب_الشامل",'monthly_reward',s."دفعة_المكافأة_الشهرية",'annual_reward',s."دفعة_المكافأة_السنوية",'withdrawal_limit',s."سقف_السحبيات",'payment_choice',s."اختيار_الصرف",'salary_source',s."مصدر_الراتب",'reward_source',s."مصدر_المكافأة") END) ORDER BY e."الرقم_الوظيفي"),'[]'::jsonb) AS rows
 FROM kh."الموظفون" e LEFT JOIN kh."الرواتب_والمكافآت" s ON s."الرقم_الوظيفي"=e."الرقم_الوظيفي")
SELECT jsonb_build_object('schema_version',1,'rows',rows,'hash',encode(extensions.digest(rows::text,'sha256'),'hex')) FROM payload;
$fn$;
REVOKE ALL ON FUNCTION kh.ff360_employee_master_snapshot() FROM PUBLIC,anon,authenticated,service_role;
CREATE OR REPLACE FUNCTION kh.ff360_supplier_snapshot(p_fingerprint text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
 SET search_path TO ''
AS $function$
DECLARE st kh.ff360_supplier_sync_source%ROWTYPE; r jsonb;
BEGIN
 SELECT * INTO STRICT st FROM kh.ff360_supplier_sync_source WHERE singleton;
 IF p_fingerprint IS DISTINCT FROM st.reader_fingerprint THEN RAISE EXCEPTION 'supplier reader not authorized' USING ERRCODE='42501';END IF;
 SELECT coalesce(jsonb_agg(jsonb_build_object('supplier_id',ff360_supplier_id,'name',"اسم_المورد",'trade_name',"الاسم_التجاري",'materials',"المادة_أو_البيان",'phone',"الهاتف",'whatsapp',"واتساب",'address',"العنوان",'payment_method',"طريقة_السداد",'relationship_status',"حالة_التعامل",'notes',"ملاحظات_إضافية",'financial_dealing_type',"نوع_التعامل_المالي",'source_code',"رمز_المصدر") ORDER BY ff360_supplier_id),'[]'::jsonb) INTO r FROM kh."الموردون";
 RETURN jsonb_build_object('schema_version',1,'source','bnlwciukxfpsmdbjhclr','revision',st.revision,'changed_at',st.changed_at,'rows',r,'hash',encode(extensions.digest(r::text,'sha256'),'hex'),'employees',kh.ff360_employee_master_snapshot());
END $function$
;
CREATE TRIGGER ff360_employee_source_change AFTER INSERT OR UPDATE OR DELETE ON kh."الموظفون" FOR EACH STATEMENT EXECUTE FUNCTION kh.ff360_supplier_sync_bump();
CREATE TRIGGER ff360_employee_salary_source_change AFTER INSERT OR UPDATE OR DELETE ON kh."الرواتب_والمكافآت" FOR EACH STATEMENT EXECUTE FUNCTION kh.ff360_supplier_sync_bump();
DO $qa$ BEGIN
 IF jsonb_array_length(kh.ff360_employee_master_snapshot()->'rows')<>(SELECT count(*) FROM kh."الموظفون") THEN RAISE EXCEPTION 'employee master source count mismatch';END IF;
 IF has_function_privilege('anon','kh.ff360_employee_master_snapshot()','EXECUTE') OR has_function_privilege('authenticated','kh.ff360_employee_master_snapshot()','EXECUTE') THEN RAISE EXCEPTION 'employee data exposed';END IF;
END $qa$;
COMMIT;