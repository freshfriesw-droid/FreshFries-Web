-- Fresh Fries 360 F4 / decision 62: one stable knowledge record per institutional SKU.
-- Values such as price and description are resolved from the approved live references, not duplicated.
-- Administrative-only view; no new API, access grant, publication or commercial-data changes.
BEGIN;
SELECT set_config('kh.change_reason','F4 إنشاء بطاقات Product Master المرجعية وفق القرار 62 وربطها بالمصادر الحية',true);
WITH master AS (
 SELECT "رمز_الصنف" sku,4 section_no FROM kh."الأصناف"
 UNION ALL SELECT "رمز_الإضافة",5 FROM kh."الإضافات"
), descriptions AS (
 SELECT e.value->>'sku' sku,e.value->>'name' display_name
 FROM kh."البنود_والمعلومات" b CROSS JOIN LATERAL jsonb_array_elements(b."المحتوى"->'items') e
 WHERE b."معرف_البند"=190 AND b."الحالة"='معتمد' AND b."المحتوى"->>'status'='approved'
)
INSERT INTO kh."البنود_والمعلومات"("رقم_القسم","رمز_البند","العنوان","المحتوى","الحالة")
SELECT m.section_no,'PM-'||m.sku,'بطاقة المنتج — '||d.display_name,
 jsonb_build_object('sku',m.sku,'card_schema_version',1,'decision',62,'references',jsonb_build_object('menu',181,'marketing',190),
 'administrative',jsonb_build_object('image_asset_verified',false,'official_image_ref',null,'serving_spec_ref',null,'packaging_spec_ref',null),
 'internal',jsonb_build_object('technical_spec_ref',null,'review_status','pending_verified_specification'),
 'confidential',jsonb_build_object('recipe_ref',null,'cost_ref',null,'margin_ref',null,'review_status','pending_verified_cost_and_recipe'),
 'allergy',jsonb_build_object('public_visibility',false,'review_status','pending_explicit_approval')),
 'بطاقة مرجعية مبنية؛ المواصفات والصور والتكلفة قيد التحقق'
