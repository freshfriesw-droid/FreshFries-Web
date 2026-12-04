-- Applied migration 20261204083236
-- F8: idempotent private command for approved stock-limit revisions.
-- No new grant, no actual limits, no inventory gate activation.
-- Existing guard definition is retained in 20261204073407; no historical rows allowed during this additive upgrade.
SET LOCAL lock_timeout='3s';
LOCK TABLE ff_private.ff360_inventory_limit_revisions IN ACCESS EXCLUSIVE MODE;
DO $qa$ BEGIN
 IF EXISTS(SELECT 1 FROM ff_private.ff360_inventory_limit_revisions) THEN RAISE EXCEPTION 'existing limit records need separately approved migration';END IF;
 IF NOT EXISTS(SELECT 1 FROM ff_private.ff360_inventory_dev_gate WHERE singleton AND NOT enabled) THEN RAISE EXCEPTION 'expected disabled inventory gate';END IF;
END $qa$;
ALTER TABLE ff_private.ff360_inventory_limit_revisions
 ADD COLUMN request_id uuid NOT NULL UNIQUE,
 ADD COLUMN request_hash text NOT NULL CHECK(request_hash ~ '^[0-9a-f]{64}$');
CREATE FUNCTION ff_private.ff360_inventory_limit_request_hash(p_branch uuid,p_warehouse uuid,p_material uuid,p_unit text,p_min numeric,p_max numeric,p_source text,p_approval text,p_actor uuid,p_supersedes uuid)
RETURNS text LANGUAGE plpgsql IMMUTABLE SET search_path TO '' AS $fn$
BEGIN
 IF p_warehouse IS NULL OR p_material IS NULL OR p_actor IS NULL OR p_unit IS NULL OR p_unit IS DISTINCT FROM btrim(p_unit) OR length(p_unit) NOT BETWEEN 1 AND 40 OR p_min IS NULL OR p_max IS NULL OR p_min::text IN ('NaN','Infinity','-Infinity') OR p_max::text IN ('NaN','Infinity','-Infinity') OR p_min NOT BETWEEN 0 AND 100000000000 OR p_max NOT BETWEEN p_min AND 100000000000 OR p_min<>round(p_min,6) OR p_max<>round(p_max,6) OR coalesce(length(btrim(p_source)),0) NOT BETWEEN 5 AND 300 OR coalesce(length(btrim(p_approval)),0) NOT BETWEEN 5 AND 300 THEN RAISE EXCEPTION 'invalid inventory limit request' USING ERRCODE='22023';END IF;
 RETURN encode(extensions.digest(jsonb_build_object('scope',p_branch,'warehouse',p_warehouse,'material',p_material,'unit',p_unit,'minimum',trim_scale(p_min),'maximum',trim_scale(p_max),'source',btrim(p_source),'approval',btrim(p_approval),'actor',p_actor,'supersedes',p_supersedes)::text,'sha256'),'hex');
