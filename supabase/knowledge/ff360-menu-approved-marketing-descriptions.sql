-- F5 / decision 61: source customer-visible descriptions from the explicitly approved marketing record.
-- The current public RPC, grants, identities, prices, availability, options, offers and private-field redaction are preserved.
BEGIN;
CREATE TEMP TABLE ff360_menu_contract_before ON COMMIT DROP AS SELECT public.ff_public_menu_v14() payload;
CREATE OR REPLACE FUNCTION public.ff_public_menu_v14()
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'pg_catalog'
AS $function$
with cfg as (
 select "المحتوى" j from kh."البنود_والمعلومات"
 where "رمز_البند"='MENU-ACTIVE-V14' and "المحتوى"->>'status'='approved'
), marketing as (
 select x.value->>'sku' sku,case when count(*)=1 then min(x.value->>'description') end description
 from kh."البنود_والمعلومات" b
 cross join lateral jsonb_array_elements(case when jsonb_typeof(b."المحتوى"->'items')='array' then b."المحتوى"->'items' else '[]'::jsonb end) x
 where b."رمز_البند"='MENU-MARKETING-DESC-20261130' and b."الحالة"='معتمد' and b."المحتوى"->>'status'='approved'
 group by x.value->>'sku'
), opts as (
 select e.key id, jsonb_build_object(
 'sku',e.value->>'sku','name',e.value->>'name','desc',case when length(d.description) between 1 and 2000 and d.description !~ '[<>&"'']' then d.description else null end,
 'badge',e.value->>'badge','components',null::text,'allergy',null::text,
 'requiresMeal',coalesce((e.value->>'requiresMeal')::boolean,false),
 'linkAddonIds',coalesce(e.value->'linkAddonIds','[]'::jsonb),
 'unit',case when a."رمز_الصنف" is not null then a."وحدة_البيع" else null end,
 'price',coalesce(a."السعر_بالريال_اليمني", b."السعر_بالريال_اليمني"),
 'available',case when a."رمز_الصنف" is not null then a."متاح_بجميع_الفروع" when b."رمز_الإضافة" is not null then (coalesce((e.value->>'requiresMeal')::boolean,false) or b."يمكن_بيعها_منفردة") else false end
 ) v
 from cfg cross join lateral jsonb_each(cfg.j->'options') e
 left join kh."الأصناف" a on a."رمز_الصنف"=e.value->>'sku'
 left join kh."الإضافات" b on b."رمز_الإضافة"=e.value->>'sku'
 left join marketing d on d.sku=e.value->>'sku'
)
select jsonb_build_object('version',j->>'version','options',(select jsonb_object_agg(id,v) from opts),
 'addonSkus',j->'addonSkus','rules',j->'rules','onionOptions',j->'onionOptions',
 'offers','[]'::jsonb,'allergyStatus','hidden','note',null::text)
from cfg;
$function$
;
DO $guard$
DECLARE before_payload jsonb; after_payload jsonb; before_options jsonb; after_options jsonb; mismatches integer;
BEGIN
 SELECT payload INTO STRICT before_payload FROM pg_temp.ff360_menu_contract_before;
 after_payload:=public.ff_public_menu_v14();
 SELECT jsonb_object_agg(key,value-'desc') INTO before_options FROM jsonb_each(before_payload->'options');
 SELECT jsonb_object_agg(key,value-'desc') INTO after_options FROM jsonb_each(after_payload->'options');
 IF before_payload-'options' IS DISTINCT FROM after_payload-'options' OR before_options IS DISTINCT FROM after_options THEN RAISE EXCEPTION 'non-description menu contract changed';END IF;
 SELECT count(*) INTO mismatches FROM jsonb_each(after_payload->'options') e LEFT JOIN kh.ff360_product_master m ON m.sku=e.value->>'sku'
 WHERE m.sku IS NULL OR e.value->>'desc' IS NULL OR e.value->>'desc' IS DISTINCT FROM m.public_reference_fields->>'description' OR e.value->>'components' IS NOT NULL OR e.value->>'allergy' IS NOT NULL;
 IF mismatches<>0 OR (SELECT count(*) FROM jsonb_each(after_payload->'options'))<>30 OR after_payload->>'allergyStatus' IS DISTINCT FROM 'hidden' THEN RAISE EXCEPTION 'approved description or privacy mismatch';END IF;
END $guard$;
COMMIT;
