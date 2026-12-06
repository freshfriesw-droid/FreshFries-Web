-- F12/D135: current field acceptance coverage; no data or privilege change.
-- Historical snapshots remain unchanged. Both RPCs retain their current owner/ACL.
DO $pre$
BEGIN
 IF md5(pg_get_functiondef('public.ff47_test_run_detail(uuid)'::regprocedure)) <> '1dd815c77c4282b89c9cf9028b18c032' OR
 md5(pg_get_functiondef('public.ff47_test_run_set_state(uuid,text)'::regprocedure)) <> 'd019c854cd9c65d467355a2ca7cffde0'
 THEN RAISE EXCEPTION 'FF47 baseline changed'; END IF;
END $pre$;
CREATE OR REPLACE FUNCTION public.ff47_test_run_detail(p_run uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
                                                                                                                                     DECLARE v_actor uuid:=auth.uid();v_run record;v_cases jsonb;v_history jsonb;
                                                                                                                                      v_coverage jsonb; v_total integer;v_passed integer;v_failed integer;v_blocked integer;v_not_tested integer;
                                                                                                                                      BEGIN
                                                                                                                                       IF v_actor IS NULL OR public.ff_step12_session_valid() IS DISTINCT FROM true OR NOT EXISTS (SELECT 1 FROM public.ff_profiles
                                                                                                                                         WHERE user_id=v_actor AND role='manager' AND active=true) THEN
                                                                                                                                           RAISE EXCEPTION 'صلاحية المدير العام مطلوبة' USING ERRCODE='42501'; END IF;
                                                                                                                                            SELECT * INTO v_run FROM public.ff47_test_runs WHERE id=p_run;
                                                                                                                                             IF NOT FOUND THEN RAISE EXCEPTION 'جولة الاختبار غير موجودة'; END IF;
                                                                                                                                              SELECT COUNT(*)::int, COUNT(*) FILTER(WHERE state='passed')::int,
                                                                                                                                                COUNT(*) FILTER(WHERE state='failed')::int,
                                                                                                                                                  COUNT(*) FILTER(WHERE state='blocked')::int,
                                                                                                                                                    COUNT(*) FILTER(WHERE state='not_tested')::int
                                                                                                                                                     INTO v_total,v_passed,v_failed,v_blocked,v_not_tested
                                                                                                                                                      FROM public.ff47_test_run_cases WHERE run_id=p_run;
                                                                                                                                                       SELECT COALESCE(pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
                                                                                                                                                         'key',test_key,'category',category_name,'title',title,'expected',expected,
                                                                                                                                                           'priority',priority,'state',state,'notes',notes,'tested_at',tested_at
                                                                                                                                                            ) ORDER BY sort_order),'[]'::jsonb) INTO v_cases
                                                                                                                                                             FROM public.ff47_test_run_cases WHERE run_id=p_run;
                                                                                                                                                              SELECT COALESCE(pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
                                                                                                                                                                'action',h.action,'key',h.test_key,'old_state',h.old_state,'new_state',h.new_state,
                                                                                                                                                                  'at',h.changed_at
                                                                                                                                                                   ) ORDER BY h.changed_at DESC,h.id DESC),'[]'::jsonb) INTO v_history
                                                                                                                                                                    FROM (SELECT * FROM public.ff47_test_audit WHERE run_id=p_run
                                                                                                                                                                      ORDER BY changed_at DESC,id DESC LIMIT 35) h;
                                                                                                                                                                       SELECT pg_catalog.jsonb_build_object(
 'active',count(*) FILTER(WHERE k.active)::int,
 'missing',count(*) FILTER(WHERE k.active AND c.test_key IS NULL)::int,
 'changed',count(*) FILTER(WHERE k.active AND c.test_key IS NOT NULL AND (c.sort_order,c.category_name,c.title,c.expected,c.priority) IS DISTINCT FROM (k.sort_order,k.category_name,k.title,k.expected,k.priority))::int,
 'retired',count(*) FILTER(WHERE c.test_key IS NOT NULL AND k.active IS DISTINCT FROM true)::int
) INTO v_coverage FROM public.ff47_test_catalog k
FULL JOIN (SELECT * FROM public.ff47_test_run_cases WHERE run_id=p_run) c ON c.test_key=k.test_key;
RETURN pg_catalog.jsonb_build_object(
                                                                                                                                                                         'run',pg_catalog.jsonb_build_object('id',v_run.id,'release_version',v_run.release_version,
                                                                                                                                                                            'title',v_run.title,'state',v_run.state,'created_at',v_run.created_at,
                                                                                                                                                                               'completed_at',v_run.completed_at),
                                                                                                                                                                                 'summary',pg_catalog.jsonb_build_object('total',v_total,'passed',v_passed,
                                                                                                                                                                                    'failed',v_failed,'blocked',v_blocked,'not_tested',v_not_tested),
                                                                                                                                                                                      'cases',v_cases,'audit',v_history,'catalog_coverage',v_coverage,
                                                                                                                                                                                        'production_certified',false);
                                                                                                                                                                                        END;
                                                                                                                                                                                        $function$;
