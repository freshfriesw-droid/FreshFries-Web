-- F11 D129: use the existing session admission without changing report contracts or ACLs.
BEGIN;
DO $guard$ BEGIN
 IF md5(pg_get_functiondef('public.ff_a10_report_grant(uuid,text,boolean)'::regprocedure)) IS DISTINCT FROM '06c962d593004faea1db56b7ab267ad8' THEN RAISE EXCEPTION 'unexpected ff_a10_report_grant baseline'; END IF;
 IF md5(pg_get_functiondef('public.ff_a10_report_grants()'::regprocedure)) IS DISTINCT FROM '4af89438e5b8407c7a2f9f38d93e0d5b' THEN RAISE EXCEPTION 'unexpected ff_a10_report_grants baseline'; END IF;
 IF md5(pg_get_functiondef('public.ff_report_preset_list()'::regprocedure)) IS DISTINCT FROM '64c323da9a948e86c1b5596e05d4d3b2' THEN RAISE EXCEPTION 'unexpected ff_report_preset_list baseline'; END IF;
 IF md5(pg_get_functiondef('public.ff_report_preset_save(text,text[],text)'::regprocedure)) IS DISTINCT FROM 'd9fda1eda67ad48c2477235eaaa01281' THEN RAISE EXCEPTION 'unexpected ff_report_preset_save baseline'; END IF;
 IF md5(pg_get_functiondef('public.ff76_report_approval_save(date,uuid,text,text)'::regprocedure)) IS DISTINCT FROM '73539ecaf21fb5a208306b93221ea37b' THEN RAISE EXCEPTION 'unexpected ff76_report_approval_save baseline'; END IF;
END $guard$;
CREATE OR REPLACE FUNCTION public.ff_a10_report_grant(p_user uuid, p_section text, p_allowed boolean)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
 IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION 'جلسة غير صالحة' USING ERRCODE='42501'; END IF;
 IF auth.uid() IS NULL OR NOT public.ff_is_manager() THEN RAISE EXCEPTION 'تفويض التقارير للمدير العام فقط' USING ERRCODE='42501';END IF;
 IF NOT EXISTS(SELECT FROM public.ff_profiles p WHERE p.user_id=p_user AND p.active AND p.role<>'manager') OR p_section NOT IN ('summary','finance','orders','branches','drivers','staff','areas','items','ratings','cases','attendance','analytics','comparisons','approval') THEN RAISE EXCEPTION 'حساب أو قسم غير صالح';END IF;
 IF p_allowed IS NULL THEN DELETE FROM ff_private.a10_report_section_grants WHERE user_id=p_user AND section=p_section;
 ELSE INSERT INTO ff_private.a10_report_section_grants(user_id,section,allowed,changed_by) VALUES(p_user,p_section,p_allowed,auth.uid()) ON CONFLICT(user_id,section) DO UPDATE SET allowed=excluded.allowed,changed_by=excluded.changed_by,changed_at=clock_timestamp();END IF;
 INSERT INTO ff_private.a10_report_grant_audit(user_id,section,allowed,actor_id) VALUES(p_user,p_section,p_allowed,auth.uid());RETURN true;
END $function$
;

CREATE OR REPLACE FUNCTION public.ff_a10_report_grants()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
 IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION 'جلسة غير صالحة' USING ERRCODE='42501'; END IF;
 IF auth.uid() IS NULL OR NOT public.ff_is_manager() THEN RAISE EXCEPTION 'تفويض التقارير للمدير العام فقط' USING ERRCODE='42501';END IF;
 RETURN jsonb_build_object('accounts',coalesce((SELECT jsonb_agg(jsonb_build_object('id',p.user_id,'name',p.display_name,'role',p.role) ORDER BY p.display_name) FROM public.ff_profiles p WHERE p.active AND p.role<>'manager'),'[]'::jsonb),'grants',coalesce((SELECT jsonb_agg(to_jsonb(g)-'changed_by') FROM ff_private.a10_report_section_grants g),'[]'::jsonb));
END $function$
;

CREATE OR REPLACE FUNCTION public.ff_report_preset_list()
 RETURNS TABLE(title text, sections text[], trend text)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
 IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION 'جلسة غير صالحة' USING ERRCODE='42501'; END IF;
 RETURN QUERY select t.title,t.sections,t.trend from public.ff_report_presets t join public.ff_profiles p on p.user_id=t.owner_id and p.active
 where p.user_id=auth.uid() order by t.title;
END $function$
;

CREATE OR REPLACE FUNCTION public.ff_report_preset_save(p_title text, p_sections text[], p_trend text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
 IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION 'جلسة غير صالحة' USING ERRCODE='42501'; END IF;
 if not exists(select from public.ff_profiles where user_id=auth.uid() and active) then raise exception 'غير مخول';end if;
 if exists(select from unnest(p_sections) s where s is null or s !~ '^[a-z_]{1,40}$') then raise exception 'قسم غير صالح';end if;
 insert into public.ff_report_presets values(auth.uid(),trim(p_title),p_sections,p_trend)
 on conflict(owner_id,title) do update set sections=excluded.sections,trend=excluded.trend;
end $function$
;

CREATE OR REPLACE FUNCTION public.ff76_report_approval_save(p_day date, p_branch uuid, p_notes text, p_manager_name text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_uid uuid:=auth.uid();v_record public.ff76_report_approvals;
BEGIN
 IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION 'جلسة غير صالحة' USING ERRCODE='42501'; END IF;
 IF v_uid IS NULL OR NOT EXISTS(SELECT 1 FROM public.ff_profiles WHERE user_id=v_uid AND role='manager' AND active)
 THEN RAISE EXCEPTION 'اعتماد التقرير للمدير فقط' USING ERRCODE='42501'; END IF;
 IF p_day>public.ff_business_date(now()) OR p_day<date '2020-01-01'
 THEN RAISE EXCEPTION 'تاريخ الاعتماد غير صالح'; END IF;
 IF length(coalesce(p_notes,''))>3000 OR length(coalesce(p_manager_name,''))>120
 THEN RAISE EXCEPTION 'الملاحظات أو الاسم تجاوزا الحد'; END IF;
 IF p_branch IS NOT NULL AND NOT EXISTS (SELECT 1 FROM public.ff_branches WHERE id=p_branch)
 THEN RAISE EXCEPTION 'الفرع غير صحيح'; END IF;
 INSERT INTO public.ff76_report_approvals(report_day,scope_key,branch_id,manager_notes,manager_name,approved_by,approved_at)
 VALUES(p_day,coalesce(p_branch::text,'all'),p_branch,coalesce(p_notes,''),coalesce(nullif(trim(p_manager_name),''),(SELECT display_name FROM public.ff_profiles WHERE user_id=v_uid)),v_uid,now())
 ON CONFLICT(report_day,scope_key) DO UPDATE SET
 manager_notes=excluded.manager_notes,manager_name=excluded.manager_name,
 approved_by=excluded.approved_by,approved_at=excluded.approved_at
 RETURNING * INTO v_record;
 RETURN jsonb_build_object('approved',true,'manager_name',v_record.manager_name,'approved_at',v_record.approved_at,'notes',v_record.manager_notes);
END $function$
;

COMMIT;