END $fn$;
REVOKE ALL ON FUNCTION ff_private.ff360_inventory_limit_request_hash(uuid,uuid,uuid,text,numeric,numeric,text,text,uuid,uuid) FROM PUBLIC,anon,authenticated,service_role;
CREATE OR REPLACE FUNCTION ff_private.ff360_inventory_limit_revision_guard()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
DECLARE m ff_private.ff360_inventory_materials%ROWTYPE;w ff_private.ff360_inventory_warehouses%ROWTYPE;prior ff_private.ff360_inventory_limit_revisions%ROWTYPE;
BEGIN
 IF NOT ff_private.ff360_manager_context(NEW.scope_branch_id) OR NEW.recorded_by IS DISTINCT FROM auth.uid() THEN RAISE EXCEPTION 'inventory limit manager scope required' USING ERRCODE='42501';END IF;
 IF NOT EXISTS(SELECT 1 FROM ff_private.ff360_inventory_dev_gate WHERE singleton AND enabled AND acceptance_ref IS NOT NULL) THEN RAISE EXCEPTION 'inventory development gate disabled' USING ERRCODE='55000';END IF;
 IF NEW.request_hash IS DISTINCT FROM ff_private.ff360_inventory_limit_request_hash(NEW.scope_branch_id,NEW.warehouse_id,NEW.material_id,NEW.unit_snapshot,NEW.minimum_quantity,NEW.maximum_quantity,NEW.source_ref,NEW.approval_ref,NEW.recorded_by,NEW.supersedes) THEN RAISE EXCEPTION 'inventory limit request hash mismatch' USING ERRCODE='23514';END IF;
 IF NEW.source_ref IS DISTINCT FROM btrim(NEW.source_ref) OR NEW.approval_ref IS DISTINCT FROM btrim(NEW.approval_ref) THEN RAISE EXCEPTION 'canonical source and approval refs required' USING ERRCODE='22023';END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended('ff360-inventory-limit-request:'||NEW.request_id::text,0));
 SELECT * INTO m FROM ff_private.ff360_inventory_materials WHERE id=NEW.material_id AND active FOR SHARE;
 IF NOT FOUND OR m.base_unit IS DISTINCT FROM NEW.unit_snapshot THEN RAISE EXCEPTION 'active material and matching stock unit required' USING ERRCODE='22023';END IF;
 SELECT * INTO w FROM ff_private.ff360_inventory_warehouses WHERE id=NEW.warehouse_id AND active FOR SHARE;
 IF NOT FOUND OR (w.branch_id IS NOT NULL AND NOT ff_private.ff360_is_operating_branch(w.branch_id)) OR (NEW.scope_branch_id IS NOT NULL AND NEW.scope_branch_id IS DISTINCT FROM w.branch_id) THEN RAISE EXCEPTION 'warehouse outside authorized scope' USING ERRCODE='42501';END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended('ff360-inventory-limit:'||w.id::text||':'||m.id::text,0));
 IF NEW.supersedes IS NOT NULL THEN
  SELECT * INTO prior FROM ff_private.ff360_inventory_limit_revisions WHERE id=NEW.supersedes FOR UPDATE;
  IF NOT FOUND OR ROW(prior.warehouse_id,prior.material_id) IS DISTINCT FROM ROW(NEW.warehouse_id,NEW.material_id) OR EXISTS(SELECT 1 FROM ff_private.ff360_inventory_limit_revisions WHERE supersedes=prior.id) THEN RAISE EXCEPTION 'limit revision must supersede current same-pair record' USING ERRCODE='22023';END IF;
 END IF;
 NEW.recorded_at:=clock_timestamp();
 RETURN NEW;
END $function$
;
CREATE FUNCTION ff_private.ff360_inventory_record_limit_dev(p_request uuid,p_branch uuid,p_warehouse uuid,p_material uuid,p_unit text,p_min numeric,p_max numeric,p_source text,p_approval text,p_supersedes uuid DEFAULT NULL)
RETURNS uuid LANGUAGE plpgsql SET search_path TO '' AS $fn$
DECLARE actor uuid:=auth.uid(); old ff_private.ff360_inventory_limit_revisions%ROWTYPE; digest text; result uuid;
BEGIN
 IF NOT ff_private.ff360_manager_context(p_branch) THEN RAISE EXCEPTION 'inventory limit manager scope required' USING ERRCODE='42501';END IF;
 IF NOT EXISTS(SELECT 1 FROM ff_private.ff360_inventory_dev_gate WHERE singleton AND enabled AND acceptance_ref IS NOT NULL) THEN RAISE EXCEPTION 'inventory development gate disabled' USING ERRCODE='55000';END IF;
 IF p_request IS NULL THEN RAISE EXCEPTION 'request identity required' USING ERRCODE='22023';END IF;
 digest:=ff_private.ff360_inventory_limit_request_hash(p_branch,p_warehouse,p_material,p_unit,p_min,p_max,p_source,p_approval,actor,p_supersedes);
 PERFORM pg_advisory_xact_lock(hashtextextended('ff360-inventory-limit-request:'||p_request::text,0));
 SELECT * INTO old FROM ff_private.ff360_inventory_limit_revisions WHERE request_id=p_request;
 IF FOUND THEN
  IF old.recorded_by IS DISTINCT FROM actor OR old.request_hash IS DISTINCT FROM digest THEN RAISE EXCEPTION 'inventory limit request conflict' USING ERRCODE='23505';END IF;
  RETURN old.id;
 END IF;
 INSERT INTO ff_private.ff360_inventory_limit_revisions(request_id,request_hash,scope_branch_id,warehouse_id,material_id,unit_snapshot,minimum_quantity,maximum_quantity,source_ref,approval_ref,recorded_by,supersedes)
 VALUES(p_request,digest,p_branch,p_warehouse,p_material,p_unit,trim_scale(p_min),trim_scale(p_max),btrim(p_source),btrim(p_approval),actor,p_supersedes)
 RETURNING id INTO result;
 RETURN result;
