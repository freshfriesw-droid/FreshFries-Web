-- F9 decision 43: evidence-backed daily attendance review only. Existing driver sessions remain source records.
BEGIN;
CREATE TABLE ff_private.ff360_hr_day_reviews(
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),request_id uuid NOT NULL UNIQUE,request_hash text NOT NULL CHECK(request_hash ~ '^[0-9a-f]{64}$'),
 employee_code text NOT NULL REFERENCES ff_private.ff360_hr_identity_candidates(employee_code),
 staff_id uuid NOT NULL REFERENCES public.ff_staff(id),branch_id uuid NOT NULL REFERENCES public.ff_branches(id),
 work_day date NOT NULL,day_status text NOT NULL CHECK(day_status IN ('present','absence_review','leave_review','rest_day_review')),
 evidence_ref text NOT NULL CHECK(length(btrim(evidence_ref)) BETWEEN 5 AND 300),approval_ref text NOT NULL CHECK(length(btrim(approval_ref)) BETWEEN 5 AND 300),
 reviewed_by uuid NOT NULL REFERENCES public.ff_profiles(user_id),reviewed_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 supersedes uuid UNIQUE REFERENCES ff_private.ff360_hr_day_reviews(id),
 environment text NOT NULL DEFAULT 'development' CHECK(environment='development'));
CREATE UNIQUE INDEX ff360_hr_day_initial_unique ON ff_private.ff360_hr_day_reviews(employee_code,work_day) WHERE supersedes IS NULL;
ALTER TABLE ff_private.ff360_hr_day_reviews ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON ff_private.ff360_hr_day_reviews FROM PUBLIC,anon,authenticated,service_role;
CREATE TRIGGER ff360_hr_day_review_immutable BEFORE UPDATE OR DELETE ON ff_private.ff360_hr_day_reviews FOR EACH ROW EXECUTE FUNCTION ff_private.ff360_financial_immutable();
CREATE FUNCTION ff_private.ff360_hr_day_review_guard() RETURNS trigger LANGUAGE plpgsql SET search_path TO '' AS $fn$
DECLARE prior ff_private.ff360_hr_day_reviews%ROWTYPE;
BEGIN
 PERFORM pg_advisory_xact_lock(hashtextextended('ff360-hr-day:'||NEW.employee_code||':'||NEW.work_day::text,0));
 IF NOT EXISTS(SELECT 1 FROM ff_private.ff360_hr_identity_candidates c JOIN public.ff_staff s ON s.id=c.staff_id WHERE c.employee_code=NEW.employee_code AND c.state='verified' AND c.staff_id=NEW.staff_id AND s.active AND s.branch_id=NEW.branch_id AND s.role<>'driver') OR NOT ff_private.ff360_is_operating_branch(NEW.branch_id) THEN RAISE EXCEPTION 'verified non-driver staff assignment required' USING ERRCODE='42501';END IF;
 IF NEW.work_day>public.ff_business_date(now()) OR NEW.work_day<date '2020-01-01' THEN RAISE EXCEPTION 'invalid review day' USING ERRCODE='22023';END IF;
 IF NEW.supersedes IS NOT NULL THEN
 SELECT * INTO prior FROM ff_private.ff360_hr_day_reviews WHERE id=NEW.supersedes FOR UPDATE;
 IF NOT FOUND OR ROW(prior.employee_code,prior.work_day,prior.staff_id,prior.branch_id) IS DISTINCT FROM ROW(NEW.employee_code,NEW.work_day,NEW.staff_id,NEW.branch_id) OR EXISTS(SELECT 1 FROM ff_private.ff360_hr_day_reviews WHERE supersedes=prior.id) THEN RAISE EXCEPTION 'review correction must supersede current same-day evidence' USING ERRCODE='22023';END IF;
 END IF;
 RETURN NEW;
