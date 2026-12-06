-- F9: preserve existing private attendance-review workflow; recheck current manager scope.
BEGIN;
DO $guard$ BEGIN
 IF md5(pg_get_functiondef('ff_private.ff360_pos_draft_scope_current(uuid)'::regprocedure))<>'84f462e679006cb107791dae575690be' OR md5(pg_get_functiondef('ff_private.ff360_master_editor_authorized(uuid,uuid)'::regprocedure))<>'58624fe87e3402d48286c4ec3cbf355b' THEN RAISE EXCEPTION 'manager session baseline changed';END IF;
 IF md5(pg_get_functiondef('ff_private.ff360_hr_day_review_guard()'::regprocedure))<>'4ae2e4d6fc5cef643ad4b71b4ed6925c' THEN RAISE EXCEPTION 'HR baseline changed: ff360_hr_day_review_guard';END IF;
 IF md5(pg_get_functiondef('ff_private.ff360_hr_review_day_dev(uuid,uuid,text,date,text,text,text,uuid)'::regprocedure))<>'fab10a09c8ab853b7e7435f4ec1f8b34' THEN RAISE EXCEPTION 'HR baseline changed: ff360_hr_review_day_dev';END IF;
 CREATE TEMP TABLE ff360_hr_session_before ON COMMIT DROP AS SELECT oid,proacl,proowner,provolatile,prosecdef,proconfig FROM pg_proc WHERE oid IN ('ff_private.ff360_hr_day_review_guard()'::regprocedure,'ff_private.ff360_hr_review_day_dev(uuid,uuid,text,date,text,text,text,uuid)'::regprocedure);
END $guard$;
CREATE OR REPLACE FUNCTION ff_private.ff360_hr_day_review_guard()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
DECLARE prior ff_private.ff360_hr_day_reviews%ROWTYPE;
BEGIN
 IF ff_private.ff360_pos_draft_scope_current(NEW.branch_id) IS DISTINCT FROM true OR NEW.reviewed_by IS DISTINCT FROM auth.uid() THEN RAISE EXCEPTION 'authorized manager review required' USING ERRCODE='42501';END IF;
 IF NEW.request_hash IS DISTINCT FROM encode(extensions.digest(jsonb_build_object('branch',NEW.branch_id,'employee',NEW.employee_code,'day',NEW.work_day,'status',NEW.day_status,'evidence',btrim(NEW.evidence_ref),'approval',btrim(NEW.approval_ref),'supersedes',NEW.supersedes)::text,'sha256'),'hex') THEN RAISE EXCEPTION 'review request hash mismatch' USING ERRCODE='23514';END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended('ff360-hr-day:'||NEW.employee_code||':'||NEW.work_day::text,0));
 IF ff_private.ff360_pos_draft_scope_current(NEW.branch_id) IS DISTINCT FROM true THEN RAISE EXCEPTION 'manager review scope required' USING ERRCODE='42501';END IF;
 IF NOT EXISTS(SELECT 1 FROM ff_private.ff360_hr_identity_candidates c JOIN public.ff_staff s ON s.id=c.staff_id WHERE c.employee_code=NEW.employee_code AND c.state='verified' AND c.staff_id=NEW.staff_id AND s.active AND s.branch_id=NEW.branch_id AND s.role<>'driver') OR NOT ff_private.ff360_is_operating_branch(NEW.branch_id) THEN RAISE EXCEPTION 'verified non-driver staff assignment required' USING ERRCODE='42501';END IF;
 IF NEW.work_day>public.ff_business_date(now()) OR NEW.work_day<date '2020-01-01' THEN RAISE EXCEPTION 'invalid review day' USING ERRCODE='22023';END IF;
 IF NEW.supersedes IS NOT NULL THEN
 SELECT * INTO prior FROM ff_private.ff360_hr_day_reviews WHERE id=NEW.supersedes FOR UPDATE;
 IF NOT FOUND OR ROW(prior.employee_code,prior.work_day,prior.staff_id,prior.branch_id) IS DISTINCT FROM ROW(NEW.employee_code,NEW.work_day,NEW.staff_id,NEW.branch_id) OR EXISTS(SELECT 1 FROM ff_private.ff360_hr_day_reviews WHERE supersedes=prior.id) THEN RAISE EXCEPTION 'review correction must supersede current same-day evidence' USING ERRCODE='22023';END IF;
 END IF;
 IF ff_private.ff360_pos_draft_scope_current(NEW.branch_id) IS DISTINCT FROM true THEN RAISE EXCEPTION 'manager review scope required' USING ERRCODE='42501';END IF;
 RETURN NEW;