FROM master m JOIN descriptions d USING(sku)
ON CONFLICT ("رمز_البند") DO NOTHING;
CREATE VIEW kh.ff360_product_master WITH (security_invoker=true,security_barrier=true) AS
WITH master AS (
 SELECT "رمز_الصنف" sku,"اسم_الصنف" ref_name,"القسم" category,"السعر_بالريال_اليمني" price,"وحدة_البيع" unit,"متاح_بجميع_الفروع" all_branches,NULL::boolean standalone,'product'::text kind FROM kh."الأصناف"
 UNION ALL
 SELECT "رمز_الإضافة","اسم_الإضافة",'الإضافات',"السعر_بالريال_اليمني",NULL::text,NULL::boolean,"يمكن_بيعها_منفردة",'addon'::text FROM kh."الإضافات"
), menu AS (
 SELECT "المحتوى" data,"تاريخ_التحديث" updated_at FROM kh."البنود_والمعلومات"
 WHERE "معرف_البند"=181 AND "الحالة" LIKE 'معتمد%' AND "المحتوى"->>'version'='V14'
), marketing AS (
 SELECT e.value->>'sku' sku,count(*) source_count,
 CASE WHEN count(*)=1 THEN jsonb_agg(e.value)->0 END item,
 max(b."تاريخ_التحديث") updated_at
 FROM kh."البنود_والمعلومات" b CROSS JOIN LATERAL jsonb_array_elements(CASE WHEN jsonb_typeof(b."المحتوى"->'items')='array' THEN b."المحتوى"->'items' ELSE '[]'::jsonb END) e
 WHERE b."معرف_البند"=190 AND b."الحالة"='معتمد' AND b."المحتوى"->>'status'='approved'
 GROUP BY e.value->>'sku'
), opts AS (
 SELECT e.value->>'sku' sku,count(*) option_count,
 jsonb_agg(jsonb_build_object('option_id',e.key,'name',e.value->>'name','badge',e.value->>'badge',
 'unit',e.value->>'unit','image_key',e.value->>'imageKey','requires_meal',e.value->'requiresMeal',
 'compatible_addons',coalesce((
 SELECT jsonb_agg(jsonb_build_object('addon_id',r.value->>'addonId','sku',menu.data->'addonSkus'->>(r.value->>'addonId'),'max_per_unit',r.value->'maxPerUnit') ORDER BY r.ord)
 FROM jsonb_array_elements(CASE WHEN jsonb_typeof(menu.data->'rules'->e.key)='array' THEN menu.data->'rules'->e.key ELSE '[]'::jsonb END) WITH ORDINALITY r(value,ord)
 ),'[]'::jsonb)) ORDER BY e.key) options
 FROM menu CROSS JOIN LATERAL jsonb_each(CASE WHEN jsonb_typeof(menu.data->'options')='object' THEN menu.data->'options' ELSE '{}'::jsonb END) e
 GROUP BY e.value->>'sku'
), branches AS (
 SELECT jsonb_agg("رمز_الفرع" ORDER BY "رمز_الفرع") refs FROM kh."الفروع"
)
SELECT m.sku,m.kind,c."معرف_البند" card_record_id,c."الحالة" card_status,
 jsonb_build_object('name',a.item->>'name','category',m.category,'price_yer',m.price,
 'description',a.item->>'description','unit',m.unit,'can_sell_individually',m.standalone,
 'available_at_all_branches_reference',m.all_branches,
 'branch_codes_reference',CASE WHEN m.all_branches IS TRUE THEN branches.refs ELSE NULL END,
 'options',coalesce(o.options,'[]'::jsonb)) public_reference_fields,
 jsonb_build_object('reference_name',m.ref_name,'menu_record',181,'marketing_record',190,'decision',62,
 'option_count',coalesce(o.option_count,0),'marketing_matches',coalesce(a.source_count=1 AND a.item->>'price'=m.price::text AND length(a.item->>'description')>0,false),
 'image_original_verified',coalesce(c."المحتوى"->'administrative'->'image_asset_verified','false'::jsonb),
 'official_image_ref',c."المحتوى"->'administrative'->'official_image_ref',
 'serving_spec_ref',c."المحتوى"->'administrative'->'serving_spec_ref','packaging_spec_ref',c."المحتوى"->'administrative'->'packaging_spec_ref',
 'source_updated_at',greatest(c."تاريخ_التحديث",a.updated_at,(SELECT updated_at FROM menu))) administrative_reference,
 jsonb_build_object('technical_spec_ref',c."المحتوى"->'internal'->'technical_spec_ref','review_status',c."المحتوى"->'internal'->>'review_status') internal_reference,
 jsonb_build_object('recipe_ref',c."المحتوى"->'confidential'->'recipe_ref','cost_ref',c."المحتوى"->'confidential'->'cost_ref','margin_ref',c."المحتوى"->'confidential'->'margin_ref','review_status',c."المحتوى"->'confidential'->>'review_status',
 'allergy_public_visibility',false,'allergy_review_status',c."المحتوى"->'allergy'->>'review_status') confidential_reference
FROM master m LEFT JOIN kh."البنود_والمعلومات" c ON c."رمز_البند"='PM-'||m.sku
LEFT JOIN marketing a USING(sku) LEFT JOIN opts o USING(sku) CROSS JOIN branches;
REVOKE ALL ON kh.ff360_product_master FROM PUBLIC,anon,authenticated,service_role;
DO $guard$
BEGIN
 IF (SELECT count(*) FROM kh.ff360_product_master)<>26 OR
 (SELECT count(DISTINCT sku) FROM kh.ff360_product_master)<>26 OR
 (SELECT count(card_record_id) FROM kh.ff360_product_master)<>26 OR
 (SELECT sum((administrative_reference->>'option_count')::integer) FROM kh.ff360_product_master)<>30 OR
 EXISTS(SELECT 1 FROM kh.ff360_product_master WHERE administrative_reference->>'marketing_matches' IS DISTINCT FROM 'true')
 OR has_table_privilege('anon','kh.ff360_product_master','SELECT')
 OR has_table_privilege('authenticated','kh.ff360_product_master','SELECT')
 OR has_table_privilege('service_role','kh.ff360_product_master','SELECT')
 THEN RAISE EXCEPTION 'Product Master acceptance guard failed';END IF;
END $guard$;
COMMIT;
