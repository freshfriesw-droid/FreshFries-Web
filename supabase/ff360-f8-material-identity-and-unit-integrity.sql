-- Applied migration 20261204063436; exact statements retrieved from migration history.
-- F8 / FIN-02 decision 90: stable material identifier and base-unit integrity.
-- No catalog import, inventory movement, accounting entry, new privilege or gate activation.
-- Recovery: previous application tree remains intact. If separately authorized, remove only
-- triggers ff360_material_identity_guard and ff360_conversion_snapshot_guard and their functions.
CREATE FUNCTION ff_private.ff360_material_identity_guard() RETURNS trigger
LANGUAGE plpgsql SET search_path TO '' AS $$
BEGIN
 IF NEW.material_code IS DISTINCT FROM OLD.material_code OR NEW.id IS DISTINCT FROM OLD.id THEN
  RAISE EXCEPTION 'material identity is immutable' USING ERRCODE='23514';
 END IF;
 IF NEW.base_unit IS DISTINCT FROM OLD.base_unit AND (
 EXISTS(SELECT 1 FROM ff_private.ff360_inventory_movements WHERE material_id=OLD.id)
 OR EXISTS(SELECT 1 FROM ff_private.ff360_inventory_balances WHERE material_id=OLD.id)
 OR EXISTS(SELECT 1 FROM ff_private.ff360_purchase_order_lines WHERE material_id=OLD.id)
 OR EXISTS(SELECT 1 FROM ff_private.ff360_stock_dispatches WHERE material_id=OLD.id)
 OR EXISTS(SELECT 1 FROM ff_private.ff360_inventory_unit_conversions WHERE material_id=OLD.id)
 ) THEN RAISE EXCEPTION 'referenced material base unit requires a separately approved migration' USING ERRCODE='23514'; END IF;
 RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION ff_private.ff360_material_identity_guard() FROM PUBLIC,anon,authenticated,service_role;
CREATE TRIGGER ff360_material_identity_guard BEFORE UPDATE OF id,material_code,base_unit ON ff_private.ff360_inventory_materials
 FOR EACH ROW EXECUTE FUNCTION ff_private.ff360_material_identity_guard();

CREATE FUNCTION ff_private.ff360_conversion_snapshot_guard() RETURNS trigger
LANGUAGE plpgsql SET search_path TO '' AS $$
DECLARE actual text;
BEGIN
 SELECT base_unit INTO actual FROM ff_private.ff360_inventory_materials WHERE id=NEW.material_id FOR SHARE;
 IF NOT FOUND OR NEW.base_unit_snapshot IS DISTINCT FROM actual THEN
  RAISE EXCEPTION 'conversion base unit does not match material' USING ERRCODE='23514';
 END IF;
 IF NEW.factor IS NULL OR NEW.factor::text IN ('NaN','Infinity','-Infinity') OR NEW.factor<=0 THEN
  RAISE EXCEPTION 'finite positive conversion factor required' USING ERRCODE='23514';
 END IF;
 RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION ff_private.ff360_conversion_snapshot_guard() FROM PUBLIC,anon,authenticated,service_role;
CREATE TRIGGER ff360_conversion_snapshot_guard BEFORE INSERT OR UPDATE ON ff_private.ff360_inventory_unit_conversions
 FOR EACH ROW EXECUTE FUNCTION ff_private.ff360_conversion_snapshot_guard();

-- Atomic fixture rollback; no actual operating records or approvals.
DO $qa$
DECLARE mid uuid:=gen_random_uuid(); rejected boolean; hits int:=0;
BEGIN
 BEGIN
 INSERT INTO ff_private.ff360_inventory_materials(id,material_code,name,material_kind,base_unit,active,approval_ref,environment)
 VALUES(mid,'QA-F8-UNIT-'||upper(replace(mid::text,'-','')),'Synthetic unit QA','raw','kg',false,'QA fixture only','development');
 UPDATE ff_private.ff360_inventory_materials SET base_unit='g' WHERE id=mid;
 IF NOT EXISTS(SELECT 1 FROM ff_private.ff360_inventory_materials WHERE id=mid AND base_unit='g') THEN RAISE EXCEPTION 'unused correction failed';END IF; hits:=hits+1;
 rejected:=false;
 BEGIN UPDATE ff_private.ff360_inventory_materials SET material_code='QA-REPLACEMENT' WHERE id=mid; EXCEPTION WHEN check_violation THEN rejected:=true;END;
 IF NOT rejected THEN RAISE EXCEPTION 'identity change accepted'; END IF;hits:=hits+1;
 rejected:=false;
 BEGIN INSERT INTO ff_private.ff360_inventory_unit_conversions(material_id,purchase_unit,base_unit_snapshot,factor,approval_ref) VALUES(mid,'box','kg',2,'QA fixture only'); EXCEPTION WHEN check_violation THEN rejected:=true;END;
 IF NOT rejected THEN RAISE EXCEPTION 'wrong snapshot accepted'; END IF;hits:=hits+1;
 rejected:=false;
 BEGIN INSERT INTO ff_private.ff360_inventory_unit_conversions(material_id,purchase_unit,base_unit_snapshot,factor,approval_ref) VALUES(mid,'box','g','NaN'::numeric,'QA fixture only'); EXCEPTION WHEN check_violation THEN rejected:=true;END;
 IF NOT rejected THEN RAISE EXCEPTION 'nonfinite factor accepted'; END IF;hits:=hits+1;
 INSERT INTO ff_private.ff360_inventory_unit_conversions(material_id,purchase_unit,base_unit_snapshot,factor,approval_ref) VALUES(mid,'box','g',2000,'QA fixture only');hits:=hits+1;
 rejected:=false;
 BEGIN UPDATE ff_private.ff360_inventory_materials SET base_unit='kg' WHERE id=mid; EXCEPTION WHEN check_violation THEN rejected:=true;END;
 IF NOT rejected THEN RAISE EXCEPTION 'referenced base change accepted'; END IF;hits:=hits+1;
 UPDATE ff_private.ff360_inventory_materials SET name='Synthetic corrected label' WHERE id=mid;
 IF NOT EXISTS(SELECT 1 FROM ff_private.ff360_inventory_materials WHERE id=mid AND name='Synthetic corrected label') THEN RAISE EXCEPTION 'safe label correction failed';END IF;hits:=hits+1;
 IF hits<>7 THEN RAISE EXCEPTION 'QA count mismatch'; END IF;
 RAISE EXCEPTION USING ERRCODE='F8Q01',MESSAGE='fixture rollback';
 EXCEPTION WHEN SQLSTATE 'F8Q01' THEN NULL; END;
 IF EXISTS(SELECT 1 FROM ff_private.ff360_inventory_materials WHERE id=mid) OR EXISTS(SELECT 1 FROM ff_private.ff360_inventory_unit_conversions WHERE material_id=mid) THEN RAISE EXCEPTION 'fixture residue'; END IF;
 IF has_function_privilege('anon','ff_private.ff360_material_identity_guard()','EXECUTE') OR has_function_privilege('authenticated','ff_private.ff360_material_identity_guard()','EXECUTE') OR has_function_privilege('anon','ff_private.ff360_conversion_snapshot_guard()','EXECUTE') OR has_function_privilege('authenticated','ff_private.ff360_conversion_snapshot_guard()','EXECUTE') THEN RAISE EXCEPTION 'client grant';END IF;
END $qa$;
;
