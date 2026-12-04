-- F4 Product Master QA; all checks are read only. Run in Knowledge Hub, not LUXE.
DO $qa$
BEGIN
 IF (SELECT count(*) FROM kh.ff360_product_master)<>26
 OR (SELECT count(DISTINCT sku) FROM kh.ff360_product_master)<>26
 OR (SELECT count(card_record_id) FROM kh.ff360_product_master)<>26
 OR (SELECT count(*) FROM kh.ff360_product_master WHERE kind='product')<>16
 OR (SELECT count(*) FROM kh.ff360_product_master WHERE kind='addon')<>10
 OR EXISTS (SELECT 1 FROM kh.ff360_product_master WHERE administrative_reference->>'marketing_matches' IS DISTINCT FROM 'true')
 THEN RAISE EXCEPTION 'Product Master identity or marketing coverage mismatch';END IF;
 IF (SELECT sum((administrative_reference->>'option_count')::integer) FROM kh.ff360_product_master)<>30
 OR (SELECT count(*) FROM kh.ff360_product_master c CROSS JOIN LATERAL jsonb_array_elements(c.public_reference_fields->'options') x WHERE jsonb_array_length(x->'compatible_addons')>0)<>11
 OR EXISTS (SELECT 1 FROM kh.ff360_product_master c CROSS JOIN LATERAL jsonb_array_elements(c.public_reference_fields->'options') x CROSS JOIN LATERAL jsonb_array_elements(x->'compatible_addons') a WHERE NOT EXISTS(SELECT 1 FROM kh.ff360_product_master z WHERE z.sku=a->>'sku' AND z.kind='addon'))
 THEN RAISE EXCEPTION 'Option or compatible-addon reference mismatch';END IF;
 IF (SELECT count(*) FROM kh.ff360_product_master WHERE kind='product' AND public_reference_fields->>'available_at_all_branches_reference'='true' AND jsonb_array_length(public_reference_fields->'branch_codes_reference')=3)<>16
 THEN RAISE EXCEPTION 'Reference branch scope mismatch';END IF;
 IF EXISTS (SELECT 1 FROM kh.ff360_product_master WHERE administrative_reference->'official_image_ref'->>'kind' IS DISTINCT FROM 'official_menu_embedded_artifact')
 OR (SELECT sum(jsonb_array_length(administrative_reference->'official_image_ref'->'options')) FROM kh.ff360_product_master)<>30
 OR EXISTS (SELECT 1 FROM kh.ff360_product_master c CROSS JOIN LATERAL jsonb_array_elements(c.public_reference_fields->'options') o WHERE NOT EXISTS(SELECT 1 FROM jsonb_array_elements(c.administrative_reference->'official_image_ref'->'options') i WHERE i->>'option_id'=o->>'option_id' AND i->>'image_key'=o->>'image_key' AND i->>'width'='440' AND i->>'height'='440'))
 THEN RAISE EXCEPTION 'Embedded image reference mismatch';END IF;
 IF EXISTS(SELECT 1 FROM kh.ff360_product_master WHERE confidential_reference->>'allergy_public_visibility' IS DISTINCT FROM 'false'
 OR jsonb_path_exists(public_reference_fields,'$.**.allergy')
 OR jsonb_path_exists(public_reference_fields,'$.**.components')
 OR jsonb_path_exists(public_reference_fields,'$.**.cost_ref')
 OR jsonb_path_exists(public_reference_fields,'$.**.recipe_ref')
 OR jsonb_path_exists(public_reference_fields,'$.**.margin_ref'))
 OR has_table_privilege('anon','kh.ff360_product_master','SELECT')
 OR has_table_privilege('authenticated','kh.ff360_product_master','SELECT')
 OR has_table_privilege('service_role','kh.ff360_product_master','SELECT')
 OR NOT EXISTS(SELECT 1 FROM pg_class c WHERE c.oid='kh.ff360_product_master'::regclass AND c.reloptions @> ARRAY['security_invoker=true','security_barrier=true'])
 THEN RAISE EXCEPTION 'Product Master confidentiality guard failed';END IF;
END $qa$;
SELECT count(*) AS cards,count(*) FILTER(WHERE kind='product') AS products,count(*) FILTER(WHERE kind='addon') AS addons,sum((administrative_reference->>'option_count')::integer) AS options FROM kh.ff360_product_master;
