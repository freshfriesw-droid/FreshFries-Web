-- Owner instruction: preserve existing cashier roles, add separately scoped branch oversight.
BEGIN;
CREATE TABLE ff_private.ff360_employee_duty_roles(
 employee_code text NOT NULL REFERENCES ff_private.ff360_employee_master_refs(employee_code),
 duty_role text NOT NULL CHECK(duty_role IN ('executive_director','branch_manager')),branch_id uuid REFERENCES public.ff_branches(id),profile_user_id uuid REFERENCES public.ff_profiles(user_id),
 approval_ref text NOT NULL CHECK(length(btrim(approval_ref))>=5),created_at timestamptz NOT NULL DEFAULT clock_timestamp(),active boolean NOT NULL DEFAULT true,
 PRIMARY KEY(employee_code,duty_role),CHECK((duty_role='executive_director' AND branch_id IS NULL) OR (duty_role='branch_manager' AND branch_id IS NOT NULL)));
ALTER TABLE ff_private.ff360_employee_duty_roles ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON ff_private.ff360_employee_duty_roles FROM PUBLIC,anon,authenticated,service_role;
-- Bind only the unique active cashier matching the authoritative employee, current branch and desk.
INSERT INTO ff_private.ff360_employee_duty_roles(employee_code,duty_role,branch_id,profile_user_id,approval_ref)
SELECT e.employee_code,'branch_manager',b.id,p.user_id,'Owner directive 2026-12-04; authoritative branch manager duties and matching current cashier'
FROM ff_private.ff360_employee_master_refs e JOIN public.ff_branches b ON b.code='sam_mall' AND b.active
JOIN public.ff_profiles p ON p.active AND p.role='cashier' AND p.display_name=e.master_data->>'name'
WHERE e.source_present AND e.employee_code='FF-EMP-0024' AND e.master_data->>'branch'='سام مول' AND e.master_data->>'duties'='مدير فرع سام مول'
AND (SELECT count(*) FROM public.ff_profiles p2 WHERE p2.active AND p2.display_name=e.master_data->>'name')=1
AND EXISTS(SELECT 1 FROM public.ff_user_branches u WHERE u.user_id=p.user_id AND u.branch_id=b.id)
AND NOT EXISTS(SELECT 1 FROM public.ff_user_branches u WHERE u.user_id=p.user_id AND u.branch_id<>b.id)
AND EXISTS(SELECT 1 FROM public.ff_luxe_cashier_staff_desks d WHERE d.user_id=p.user_id AND d.desk_code='sam_mall');
INSERT INTO ff_private.ff360_employee_duty_roles(employee_code,duty_role,branch_id,approval_ref)
SELECT e.employee_code,'branch_manager',b.id,'Owner directive 2026-12-04; authoritative duty, account binding pending'
FROM ff_private.ff360_employee_master_refs e JOIN public.ff_branches b ON b.code=CASE e.employee_code WHEN 'FF-EMP-0002' THEN 'cairo' WHEN 'FF-EMP-0028' THEN 'khamseen' END AND b.active
WHERE e.source_present AND e.employee_code IN ('FF-EMP-0002','FF-EMP-0028');
INSERT INTO ff_private.ff360_employee_duty_roles(employee_code,duty_role,approval_ref)
SELECT employee_code,'executive_director','Owner directive 2026-12-04; authoritative duty, supervisor account binding pending' FROM ff_private.ff360_employee_master_refs WHERE employee_code='FF-EMP-0002' AND source_present;
CREATE FUNCTION public.ff360_branch_manager_overview() RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $fn$
DECLARE u uuid:=auth.uid(); sid uuid; b uuid; result jsonb;
BEGIN
 BEGIN sid:=(auth.jwt()->>'session_id')::uuid;EXCEPTION WHEN OTHERS THEN RETURN NULL;END;
 IF u IS NULL OR sid IS NULL OR NOT EXISTS(SELECT 1 FROM auth.sessions s WHERE s.id=sid AND s.user_id=u AND (s.not_after IS NULL OR s.not_after>now())) THEN RETURN NULL;END IF;
 SELECT d.branch_id INTO b FROM ff_private.ff360_employee_duty_roles d JOIN public.ff_profiles p ON p.user_id=d.profile_user_id AND p.active AND p.role='cashier' JOIN ff_private.ff360_employee_master_refs e ON e.employee_code=d.employee_code AND e.source_present
 WHERE d.duty_role='branch_manager' AND d.active AND d.profile_user_id=u AND EXISTS(SELECT 1 FROM public.ff_user_branches ub WHERE ub.user_id=u AND ub.branch_id=d.branch_id) AND ff_private.ff360_is_operating_branch(d.branch_id);
 IF b IS NULL THEN RETURN NULL;END IF;
 SELECT jsonb_build_object('schema_version',1,'branch_id',b,'scope','assigned_branch_only','business_day',public.ff_business_date(now()),'as_of',statement_timestamp(),'orders_today',count(*),'active_orders',count(*) FILTER(WHERE status NOT IN ('delivered','cancelled','canceled','closed')),'completed_orders',count(*) FILTER(WHERE status='delivered'),'late_orders',count(*) FILTER(WHERE status NOT IN ('delivered','cancelled','canceled','closed') AND created_at<=now()-interval '30 minutes')) INTO result
 FROM public.ff_orders WHERE branch_id=b AND public.ff_business_date(created_at)=public.ff_business_date(now());
 RETURN result;
