-- FF360 F8/F12: non-mutating regression for the current private reference snapshot.
-- Validates the real current snapshot plus synthetic malformed variants; no operational activation.
DO $qa$
DECLARE p jsonb; h text; first_unit jsonb; first_code text; x record; checked int:=0;
BEGIN
 SELECT snapshot,source_hash INTO STRICT p,h FROM ff_private.ff360_material_reference_snapshots ORDER BY source_at DESC,imported_at DESC LIMIT 1;
 IF h IS DISTINCT FROM encode(extensions.digest(p::text,'sha256'),'hex') OR NOT ff_private.ff360_material_reference_snapshot_valid(p) OR jsonb_array_length(p->'cards')<2 THEN
  RAISE EXCEPTION 'reference snapshot integrity failed';
 END IF;
 first_unit:=p#>'{cards,0,units,0}'; first_code:=p#>>'{cards,0,code}';
 FOR x IN SELECT * FROM (VALUES
 ('valid-current',p,true),
 ('invalid-mode',jsonb_set(p,'{mode}','"operational_activation"'),false),
 ('extra-sensitive-field',p||'{"price":123}'::jsonb,false),
 ('mismatched-total',jsonb_set(p,'{total}',to_jsonb((p->>'total')::int+1)),false),
 ('duplicate-code',jsonb_set(p,'{cards,1,code}',to_jsonb(first_code)),false),
 ('invalid-decision',jsonb_set(p,'{cards,0,decision}','0'),false),
 ('empty-unit-list',jsonb_set(p,'{cards,0,units}','[]'),false),
 ('invalid-unit-mode',jsonb_set(p,'{cards,0,units,0,mode}','"unknown"'),false),
 ('zero-fixed-factor',jsonb_set(jsonb_set(p,'{cards,0,units,0,mode}','"fixed"'),'{cards,0,units,0,factor}','0'),false),
 ('measured-nonnull-factor',jsonb_set(jsonb_set(p,'{cards,0,units,0,mode}','"measured_count"'),'{cards,0,units,0,factor}','5'),false),
 ('duplicate-unit',jsonb_set(p,'{cards,0,units}',jsonb_build_array(first_unit,first_unit)),false),
 ('extra-card-field',jsonb_set(p,'{cards,0}',(p#>'{cards,0}')||'{"supplier_secret":"synthetic"}'::jsonb),false)
 ) t(test_name,fixture,expected)
 LOOP
  IF ff_private.ff360_material_reference_snapshot_valid(x.fixture) IS DISTINCT FROM x.expected THEN RAISE EXCEPTION 'FAIL: %',x.test_name; END IF;
  checked:=checked+1;
 END LOOP;
 IF checked<>12 THEN RAISE EXCEPTION 'incomplete fixture execution'; END IF;
 IF EXISTS (SELECT 1 FROM ff_private.ff360_inventory_dev_gate WHERE enabled) THEN RAISE EXCEPTION 'inventory gate unexpectedly enabled'; END IF;
 IF (SELECT count(*) FROM ff_private.ff360_material_reference_reconciliation WHERE source_hash=h)<>(p->>'approved')::int THEN RAISE EXCEPTION 'reference reconciliation incomplete'; END IF;
END $qa$;
SELECT 'PASS' result,12 fixture_checks, (SELECT count(*) FROM ff_private.ff360_material_reference_snapshots) snapshot_versions, (SELECT count(*) FROM ff_private.ff360_inventory_materials) operating_materials, (SELECT count(*) FROM ff_private.ff360_inventory_movements) movements;
