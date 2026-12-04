begin;
CREATE OR REPLACE FUNCTION public.ff360_branch_manager_overview() RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
DECLARE u uuid:=auth.uid(); sid uuid; b uuid; result jsonb;
BEGIN
 BEGIN sid:=(auth.jwt()->>'session_id')::uuid;EXCEPTION WHEN OTHERS THEN RETURN NULL;END;
 IF u IS NULL OR sid IS NULL OR NOT EXISTS(SELECT 1 FROM auth.sessions s WHERE s.id=sid AND s.user_id=u AND (s.not_after IS NULL OR s.not_after>now())) THEN RETURN NULL;END IF;
 SELECT d.branch_id INTO b FROM ff_private.ff360_employee_duty_roles d JOIN public.ff_profiles p ON p.user_id=d.profile_user_id AND p.active AND p.role='cashier' JOIN ff_private.ff360_employee_master_refs e ON e.employee_code=d.employee_code AND e.source_present JOIN public.ff_branches br ON br.id=d.branch_id
 WHERE d.duty_role='branch_manager' AND d.active AND d.profile_user_id=u AND EXISTS(SELECT 1 FROM public.ff_user_branches ub WHERE ub.user_id=u AND ub.branch_id=d.branch_id) AND ff_private.ff360_is_operating_branch(d.branch_id)
 AND ((br.code='sam_mall' AND e.master_data->>'branch'='سام مول' AND e.master_data->>'duties'='مدير فرع سام مول') OR (br.code='khamseen' AND e.master_data->>'branch'='الخمسين' AND e.master_data->>'duties'='مدير فرع الخمسين') OR (br.code='cairo' AND e.master_data->>'branch'='الإدارة العامة' AND e.master_data->>'duties' LIKE '%مدير القاهرة%'));
 IF b IS NULL THEN RETURN NULL;END IF;
 SELECT jsonb_build_object('schema_version',1,'branch_id',b,'scope','assigned_branch_only','business_day',public.ff_business_date(now()),'as_of',statement_timestamp(),'orders_today',count(*),'active_orders',count(*) FILTER(WHERE status NOT IN ('delivered','cancelled','canceled','closed')),'completed_orders',count(*) FILTER(WHERE status='delivered'),'late_orders',count(*) FILTER(WHERE status NOT IN ('delivered','cancelled','canceled','closed') AND created_at<=now()-interval '30 minutes')) INTO result
 FROM public.ff_orders WHERE branch_id=b AND public.ff_business_date(created_at)=public.ff_business_date(now());
 RETURN result;
END $$;
REVOKE ALL ON FUNCTION public.ff360_branch_manager_overview() FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.ff360_branch_manager_overview() TO authenticated;
commit;