END $fn$;
REVOKE ALL ON FUNCTION ff_private.ff360_inventory_record_limit_dev(uuid,uuid,uuid,uuid,text,numeric,numeric,text,text,uuid) FROM PUBLIC,anon,authenticated,service_role;
-- Isolated fixture validates canonical hash and actual cloned unique/check constraints.
CREATE TEMP TABLE ff360_limit_request_qa (LIKE ff_private.ff360_inventory_limit_revisions INCLUDING DEFAULTS INCLUDING CONSTRAINTS INCLUDING INDEXES) ON COMMIT DROP;
DO $qa$
DECLARE w uuid:=gen_random_uuid();m uuid:=gen_random_uuid();a uuid:=gen_random_uuid();b uuid:=gen_random_uuid();req uuid:=gen_random_uuid();sup uuid:=gen_random_uuid();h text;other text;rejected boolean;hits integer:=0;
BEGIN
 h:=ff_private.ff360_inventory_limit_request_hash(NULL,w,m,'kg',5,20,'QA source','QA approval',a,NULL);
 IF h !~ '^[0-9a-f]{64}$' OR h IS DISTINCT FROM ff_private.ff360_inventory_limit_request_hash(NULL,w,m,'kg',5.000000,20.00,' QA source ',' QA approval ',a,NULL) THEN RAISE EXCEPTION 'canonical retry hash mismatch';END IF;hits:=hits+1;
 IF h=ff_private.ff360_inventory_limit_request_hash(NULL,w,m,'kg',6,20,'QA source','QA approval',a,NULL) OR h=ff_private.ff360_inventory_limit_request_hash(b,w,m,'kg',5,20,'QA source','QA approval',a,NULL) OR h=ff_private.ff360_inventory_limit_request_hash(NULL,w,m,'kg',5,20,'QA source','QA approval',b,NULL) OR h=ff_private.ff360_inventory_limit_request_hash(NULL,w,m,'kg',5,20,'QA source','QA approval',a,sup) THEN RAISE EXCEPTION 'scope actor or payload omitted from hash';END IF;hits:=hits+1;
 IF h=ff_private.ff360_inventory_limit_request_hash(NULL,w,m,'kg',5,20,'QA source','QA changed approval',a,NULL) OR h=ff_private.ff360_inventory_limit_request_hash(NULL,w,m,'kg',5,20,'QA changed source','QA approval',a,NULL) THEN RAISE EXCEPTION 'approval evidence omitted';END IF;hits:=hits+1;
 rejected:=false;BEGIN PERFORM ff_private.ff360_inventory_limit_request_hash(NULL,w,m,'kg',20,5,'QA source','QA approval',a,NULL);EXCEPTION WHEN invalid_parameter_value THEN rejected:=true;END;IF NOT rejected THEN RAISE EXCEPTION 'inverted bounds accepted';END IF;hits:=hits+1;
 rejected:=false;BEGIN PERFORM ff_private.ff360_inventory_limit_request_hash(NULL,w,m,'kg','NaN'::numeric,20,'QA source','QA approval',a,NULL);EXCEPTION WHEN invalid_parameter_value THEN rejected:=true;END;IF NOT rejected THEN RAISE EXCEPTION 'nonfinite bounds accepted';END IF;hits:=hits+1;
 rejected:=false;BEGIN PERFORM ff_private.ff360_inventory_limit_request_hash(NULL,w,m,'kg',0.0000001,20,'QA source','QA approval',a,NULL);EXCEPTION WHEN invalid_parameter_value THEN rejected:=true;END;IF NOT rejected THEN RAISE EXCEPTION 'excess precision accepted';END IF;hits:=hits+1;
 rejected:=false;BEGIN PERFORM ff_private.ff360_inventory_limit_request_hash(NULL,w,m,'kg',0,20,'QA source',NULL,a,NULL);EXCEPTION WHEN invalid_parameter_value THEN rejected:=true;END;IF NOT rejected THEN RAISE EXCEPTION 'missing approval accepted';END IF;hits:=hits+1;
 INSERT INTO pg_temp.ff360_limit_request_qa(request_id,request_hash,warehouse_id,material_id,unit_snapshot,minimum_quantity,maximum_quantity,source_ref,approval_ref,recorded_by) VALUES(req,h,w,m,'kg',5,20,'QA source','QA approval',a);
 rejected:=false;BEGIN INSERT INTO pg_temp.ff360_limit_request_qa(request_id,request_hash,warehouse_id,material_id,unit_snapshot,minimum_quantity,maximum_quantity,source_ref,approval_ref,recorded_by) VALUES(req,h,w,gen_random_uuid(),'kg',5,20,'QA source','QA approval',a);EXCEPTION WHEN unique_violation THEN rejected:=true;END;IF NOT rejected THEN RAISE EXCEPTION 'duplicate request key allowed';END IF;hits:=hits+1;
 rejected:=false;BEGIN INSERT INTO pg_temp.ff360_limit_request_qa(request_id,request_hash,warehouse_id,material_id,unit_snapshot,minimum_quantity,maximum_quantity,source_ref,approval_ref,recorded_by) VALUES(gen_random_uuid(),h,w,m,'kg',5,20,'QA source','QA approval',a);EXCEPTION WHEN unique_violation THEN rejected:=true;END;IF NOT rejected THEN RAISE EXCEPTION 'duplicate initial pair allowed';END IF;hits:=hits+1;
 rejected:=false;BEGIN PERFORM ff_private.ff360_inventory_record_limit_dev(req,NULL,w,m,'kg',5,20,'QA source','QA approval',NULL);EXCEPTION WHEN insufficient_privilege THEN rejected:=true;END;IF NOT rejected THEN RAISE EXCEPTION 'unbound command accepted';END IF;hits:=hits+1;
 rejected:=false;BEGIN INSERT INTO ff_private.ff360_inventory_limit_revisions(request_id,request_hash,warehouse_id,material_id,unit_snapshot,minimum_quantity,maximum_quantity,source_ref,approval_ref,recorded_by) VALUES(req,h,w,m,'kg',5,20,'QA source','QA approval',a);EXCEPTION WHEN insufficient_privilege THEN rejected:=true;END;IF NOT rejected THEN RAISE EXCEPTION 'unbound direct insert accepted';END IF;hits:=hits+1;
 IF EXISTS(SELECT 1 FROM ff_private.ff360_inventory_limit_revisions) OR NOT EXISTS(SELECT 1 FROM ff_private.ff360_inventory_dev_gate WHERE singleton AND NOT enabled) THEN RAISE EXCEPTION 'unexpected actual writes or gate activation';END IF;hits:=hits+1;
 IF EXISTS(SELECT 1 FROM unnest(ARRAY['anon','authenticated','service_role']) r WHERE has_function_privilege(r,'ff_private.ff360_inventory_record_limit_dev(uuid,uuid,uuid,uuid,text,numeric,numeric,text,text,uuid)','EXECUTE') OR has_function_privilege(r,'ff_private.ff360_inventory_limit_request_hash(uuid,uuid,uuid,text,numeric,numeric,text,text,uuid,uuid)','EXECUTE') OR has_function_privilege(r,'ff_private.ff360_inventory_limit_revision_guard()','EXECUTE')) THEN RAISE EXCEPTION 'unexpected client grant';END IF;hits:=hits+1;
 IF hits<>13 THEN RAISE EXCEPTION 'QA count mismatch';END IF;
END $qa$;

