-- F9: employee identity reconciliation, no account creation or permission change.
BEGIN;
CREATE TABLE ff_private.ff360_hr_identity_candidates(
 employee_code text PRIMARY KEY CHECK(employee_code ~ '^FF-EMP-[0-9]{4}$'),
 profile_user_id uuid UNIQUE REFERENCES public.ff_profiles(user_id),
 staff_id uuid UNIQUE REFERENCES public.ff_staff(id),
 source_key text NOT NULL DEFAULT 'kh.الموظفون' CHECK(source_key='kh.الموظفون'),
 match_method text NOT NULL CHECK(match_method IN ('unique_exact_name_candidate','explicit_evidence')),
 state text NOT NULL DEFAULT 'pending_review' CHECK(state IN ('pending_review','verified','rejected')),
 verified_by uuid REFERENCES public.ff_profiles(user_id),verification_ref text,
 observed_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 CHECK(profile_user_id IS NOT NULL OR staff_id IS NOT NULL),
 CHECK((state='verified' AND match_method='explicit_evidence' AND verified_by IS NOT NULL AND coalesce(length(btrim(verification_ref)),0) BETWEEN 5 AND 300) OR (state<>'verified' AND verified_by IS NULL AND verification_ref IS NULL))
);
ALTER TABLE ff_private.ff360_hr_identity_candidates ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON ff_private.ff360_hr_identity_candidates FROM PUBLIC,anon,authenticated,service_role;
CREATE VIEW ff_private.ff360_hr_identity_review_status WITH(security_invoker=true,security_barrier=true) AS
SELECT count(*) candidates,count(*) FILTER(WHERE state='verified') verified,count(*) FILTER(WHERE state='pending_review') pending,
 count(profile_user_id) profile_candidates,count(staff_id) staff_candidates
FROM ff_private.ff360_hr_identity_candidates;
REVOKE ALL ON ff_private.ff360_hr_identity_review_status FROM PUBLIC,anon,authenticated,service_role;
DO $qa$
DECLARE profile_id uuid;
BEGIN
 SELECT user_id INTO profile_id FROM public.ff_profiles WHERE active ORDER BY created_at LIMIT 1;
 IF profile_id IS NULL THEN RAISE EXCEPTION 'profile fixture unavailable';END IF;
 BEGIN
 INSERT INTO ff_private.ff360_hr_identity_candidates(employee_code,profile_user_id,match_method) VALUES('FF-EMP-9999',profile_id,'unique_exact_name_candidate');
 BEGIN UPDATE ff_private.ff360_hr_identity_candidates SET state='verified' WHERE employee_code='FF-EMP-9999';RAISE EXCEPTION 'name-only verification accepted';EXCEPTION WHEN check_violation THEN NULL;END;
 BEGIN INSERT INTO ff_private.ff360_hr_identity_candidates(employee_code,profile_user_id,match_method) VALUES('FF-EMP-9998',profile_id,'unique_exact_name_candidate');RAISE EXCEPTION 'duplicate account link accepted';EXCEPTION WHEN unique_violation THEN NULL;END;
 RAISE EXCEPTION USING ERRCODE='ZX001',MESSAGE='rollback candidate fixture';
 EXCEPTION WHEN SQLSTATE 'ZX001' THEN NULL;END;
 IF EXISTS(SELECT 1 FROM ff_private.ff360_hr_identity_candidates) THEN RAISE EXCEPTION 'fixture residue';END IF;
 IF EXISTS(SELECT 1 FROM unnest(ARRAY['anon','authenticated','service_role']) AS x(role_name) WHERE has_table_privilege(x.role_name,'ff_private.ff360_hr_identity_candidates','SELECT') OR has_table_privilege(x.role_name,'ff_private.ff360_hr_identity_candidates','INSERT')) THEN RAISE EXCEPTION 'private HR candidate access';END IF;
END $qa$;
COMMIT;