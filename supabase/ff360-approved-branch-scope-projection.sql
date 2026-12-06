BEGIN;
-- D126/D127: a private projection of the approved KH branch codes, not a new source of truth.
-- This initial projection MUST preserve the current scope exactly. No auto-activation of a new branch.
DO $baseline$
BEGIN
 IF md5(pg_get_functiondef('ff_private.ff360_is_operating_branch(uuid)'::regprocedure))<>'41e7c9298140027cb1d729f4a2e454b0' OR to_regclass('ff_private.ff360_operating_branch_refs') IS NOT NULL THEN RAISE EXCEPTION 'branch scope baseline changed';END IF;
END $baseline$;
CREATE TABLE ff_private.ff360_operating_branch_refs(
 branch_id uuid PRIMARY KEY REFERENCES public.ff_branches(id),
 reference_code text NOT NULL UNIQUE CHECK(length(btrim(reference_code))>0 AND reference_code=btrim(reference_code)),
 source_record bigint NOT NULL CHECK(source_record>0),
 source_decision bigint NOT NULL CHECK(source_decision>0),
 source_code_hash text NOT NULL CHECK(source_code_hash~'^[0-9a-f]{64}$'),
 recorded_at timestamptz NOT NULL DEFAULT now()
);
ALTER TABLE ff_private.ff360_operating_branch_refs ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE ff_private.ff360_operating_branch_refs FROM PUBLIC,anon,authenticated,service_role;
-- Exact approved source-code snapshot from KH kh."الفروع", record 4, decision 126.
DO $seed$
DECLARE codes jsonb:='["cairo","khamseen","sam_mall"]'::jsonb; h text:='ed2194253f846b948965e92cae9248e852f80651260249b7e276bc62053d07c9';
BEGIN
 IF encode(extensions.digest(codes::text,'sha256'),'hex')<>h THEN RAISE EXCEPTION 'KH code snapshot hash mismatch';END IF;
 INSERT INTO ff_private.ff360_operating_branch_refs(branch_id,reference_code,source_record,source_decision,source_code_hash)
 SELECT b.id,b.code,4,126,h FROM public.ff_branches b JOIN jsonb_array_elements_text(codes) c(code) ON c.code=b.code WHERE b.active;
 IF (SELECT jsonb_agg(reference_code ORDER BY reference_code) FROM ff_private.ff360_operating_branch_refs) IS DISTINCT FROM codes
 OR EXISTS(SELECT 1 FROM public.ff_branches b WHERE ff_private.ff360_is_operating_branch(b.id) IS DISTINCT FROM EXISTS(SELECT 1 FROM ff_private.ff360_operating_branch_refs r WHERE r.branch_id=b.id)) THEN RAISE EXCEPTION 'approved scope differs from baseline';END IF;
END $seed$;
CREATE OR REPLACE FUNCTION ff_private.ff360_is_operating_branch(p_branch uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE
 SET search_path TO ''
AS $function$
 SELECT p_branch IS NOT NULL AND EXISTS(
  SELECT 1 FROM ff_private.ff360_operating_branch_refs r
  JOIN public.ff_branches b ON b.id=r.branch_id AND b.code=r.reference_code
  WHERE b.id=p_branch AND b.active
 )
$function$;
DO $verify$
BEGIN
 IF EXISTS(SELECT 1 FROM pg_proc WHERE oid='ff_private.ff360_is_operating_branch(uuid)'::regprocedure AND (proacl::text IS DISTINCT FROM '{postgres=X/postgres}' OR prosecdef OR provolatile<>'s' OR proconfig IS DISTINCT FROM ARRAY['search_path=""']::text[])) THEN RAISE EXCEPTION 'scope predicate attributes changed';END IF;
END $verify$;
COMMIT;
