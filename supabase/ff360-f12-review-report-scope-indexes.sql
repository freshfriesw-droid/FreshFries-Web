-- Applied migration 20261204075112
-- F12 performance: narrowly scoped report indexes on new review tables.
-- No access policy, data, foreign-key or history change. No measured live-load claim.
SET LOCAL lock_timeout='3s';
DO $qa$
BEGIN
 IF EXISTS(SELECT 1 FROM ff_private.ff360_hr_day_reviews) OR EXISTS(SELECT 1 FROM ff_private.ff360_inventory_count_observations) OR EXISTS(SELECT 1 FROM ff_private.ff360_inventory_limit_revisions) THEN RAISE EXCEPTION 'nonempty history; schedule separate index build';END IF;
END $qa$;
CREATE INDEX ff360_hr_review_branch_day_idx ON ff_private.ff360_hr_day_reviews(branch_id,work_day);
CREATE INDEX ff360_hr_review_staff_day_idx ON ff_private.ff360_hr_day_reviews(staff_id,work_day);
CREATE INDEX ff360_count_material_wh_day_idx ON ff_private.ff360_inventory_count_observations(material_id,warehouse_id,business_date);
CREATE INDEX ff360_limit_material_wh_time_idx ON ff_private.ff360_inventory_limit_revisions(material_id,warehouse_id,recorded_at);
CREATE INDEX ff360_limit_wh_material_time_idx ON ff_private.ff360_inventory_limit_revisions(warehouse_id,material_id,recorded_at);
DO $qa$
DECLARE n integer;
BEGIN
 SELECT count(*) INTO n FROM pg_index i JOIN pg_class c ON c.oid=i.indexrelid JOIN pg_namespace ns ON ns.oid=c.relnamespace WHERE ns.nspname='ff_private' AND c.relname IN ('ff360_hr_review_branch_day_idx','ff360_hr_review_staff_day_idx','ff360_count_material_wh_day_idx','ff360_limit_material_wh_time_idx','ff360_limit_wh_material_time_idx') AND i.indisvalid AND i.indisready AND NOT i.indisunique AND i.indpred IS NULL;
 IF n<>5 THEN RAISE EXCEPTION 'index catalog validation failed';END IF;
 IF EXISTS(SELECT 1 FROM ff_private.ff360_hr_day_review_rollup) OR EXISTS(SELECT 1 FROM ff_private.ff360_inventory_count_review) OR EXISTS(SELECT 1 FROM ff_private.ff360_inventory_limit_review) THEN RAISE EXCEPTION 'unexpected data change';END IF;
 IF ff_private.ff360_institutional_dev_status(NULL) IS NOT NULL THEN RAISE EXCEPTION 'unbound manager result';END IF;
END $qa$;