END $fn$;
CREATE TRIGGER ff360_hr_day_review_guard BEFORE INSERT ON ff_private.ff360_hr_day_reviews FOR EACH ROW EXECUTE FUNCTION ff_private.ff360_hr_day_review_guard();
CREATE FUNCTION ff_private.ff360_hr_review_day_dev(p_request uuid,p_branch uuid,p_employee text,p_day date,p_status text,p_evidence text,p_approval text,p_supersedes uuid DEFAULT NULL) RETURNS uuid LANGUAGE plpgsql SET search_path TO '' AS $fn$
DECLARE old ff_private.ff360_hr_day_reviews%ROWTYPE; staff_key uuid;k uuid;digest text;evidence text:=btrim(p_evidence);approval text:=btrim(p_approval);
BEGIN
 IF NOT ff_private.ff360_manager_context(p_branch) THEN RAISE EXCEPTION 'manager review scope required' USING ERRCODE='42501';END IF;
 IF p_request IS NULL OR p_branch IS NULL OR p_employee IS NULL OR p_day IS NULL OR p_status IS NULL OR p_status NOT IN ('present','absence_review','leave_review','rest_day_review') OR coalesce(length(evidence),0) NOT BETWEEN 5 AND 300 OR coalesce(length(approval),0) NOT BETWEEN 5 AND 300 THEN RAISE EXCEPTION 'explicit attendance evidence required' USING ERRCODE='22023';END IF;
 digest:=encode(extensions.digest(jsonb_build_object('branch',p_branch,'employee',p_employee,'day',p_day,'status',p_status,'evidence',evidence,'approval',approval,'supersedes',p_supersedes)::text,'sha256'),'hex');
 PERFORM pg_advisory_xact_lock(hashtextextended('ff360-hr-review:'||p_request::text,0));
 SELECT * INTO old FROM ff_private.ff360_hr_day_reviews WHERE request_id=p_request;
 IF FOUND THEN IF old.request_hash IS DISTINCT FROM digest OR old.reviewed_by IS DISTINCT FROM auth.uid() THEN RAISE EXCEPTION 'review request conflict' USING ERRCODE='23505';END IF;RETURN old.id;END IF;
 SELECT c.staff_id INTO staff_key FROM ff_private.ff360_hr_identity_candidates c JOIN public.ff_staff s ON s.id=c.staff_id WHERE c.employee_code=p_employee AND c.state='verified' AND s.active AND s.branch_id=p_branch AND s.role<>'driver' FOR SHARE OF c,s;
 IF NOT FOUND THEN RAISE EXCEPTION 'verified staff assignment required' USING ERRCODE='42501';END IF;
 INSERT INTO ff_private.ff360_hr_day_reviews(request_id,request_hash,employee_code,staff_id,branch_id,work_day,day_status,evidence_ref,approval_ref,reviewed_by,supersedes) VALUES(p_request,digest,p_employee,staff_key,p_branch,p_day,p_status,evidence,approval,auth.uid(),p_supersedes) RETURNING id INTO k;
 RETURN k;