END $function$
;
CREATE OR REPLACE FUNCTION ff_private.ff360_hr_review_day_dev(p_request uuid, p_branch uuid, p_employee text, p_day date, p_status text, p_evidence text, p_approval text, p_supersedes uuid DEFAULT NULL::uuid)
 RETURNS uuid
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
DECLARE old ff_private.ff360_hr_day_reviews%ROWTYPE; staff_key uuid;k uuid;digest text;evidence text:=btrim(p_evidence);approval text:=btrim(p_approval);
BEGIN
 IF ff_private.ff360_pos_draft_scope_current(p_branch) IS DISTINCT FROM true THEN RAISE EXCEPTION 'manager review scope required' USING ERRCODE='42501';END IF;
 IF p_request IS NULL OR p_branch IS NULL OR p_employee IS NULL OR p_day IS NULL OR p_status IS NULL OR p_status NOT IN ('present','absence_review','leave_review','rest_day_review') OR coalesce(length(evidence),0) NOT BETWEEN 5 AND 300 OR coalesce(length(approval),0) NOT BETWEEN 5 AND 300 THEN RAISE EXCEPTION 'explicit attendance evidence required' USING ERRCODE='22023';END IF;
 digest:=encode(extensions.digest(jsonb_build_object('branch',p_branch,'employee',p_employee,'day',p_day,'status',p_status,'evidence',evidence,'approval',approval,'supersedes',p_supersedes)::text,'sha256'),'hex');
 PERFORM pg_advisory_xact_lock(hashtextextended('ff360-hr-review:'||p_request::text,0));
 IF ff_private.ff360_pos_draft_scope_current(p_branch) IS DISTINCT FROM true THEN RAISE EXCEPTION 'manager review scope required' USING ERRCODE='42501';END IF;
 SELECT * INTO old FROM ff_private.ff360_hr_day_reviews WHERE request_id=p_request;
 IF FOUND THEN IF old.request_hash IS DISTINCT FROM digest OR old.reviewed_by IS DISTINCT FROM auth.uid() THEN RAISE EXCEPTION 'review request conflict' USING ERRCODE='23505';END IF;IF ff_private.ff360_pos_draft_scope_current(p_branch) IS DISTINCT FROM true THEN RAISE EXCEPTION 'manager review scope required' USING ERRCODE='42501';END IF;RETURN old.id;END IF;
 SELECT c.staff_id INTO staff_key FROM ff_private.ff360_hr_identity_candidates c JOIN public.ff_staff s ON s.id=c.staff_id WHERE c.employee_code=p_employee AND c.state='verified' AND s.active AND s.branch_id=p_branch AND s.role<>'driver' FOR SHARE OF c,s;
 IF NOT FOUND THEN RAISE EXCEPTION 'verified staff assignment required' USING ERRCODE='42501';END IF;
 IF ff_private.ff360_pos_draft_scope_current(p_branch) IS DISTINCT FROM true THEN RAISE EXCEPTION 'manager review scope required' USING ERRCODE='42501';END IF;
 INSERT INTO ff_private.ff360_hr_day_reviews(request_id,request_hash,employee_code,staff_id,branch_id,work_day,day_status,evidence_ref,approval_ref,reviewed_by,supersedes) VALUES(p_request,digest,p_employee,staff_key,p_branch,p_day,p_status,evidence,approval,auth.uid(),p_supersedes) RETURNING id INTO k;
 IF ff_private.ff360_pos_draft_scope_current(p_branch) IS DISTINCT FROM true THEN RAISE EXCEPTION 'manager review scope required' USING ERRCODE='42501';END IF;
 RETURN k;
END $function$
;
DO $guard$ BEGIN
 IF EXISTS(SELECT FROM pg_temp.ff360_hr_session_before b LEFT JOIN pg_proc p USING(oid) WHERE p.oid IS NULL OR ROW(p.proacl,p.proowner,p.provolatile,p.prosecdef,p.proconfig) IS DISTINCT FROM ROW(b.proacl,b.proowner,b.provolatile,b.prosecdef,b.proconfig)) THEN RAISE EXCEPTION 'HR function attributes changed';END IF;
END $guard$;
COMMIT;