END $fn$;
REVOKE ALL ON FUNCTION public.ff360_branch_manager_overview() FROM PUBLIC,anon,service_role;
GRANT EXECUTE ON FUNCTION public.ff360_branch_manager_overview() TO authenticated;
DO $qa$
DECLARE u uuid;sid uuid;other uuid;other_sid uuid;b uuid;r jsonb;
BEGIN
 IF (SELECT count(*) FROM ff_private.ff360_employee_duty_roles)<>4 OR (SELECT count(*) FROM ff_private.ff360_employee_duty_roles WHERE profile_user_id IS NOT NULL)<>1 THEN RAISE EXCEPTION 'duty assignment evidence mismatch';END IF;
 IF public.ff360_branch_manager_overview() IS NOT NULL THEN RAISE EXCEPTION 'anonymous branch overview';END IF;
 SELECT d.profile_user_id,d.branch_id,s.id INTO u,b,sid FROM ff_private.ff360_employee_duty_roles d JOIN auth.sessions s ON s.user_id=d.profile_user_id WHERE d.profile_user_id IS NOT NULL AND (s.not_after IS NULL OR s.not_after>now()) ORDER BY s.created_at DESC LIMIT 1;
 IF u IS NOT NULL THEN
 PERFORM set_config('request.jwt.claim.sub',u::text,true);PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',u,'session_id',sid,'role','authenticated')::text,true);
 r:=public.ff360_branch_manager_overview();
 IF r->>'branch_id' IS DISTINCT FROM b::text OR r->>'scope' IS DISTINCT FROM 'assigned_branch_only' THEN RAISE EXCEPTION 'branch overview scope mismatch';END IF;
 END IF;
 SELECT p.user_id,s.id INTO other,other_sid FROM public.ff_profiles p JOIN auth.sessions s ON s.user_id=p.user_id WHERE p.role='cashier' AND p.active AND p.user_id IS DISTINCT FROM u AND (s.not_after IS NULL OR s.not_after>now()) ORDER BY s.created_at DESC LIMIT 1;
 IF other IS NOT NULL THEN
 PERFORM set_config('request.jwt.claim.sub',other::text,true);PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',other,'session_id',other_sid,'role','authenticated')::text,true);
 IF public.ff360_branch_manager_overview() IS NOT NULL THEN RAISE EXCEPTION 'ordinary cashier got branch management';END IF;
 END IF;
END $qa$;
COMMIT;