END $fn$;
CREATE VIEW ff_private.ff360_hr_current_day_reviews WITH(security_invoker=true,security_barrier=true) AS
SELECT r.* FROM ff_private.ff360_hr_day_reviews r WHERE NOT EXISTS(SELECT 1 FROM ff_private.ff360_hr_day_reviews x WHERE x.supersedes=r.id);
REVOKE ALL ON FUNCTION ff_private.ff360_hr_day_review_guard(),ff_private.ff360_hr_review_day_dev(uuid,uuid,text,date,text,text,text,uuid) FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON ff_private.ff360_hr_current_day_reviews FROM PUBLIC,anon,authenticated,service_role;
DO $qa$
DECLARE m uuid;ms uuid;b uuid;b2 uuid;emp text;req uuid:=gen_random_uuid();v uuid;v2 uuid;dt date:=public.ff_business_date(now());
BEGIN
 SELECT p.user_id,s.id INTO m,ms FROM public.ff_profiles p JOIN auth.sessions s ON s.user_id=p.user_id WHERE p.role='manager' AND p.active AND (s.not_after IS NULL OR s.not_after>now()) ORDER BY s.created_at DESC LIMIT 1;
 SELECT c.employee_code,s.branch_id INTO emp,b FROM ff_private.ff360_hr_identity_candidates c JOIN public.ff_staff s ON s.id=c.staff_id WHERE c.state='pending_review' AND s.active AND s.role<>'driver' AND ff_private.ff360_is_operating_branch(s.branch_id) ORDER BY c.employee_code LIMIT 1;
 SELECT id INTO b2 FROM public.ff_branches WHERE id<>b AND ff_private.ff360_is_operating_branch(id) LIMIT 1;
 IF m IS NULL OR emp IS NULL OR b2 IS NULL THEN RAISE EXCEPTION 'fixture unavailable';END IF;
 BEGIN
 PERFORM set_config('request.jwt.claim.sub',m::text,true);PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',m,'session_id',ms,'role','authenticated')::text,true);
 BEGIN PERFORM ff_private.ff360_hr_review_day_dev(req,b,emp,dt,'present','QA evidence','QA approval');RAISE EXCEPTION 'unverified identity accepted';EXCEPTION WHEN SQLSTATE '42501' THEN NULL;END;
 UPDATE ff_private.ff360_hr_identity_candidates SET state='verified',match_method='explicit_evidence',verified_by=m,verification_ref='QA rollback evidence only' WHERE employee_code=emp;
 v:=ff_private.ff360_hr_review_day_dev(req,b,emp,dt,'absence_review','QA evidence','QA approval');
 IF v IS DISTINCT FROM ff_private.ff360_hr_review_day_dev(req,b,emp,dt,'absence_review','QA evidence','QA approval') THEN RAISE EXCEPTION 'review replay failed';END IF;
 BEGIN PERFORM ff_private.ff360_hr_review_day_dev(gen_random_uuid(),b,emp,dt,'present','QA evidence','QA approval');RAISE EXCEPTION 'duplicate review accepted';EXCEPTION WHEN unique_violation THEN NULL;END;
 BEGIN PERFORM ff_private.ff360_hr_review_day_dev(gen_random_uuid(),b2,emp,dt,'present','QA evidence','QA approval');RAISE EXCEPTION 'cross branch accepted';EXCEPTION WHEN SQLSTATE '42501' THEN NULL;END;
 v2:=ff_private.ff360_hr_review_day_dev(gen_random_uuid(),b,emp,dt,'leave_review','QA correction evidence','QA approval',v);
 IF (SELECT count(*) FROM ff_private.ff360_hr_current_day_reviews WHERE employee_code=emp AND work_day=dt)<>1 OR NOT EXISTS(SELECT 1 FROM ff_private.ff360_hr_current_day_reviews WHERE id=v2 AND day_status='leave_review') THEN RAISE EXCEPTION 'correction state mismatch';END IF;
 BEGIN PERFORM ff_private.ff360_hr_review_day_dev(gen_random_uuid(),b,emp,dt,'present','QA evidence','QA approval',v);RAISE EXCEPTION 'stale review superseded';EXCEPTION WHEN SQLSTATE '22023' THEN NULL;END;
 BEGIN UPDATE ff_private.ff360_hr_day_reviews SET day_status='present' WHERE id=v;RAISE EXCEPTION 'history changed';EXCEPTION WHEN SQLSTATE '55000' THEN NULL;END;
 RAISE EXCEPTION USING ERRCODE='ZX001',MESSAGE='rollback HR review QA';
 EXCEPTION WHEN SQLSTATE 'ZX001' THEN NULL;END;
 IF EXISTS(SELECT 1 FROM ff_private.ff360_hr_day_reviews) OR EXISTS(SELECT 1 FROM ff_private.ff360_hr_identity_candidates WHERE state='verified') THEN RAISE EXCEPTION 'fixture residue';END IF;
END $qa$;
COMMIT;