-- Applied migration 20261204085127
-- F8/F11 reject missing/null status explicitly at bounded report boundary.
CREATE OR REPLACE FUNCTION ff_private.ff360_gl_bound_center_period(p jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 IMMUTABLE
 SET search_path TO ''
AS $function$
DECLARE n int;
BEGIN
 IF jsonb_typeof(p) IS DISTINCT FROM 'object' OR jsonb_typeof(p->'rows') IS DISTINCT FROM 'array' OR p->>'source' IS DISTINCT FROM 'ff360_gl_period_movements_dev' OR p->>'mode' IS DISTINCT FROM 'development_period_movements_only' OR NOT coalesce(p->>'status' IN ('no_movements','review_required','verified_period_movements'),false) THEN RETURN NULL;END IF;
 n:=jsonb_array_length(p->'rows');
 IF p->>'status'='verified_period_movements' THEN
  IF n<1 OR p#>>'{totals,snapshot_groups}' IS DISTINCT FROM n::text THEN RETURN NULL;END IF;
  RETURN CASE WHEN n>200 THEN (p-'rows')||jsonb_build_object('rows','[]'::jsonb,'row_count',n,'details_status','limit_exceeded') ELSE p||jsonb_build_object('row_count',n,'details_status','complete') END;
 END IF;
 IF n<>0 OR p->'totals' IS DISTINCT FROM 'null'::jsonb THEN RETURN NULL;END IF;
 RETURN p||jsonb_build_object('row_count',0,'details_status','not_available');
END $function$
;
DO $qa$ BEGIN
 IF ff_private.ff360_gl_bound_center_period(jsonb_build_object('source','ff360_gl_period_movements_dev','mode','development_period_movements_only','totals',NULL,'rows','[]'::jsonb)) IS NOT NULL THEN RAISE EXCEPTION 'missing status accepted';END IF;
 IF ff_private.ff360_gl_bound_center_period(jsonb_build_object('source','ff360_gl_period_movements_dev','mode','development_period_movements_only','status',NULL,'totals',NULL,'rows','[]'::jsonb)) IS NOT NULL THEN RAISE EXCEPTION 'null status accepted';END IF;
END $qa$;

