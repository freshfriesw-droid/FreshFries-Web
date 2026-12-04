-- Applied migration 20261204065234
-- F8: read-only matching of approved material reference snapshots to operational master.
-- Does not authorize import, purchase, receipt, opening balances or commercial activation.
CREATE FUNCTION ff_private.ff360_material_reference_snapshot_immutable() RETURNS trigger
LANGUAGE plpgsql SET search_path TO '' AS $fn$
BEGIN RAISE EXCEPTION 'material reference snapshots are immutable' USING ERRCODE='55000'; END $fn$;
REVOKE ALL ON FUNCTION ff_private.ff360_material_reference_snapshot_immutable() FROM PUBLIC,anon,authenticated,service_role;
CREATE TRIGGER ff360_material_reference_snapshot_immutable BEFORE UPDATE OR DELETE ON ff_private.ff360_material_reference_snapshots
FOR EACH ROW EXECUTE FUNCTION ff_private.ff360_material_reference_snapshot_immutable();
CREATE VIEW ff_private.ff360_material_reference_reconciliation WITH (security_invoker=true) AS
WITH latest AS (
 SELECT source_hash,source_at,snapshot FROM ff_private.ff360_material_reference_snapshots ORDER BY source_at DESC,source_hash LIMIT 1
), refs AS (
 SELECT l.source_hash,l.source_at,c AS card FROM latest l CROSS JOIN LATERAL jsonb_array_elements(l.snapshot->'cards') c
)
SELECT r.source_hash,r.source_at,r.card->>'code' AS material_code,(r.card->>'source_version')::bigint AS source_version,
 m.id AS operating_material_id,m.active AS operating_active, r.card->>'base_unit' AS reference_base_unit,m.base_unit AS operating_base_unit,
 q.missing,q.mismatched,q.unexpected,
 CASE WHEN m.id IS NULL THEN 'not_registered'
 WHEN NOT m.active THEN 'inactive'
 WHEN m.base_unit IS DISTINCT FROM r.card->>'base_unit' THEN 'base_unit_mismatch'
 WHEN m.name IS DISTINCT FROM r.card->>'name' THEN 'name_mismatch'
 WHEN q.missing+q.mismatched+q.unexpected>0 THEN 'conversion_review'
 ELSE 'reference_match_only' END AS status
