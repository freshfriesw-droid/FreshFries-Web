-- Existing ff360_atomic_qa fixture supplies session/auth/profile tables.
DO $$ BEGIN IF current_database()<>'ff360_atomic_qa' THEN RAISE EXCEPTION 'disposable database only'; END IF; END $$;
CREATE TABLE ff_private.a10_report_section_grants(user_id uuid NOT NULL,section text NOT NULL,allowed boolean NOT NULL,changed_by uuid NOT NULL,changed_at timestamptz NOT NULL DEFAULT clock_timestamp(),PRIMARY KEY(user_id,section));
CREATE TABLE ff_private.a10_report_grant_audit(id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,user_id uuid NOT NULL,section text NOT NULL,allowed boolean,actor_id uuid NOT NULL,created_at timestamptz NOT NULL DEFAULT clock_timestamp());
CREATE TABLE public.ff_report_presets(owner_id uuid NOT NULL,title text NOT NULL,sections text[] NOT NULL,trend text NOT NULL,PRIMARY KEY(owner_id,title));
CREATE TABLE public.ff76_report_approvals(id uuid PRIMARY KEY DEFAULT gen_random_uuid(),report_day date NOT NULL,scope_key text NOT NULL,branch_id uuid,manager_notes text NOT NULL DEFAULT '',manager_name text NOT NULL DEFAULT '',approved_by uuid NOT NULL,approved_at timestamptz NOT NULL DEFAULT now(),UNIQUE(report_day,scope_key));
CREATE OR REPLACE FUNCTION public.ff_a10_report_grant(p_user uuid, p_section text, p_allowed boolean)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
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
 IF auth.uid() IS NULL OR NOT public.ff_is_manager() THEN RAISE EXCEPTION 'تفويض التقارير للمدير العام فقط' USING ERRCODE='42501';END IF;
 RETURN jsonb_build_object('accounts',coalesce((SELECT jsonb_agg(jsonb_build_object('id',p.user_id,'name',p.display_name,'role',p.role) ORDER BY p.display_name) FROM public.ff_profiles p WHERE p.active AND p.role<>'manager'),'[]'::jsonb),'grants',coalesce((SELECT jsonb_agg(to_jsonb(g)-'changed_by') FROM ff_private.a10_report_section_grants g),'[]'::jsonb));
END $function$
;

CREATE OR REPLACE FUNCTION public.ff_business_date(ts timestamp with time zone)
 RETURNS date
 LANGUAGE sql
 IMMUTABLE STRICT
 SET search_path TO ''
AS $function$
  SELECT CASE
    WHEN EXTRACT(HOUR FROM ts AT TIME ZONE 'Asia/Aden') >= 8
    THEN (ts AT TIME ZONE 'Asia/Aden')::date
    ELSE ((ts AT TIME ZONE 'Asia/Aden')::date - 1)
  END
$function$
;

CREATE OR REPLACE FUNCTION public.ff_is_manager()
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$ SELECT EXISTS(
 SELECT 1 FROM public.ff_profiles p
 WHERE p.user_id=auth.uid() AND p.role='manager' AND p.active=true
); $function$
;

CREATE OR REPLACE FUNCTION public.ff_report_preset_list()
 RETURNS TABLE(title text, sections text[], trend text)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
 select t.title,t.sections,t.trend from public.ff_report_presets t join public.ff_profiles p on p.user_id=t.owner_id and p.active
 where p.user_id=auth.uid() order by t.title
$function$
;

CREATE OR REPLACE FUNCTION public.ff_report_preset_save(p_title text, p_sections text[], p_trend text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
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
