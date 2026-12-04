-- Link approved serving notes and historical review references; no recipe/cost publication.
begin;
select set_config('kh.change_reason','F4 ربط مراجع المواصفات التاريخية بالبطاقات دون اعتماد الوصفة أو كشف الحساسية؛ تثبيت مرجع تقديم السمبوسة والخبز وفق القرار 61',true);
with reviewed_map(sku,product) as (values
 ('FF-MN-001','فرايز'),('FF-MN-002','تشكن فرايز'),('FF-MN-003','سماش فرايز'),('FF-MN-004','رايس تشكن فرايز'),('FF-MN-005','تشكن استربس'),('FF-MN-006','كرات البطاطا'),('FF-MN-007','حلقات البصل'),
 ('FF-BG-001','سماش برجر'),('FF-BG-002','سماش برجر'),('FF-BG-003','سماش برجر'),('FF-BG-004','سماش برجر'),
 ('FF-SM-001','السمبوسة'),('FF-SM-002','السمبوسة'),('FF-SM-003','السمبوسة')
), refs as (
 select m.sku,jsonb_build_object('source_record',7,'source_key',s."رمز_المصدر",'reference_product',s."المنتج",'scope',case when m.sku like 'FF-BG-%' or m.sku like 'FF-SM-%' then 'shared_family_reference' else 'product_reference' end,'review_status','historical_reference_pending_detailed_match','approved_for_publication',false) ref
 from reviewed_map m join kh."مواصفات_المنتجات" s on s."المنتج"=m.product
 join kh."البنود_والمعلومات" x on x."معرف_البند"=7 and x."رمز_البند"=s."رمز_المصدر"
 where x."الحالة"='مستورد من الإصدار المرجعي؛ بانتظار المطابقة التفصيلية'
)
update kh."البنود_والمعلومات" b set "المحتوى"=jsonb_set(jsonb_set(b."المحتوى",'{internal,technical_spec_ref}',refs.ref,true),'{internal,review_status}','"reference_linked_pending_detailed_match"'::jsonb,true),"تاريخ_التحديث"=now()
from refs where b."رمز_البند"='PM-'||refs.sku and b."المحتوى"->'internal'->'technical_spec_ref'='null'::jsonb;
with approved as (select "المحتوى"->'serving' as serving from kh."البنود_والمعلومات" where "معرف_البند"=190 and "الحالة"='معتمد' and "المحتوى"->>'status'='approved'), refs as (
 select b."معرف_البند" id,jsonb_build_object('decision',61,'source_record',190,'reference_key','serving.samosa','approved_text',a.serving->>'samosa','scope','samosa_envelope_not_per_piece') ref
 from kh."البنود_والمعلومات" b cross join approved a where b."رمز_البند" in ('PM-FF-SM-001','PM-FF-SM-002','PM-FF-SM-003') and a.serving->>'samosa'='علبة صوص خاص مجانية لكل ظرف وليس لكل حبة'
 union all
 select b."معرف_البند",jsonb_build_object('decision',61,'source_record',190,'reference_key','serving.brown_bread','approved_text',a.serving->>'brown_bread','scope','brown_bread_identity')
 from kh."البنود_والمعلومات" b cross join approved a where b."رمز_البند" in ('PM-FF-BG-002','PM-FF-BG-004','PM-FF-ADD-009') and a.serving->>'brown_bread'='خبز الحبة الكاملة'
)
update kh."البنود_والمعلومات" b set "المحتوى"=jsonb_set(b."المحتوى",'{administrative,serving_spec_ref}',refs.ref,true),"تاريخ_التحديث"=now()
from refs where b."معرف_البند"=refs.id and b."المحتوى"->'administrative'->'serving_spec_ref'='null'::jsonb;
DO $guard$ BEGIN
 IF (SELECT count(*) FROM kh.ff360_product_master WHERE internal_reference->'technical_spec_ref'->>'review_status'='historical_reference_pending_detailed_match')<>14
 OR (SELECT count(*) FROM kh.ff360_product_master WHERE administrative_reference->'serving_spec_ref'->>'decision'='61')<>6
 OR EXISTS(SELECT 1 FROM kh.ff360_product_master WHERE confidential_reference->>'allergy_public_visibility' IS DISTINCT FROM 'false')
 OR EXISTS(SELECT 1 FROM kh.ff360_product_master WHERE administrative_reference->>'marketing_matches' IS DISTINCT FROM 'true')
 THEN RAISE EXCEPTION 'reference guard failed';END IF;
END $guard$;
commit;
select count(*) cards,count(*) filter(where internal_reference->'technical_spec_ref'->>'review_status'='historical_reference_pending_detailed_match') historical_spec_refs,count(*) filter(where administrative_reference->'serving_spec_ref'->>'decision'='61') approved_serving_refs,count(*) filter(where confidential_reference->>'allergy_public_visibility'='false') hidden_allergy from kh.ff360_product_master;