FROM refs r LEFT JOIN ff_private.ff360_inventory_materials m ON m.material_code=r.card->>'code'
CROSS JOIN LATERAL (
 SELECT
 (SELECT count(*) FROM jsonb_array_elements(r.card->'units') u WHERE u->>'unit'<>r.card->>'base_unit' AND NOT EXISTS(SELECT 1 FROM ff_private.ff360_inventory_unit_conversions c WHERE c.material_id=m.id AND c.purchase_unit=u->>'unit')) AS missing,
 (SELECT count(*) FROM jsonb_array_elements(r.card->'units') u JOIN ff_private.ff360_inventory_unit_conversions c ON c.material_id=m.id AND c.purchase_unit=u->>'unit' WHERE c.base_unit_snapshot IS DISTINCT FROM r.card->>'base_unit' OR c.measurement_mode IS DISTINCT FROM u->>'mode' OR c.factor IS DISTINCT FROM (u->>'factor')::numeric) AS mismatched,
 (SELECT count(*) FROM ff_private.ff360_inventory_unit_conversions c WHERE c.material_id=m.id AND NOT EXISTS(SELECT 1 FROM jsonb_array_elements(r.card->'units') u WHERE u->>'unit'=c.purchase_unit AND u->>'unit'<>r.card->>'base_unit')) AS unexpected
) q;
REVOKE ALL ON ff_private.ff360_material_reference_reconciliation FROM PUBLIC,anon,authenticated,service_role;
DO $qa$
DECLARE p jsonb:='{"schema_version":1,"source":"Fresh Fries Knowledge Hub","mode":"reference_preview_only","total":1,"approved":1,"pending":0,"excluded":0,"cards":[{"code":"FF-MAT-999","name":"QA reference reconciliation","base_unit":"piece","dimension":"عدد","decision":1,"source_version":1,"source_record":1,"units":[{"unit":"carton","factor":null,"mode":"measured_count","weight_basis":null},{"unit":"pack","factor":5,"mode":"fixed","weight_basis":null}]}]}'::jsonb; h text; m uuid; hits int:=0; rejected boolean;
BEGIN
 IF EXISTS(SELECT 1 FROM ff_private.ff360_inventory_materials WHERE material_code='FF-MAT-999') THEN RAISE EXCEPTION 'fixture collision';END IF;
 h:=encode(extensions.digest(p::text,'sha256'),'hex');
 BEGIN
 INSERT INTO ff_private.ff360_material_reference_snapshots(source_hash,source_at,snapshot) VALUES(h,clock_timestamp()+interval '1 second',p);
 IF NOT EXISTS(SELECT 1 FROM ff_private.ff360_material_reference_reconciliation WHERE material_code='FF-MAT-999' AND status='not_registered' AND missing=2) THEN RAISE EXCEPTION 'unregistered mismatch';END IF;hits:=hits+1;
 INSERT INTO ff_private.ff360_inventory_materials(material_code,name,material_kind,base_unit,approval_ref) VALUES('FF-MAT-999','QA reference reconciliation','raw','kg','QA fixture only') RETURNING id INTO m;
 IF NOT EXISTS(SELECT 1 FROM ff_private.ff360_material_reference_reconciliation WHERE material_code='FF-MAT-999' AND status='base_unit_mismatch') THEN RAISE EXCEPTION 'unit mismatch not detected';END IF;hits:=hits+1;
 UPDATE ff_private.ff360_inventory_materials SET base_unit='piece' WHERE id=m;
 IF NOT EXISTS(SELECT 1 FROM ff_private.ff360_material_reference_reconciliation WHERE material_code='FF-MAT-999' AND status='conversion_review' AND missing=2) THEN RAISE EXCEPTION 'missing conversion not detected';END IF;hits:=hits+1;
 INSERT INTO ff_private.ff360_inventory_unit_conversions(material_id,purchase_unit,base_unit_snapshot,factor,approval_ref,measurement_mode) VALUES(m,'carton','piece',NULL,'QA fixture only','measured_count'),(m,'pack','piece',4,'QA fixture only','fixed');
 IF NOT EXISTS(SELECT 1 FROM ff_private.ff360_material_reference_reconciliation WHERE material_code='FF-MAT-999' AND status='conversion_review' AND missing=0 AND mismatched=1) THEN RAISE EXCEPTION 'incorrect conversion not detected';END IF;hits:=hits+1;
 UPDATE ff_private.ff360_inventory_unit_conversions SET factor=5 WHERE material_id=m AND purchase_unit='pack';
 IF NOT EXISTS(SELECT 1 FROM ff_private.ff360_material_reference_reconciliation WHERE material_code='FF-MAT-999' AND status='reference_match_only' AND missing+mismatched+unexpected=0) THEN RAISE EXCEPTION 'valid reference mismatch';END IF;hits:=hits+1;
 INSERT INTO ff_private.ff360_inventory_unit_conversions(material_id,purchase_unit,base_unit_snapshot,factor,approval_ref) VALUES(m,'extra','piece',3,'QA fixture only');
 IF NOT EXISTS(SELECT 1 FROM ff_private.ff360_material_reference_reconciliation WHERE material_code='FF-MAT-999' AND status='conversion_review' AND unexpected=1) THEN RAISE EXCEPTION 'unapproved unit not detected';END IF;hits:=hits+1;
 UPDATE ff_private.ff360_inventory_materials SET active=false WHERE id=m;
 IF NOT EXISTS(SELECT 1 FROM ff_private.ff360_material_reference_reconciliation WHERE material_code='FF-MAT-999' AND status='inactive') THEN RAISE EXCEPTION 'inactive state not detected';END IF;hits:=hits+1;
 rejected:=false;BEGIN UPDATE ff_private.ff360_material_reference_snapshots SET source_at=source_at+interval '1 second' WHERE source_hash=h;EXCEPTION WHEN object_not_in_prerequisite_state THEN rejected:=true;END;
 IF NOT rejected THEN RAISE EXCEPTION 'snapshot rewrite allowed';END IF;hits:=hits+1;
 rejected:=false;BEGIN DELETE FROM ff_private.ff360_material_reference_snapshots WHERE source_hash=h;EXCEPTION WHEN object_not_in_prerequisite_state THEN rejected:=true;END;
 IF NOT rejected THEN RAISE EXCEPTION 'snapshot delete allowed';END IF;hits:=hits+1;
 IF hits<>9 THEN RAISE EXCEPTION 'QA count mismatch';END IF;
 RAISE EXCEPTION USING ERRCODE='F8Q03',MESSAGE='fixture rollback';
 EXCEPTION WHEN SQLSTATE 'F8Q03' THEN NULL;END;
 IF EXISTS(SELECT 1 FROM ff_private.ff360_material_reference_snapshots WHERE source_hash=h) OR EXISTS(SELECT 1 FROM ff_private.ff360_inventory_materials WHERE id=m) OR EXISTS(SELECT 1 FROM ff_private.ff360_inventory_unit_conversions WHERE material_id=m) THEN RAISE EXCEPTION 'fixture residue';END IF;
 IF EXISTS(SELECT 1 FROM unnest(ARRAY['anon','authenticated','service_role']) role_name WHERE has_table_privilege(role_name,'ff_private.ff360_material_reference_reconciliation','SELECT')) THEN RAISE EXCEPTION 'client grant';END IF;
END $qa$;

