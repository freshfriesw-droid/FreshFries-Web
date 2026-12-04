-- Read-only approved reference projection; no prices, suppliers, recipes or transactions.
WITH cards AS MATERIALIZED (
 SELECT b."معرف_البند" id,b."رمز_البند" code,b."العنوان" name,b."الحالة" status,b."المحتوى" j,
 (SELECT max(v."معرف_النسخة") FROM kh."سجل_تعديلات_البنود" v WHERE v."معرف_البند"=b."معرف_البند") source_version
 FROM kh."البنود_والمعلومات" b WHERE b."رمز_البند" ~ '^FF-MAT-[0-9]{3}$'
), approved AS (
 SELECT c.* FROM cards c JOIN kh."القرارات_والاعتمادات" d ON d."معرف_القرار"::text=c.j->>'card_approval_decision_id'
 WHERE c.status='بطاقة معتمدة؛ نواقص موثقة' AND c.j->>'material_status'='نشطة' AND d."الحالة"='معتمد'
), payload AS (
 SELECT jsonb_build_object('schema_version',1,'source','Fresh Fries Knowledge Hub','mode','reference_preview_only',
 'total',(SELECT count(*) FROM cards),'approved',(SELECT count(*) FROM approved),'pending',(SELECT count(*) FROM cards WHERE status='حصر معتمد؛ بطاقة قيد الاستكمال'),
 'excluded',(SELECT count(*) FROM cards WHERE j->>'material_status'='ملغاة'),
 'cards',(SELECT coalesce(jsonb_agg(jsonb_build_object('code',a.code,'name',a.name,'base_unit',a.j->>'stock_unit','dimension',a.j->>'measurement_dimension','decision',(a.j->>'card_approval_decision_id')::bigint,'source_version',a.source_version,'source_record',a.id,
 'units',(SELECT jsonb_agg(jsonb_build_object('unit',u->>'unit','factor',u->'factor','mode',CASE WHEN u->>'weight_type'='ثابت' THEN 'fixed' WHEN u->>'weight_type'='متغير' AND a.j->>'measurement_dimension'='عدد' THEN 'measured_count' WHEN u->>'weight_type'='متغير' AND a.j->>'measurement_dimension' IN ('وزن','حجم') THEN 'measured_quantity' ELSE 'unknown' END,'weight_basis',u->'weight_basis') ORDER BY n) FROM jsonb_array_elements(a.j->'purchase_units') WITH ORDINALITY t(u,n))) ORDER BY a.code),'[]'::jsonb) FROM approved a)) j
)
SELECT j::text snapshot_text,encode(extensions.digest(j::text,'sha256'),'hex') source_hash,statement_timestamp() source_at FROM payload;