CREATE OR REPLACE FUNCTION public.ff47_test_run_set_state(p_run uuid, p_state text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
                                                                                                                                                                                                                               DECLARE v_actor uuid:=auth.uid();v_old text;v_remaining integer;
                                                                                                                                                                                                                               BEGIN
                                                                                                                                                                                                                                IF v_actor IS NULL OR public.ff_step12_session_valid() IS DISTINCT FROM true OR NOT EXISTS (SELECT 1 FROM public.ff_profiles
                                                                                                                                                                                                                                  WHERE user_id=v_actor AND role='manager' AND active=true) THEN
                                                                                                                                                                                                                                    RAISE EXCEPTION 'صلاحية المدير العام مطلوبة' USING ERRCODE='42501'; END IF;
                                                                                                                                                                                                                                     IF p_state IS NULL OR p_state NOT IN ('in_progress','completed') THEN
                                                                                                                                                                                                                                       RAISE EXCEPTION 'حالة الجولة غير صالحة'; END IF;
                                                                                                                                                                                                                                        SELECT state INTO v_old FROM public.ff47_test_runs WHERE id=p_run FOR UPDATE;
                                                                                                                                                                                                                                         IF NOT FOUND THEN RAISE EXCEPTION 'جولة الاختبار غير موجودة'; END IF;
                                                                                                                                                                                                                                          IF v_old=p_state THEN RETURN pg_catalog.jsonb_build_object('saved',true,'unchanged',true); END IF;
                                                                                                                                                                                                                                           IF p_state='completed' THEN
 LOCK TABLE public.ff47_test_catalog IN SHARE MODE;
 IF NOT EXISTS(SELECT 1 FROM public.ff47_test_catalog WHERE active)
 OR EXISTS(SELECT 1 FROM public.ff47_test_catalog k
 FULL JOIN (SELECT * FROM public.ff47_test_run_cases WHERE run_id=p_run) c ON c.test_key=k.test_key
 WHERE (k.active AND (c.test_key IS NULL OR (c.sort_order,c.category_name,c.title,c.expected,c.priority) IS DISTINCT FROM (k.sort_order,k.category_name,k.title,k.expected,k.priority)))
 OR (c.test_key IS NOT NULL AND k.active IS DISTINCT FROM true))
 THEN RAISE EXCEPTION 'الجولة لا تطابق كتالوج الاختبار الحالي؛ أنشئ جولة جديدة للإصدار المطلوب' USING ERRCODE='55000'; END IF;
                                                                                                                                                                                                                                             SELECT COUNT(*)::int INTO v_remaining FROM public.ff47_test_run_cases
                                                                                                                                                                                                                                               WHERE run_id=p_run AND state<>'passed';
                                                                                                                                                                                                                                                 IF v_remaining>0 OR NOT EXISTS(SELECT 1 FROM public.ff47_test_run_cases WHERE run_id=p_run) THEN
                                                                                                                                                                                                                                                    RAISE EXCEPTION 'لا يمكن إكمال الجولة قبل نجاح جميع السيناريوهات'; END IF;
                                                                                                                                                                                                                                                     END IF;
                                                                                                                                                                                                                                                      IF v_actor IS NULL OR public.ff_step12_session_valid() IS DISTINCT FROM true OR NOT EXISTS (SELECT 1 FROM public.ff_profiles WHERE user_id=v_actor AND role='manager' AND active=true) THEN RAISE EXCEPTION 'صلاحية المدير العام مطلوبة' USING ERRCODE='42501'; END IF;
UPDATE public.ff47_test_runs SET state=p_state,updated_at=now(),
                                                                                                                                                                                                                                                        completed_at=CASE WHEN p_state='completed' THEN now() ELSE NULL END WHERE id=p_run;
                                                                                                                                                                                                                                                         INSERT INTO public.ff47_test_audit(run_id,action,actor_id,old_state,new_state)
                                                                                                                                                                                                                                                          VALUES(p_run,'run_state_changed',v_actor,v_old,p_state);
                                                                                                                                                                                                                                                           RETURN pg_catalog.jsonb_build_object('saved',true,'state',p_state);
                                                                                                                                                                                                                                                           END;
                                                                                                                                                                                                                                                           $function$;
DO $post$
DECLARE f oid;
BEGIN
 FOREACH f IN ARRAY ARRAY['public.ff47_test_run_detail(uuid)'::regprocedure::oid,'public.ff47_test_run_set_state(uuid,text)'::regprocedure::oid] LOOP
 IF has_function_privilege('anon',f,'EXECUTE') OR NOT has_function_privilege('authenticated',f,'EXECUTE') OR NOT has_function_privilege('service_role',f,'EXECUTE') OR (SELECT pg_get_userbyid(proowner) FROM pg_proc WHERE oid=f)<>'postgres'
 THEN RAISE EXCEPTION 'FF47 ACL changed'; END IF;
 END LOOP;
END $post$;
