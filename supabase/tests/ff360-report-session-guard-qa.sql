-- Synthetic data only; rollback all test rows.
BEGIN;
DO $qa$
DECLARE m uuid:=gen_random_uuid();c uuid:=gen_random_uuid();b uuid:=gen_random_uuid();sm uuid:=gen_random_uuid();sc uuid:=gen_random_uuid();expired uuid:=gen_random_uuid();d date:=public.ff_business_date(now());cmd text;x jsonb;n integer;
BEGIN
 INSERT INTO auth.users(id,email) VALUES(m,'qa-report-manager@example.invalid'),(c,'qa-report-cashier@example.invalid');
 INSERT INTO auth.sessions(id,user_id,created_at,not_after) VALUES(sm,m,now(),now()+interval '1 hour'),(sc,c,now(),now()+interval '1 hour'),(expired,m,now()-interval '2 hours',now()-interval '1 hour');
 INSERT INTO public.ff_profiles(user_id,role,active,display_name) VALUES(m,'manager',true,'QA manager'),(c,'cashier',true,'QA cashier');
 INSERT INTO public.ff_branches(id,active) VALUES(b,true);
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',m,'session_id',expired,'role','authenticated')::text,true);
 FOREACH cmd IN ARRAY ARRAY[
 format('select public.ff_a10_report_grant(%L::uuid,%L,true)',c,'finance'),
 'select public.ff_a10_report_grants()',
 'select public.ff_report_preset_list()',
 'select public.ff_report_preset_save(''qa'',ARRAY[''summary''],''daily'')',
 format('select public.ff76_report_approval_save(%L::date,%L::uuid,%L,%L)',d,b,'qa','QA')
 ] LOOP
  BEGIN EXECUTE cmd; RAISE EXCEPTION 'expired report call accepted' USING ERRCODE='XX000'; EXCEPTION WHEN insufficient_privilege THEN IF SQLERRM IS DISTINCT FROM 'جلسة غير صالحة' THEN RAISE; END IF; END;
 END LOOP;
 IF EXISTS(SELECT FROM ff_private.a10_report_section_grants) OR EXISTS(SELECT FROM ff_private.a10_report_grant_audit) OR EXISTS(SELECT FROM public.ff_report_presets) OR EXISTS(SELECT FROM public.ff76_report_approvals) THEN RAISE EXCEPTION 'expired session changed report state'; END IF;
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',m,'session_id',sm,'role','authenticated')::text,true);
 IF public.ff_a10_report_grant(c,'finance',false) IS DISTINCT FROM true THEN RAISE EXCEPTION 'grant denied'; END IF;
 x:=public.ff_a10_report_grants();
 IF NOT EXISTS(SELECT FROM jsonb_array_elements(x->'grants') g WHERE g->>'user_id'=c::text AND g->>'section'='finance' AND g->>'allowed'='false' AND NOT g ? 'changed_by') THEN RAISE EXCEPTION 'grant projection failed'; END IF;
 PERFORM public.ff_a10_report_grant(c,'finance',NULL);
 IF EXISTS(SELECT FROM ff_private.a10_report_section_grants) OR (SELECT count(*) FROM ff_private.a10_report_grant_audit WHERE user_id=c AND actor_id=m)<>2 THEN RAISE EXCEPTION 'grant removal audit failed'; END IF;
 x:=public.ff76_report_approval_save(d,b,'first','');
 IF x->>'approved' IS DISTINCT FROM 'true' OR x->>'manager_name' IS DISTINCT FROM 'QA manager' THEN RAISE EXCEPTION 'approval failed'; END IF;
 x:=public.ff76_report_approval_save(d,b,'second','QA manager');
 IF (SELECT count(*) FROM public.ff76_report_approvals WHERE report_day=d AND branch_id=b AND manager_notes='second' AND approved_by=m)<>1 THEN RAISE EXCEPTION 'approval update duplicated or lost'; END IF;
 PERFORM public.ff_report_preset_save('qa',ARRAY['summary'],'daily');
 PERFORM public.ff_report_preset_save('qa',ARRAY['orders'],'daily');
 IF (SELECT count(*) FROM public.ff_report_preset_list() WHERE title='qa' AND sections=ARRAY['orders'])<>1 THEN RAISE EXCEPTION 'preset upsert failed'; END IF;
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',c,'session_id',sc,'role','authenticated')::text,true);
 IF EXISTS(SELECT FROM public.ff_report_preset_list()) THEN RAISE EXCEPTION 'cross-owner presets exposed'; END IF;
 PERFORM public.ff_report_preset_save('qa',ARRAY['summary'],'daily');
 IF (SELECT count(*) FROM public.ff_report_preset_list() WHERE title='qa' AND sections=ARRAY['summary'])<>1 THEN RAISE EXCEPTION 'staff own preset failed'; END IF;
 BEGIN PERFORM public.ff_a10_report_grants(); RAISE EXCEPTION 'staff grants read accepted' USING ERRCODE='XX000'; EXCEPTION WHEN insufficient_privilege THEN NULL; END;
 BEGIN PERFORM public.ff_a10_report_grant(c,'finance',true); RAISE EXCEPTION 'staff grant accepted' USING ERRCODE='XX000'; EXCEPTION WHEN insufficient_privilege THEN NULL; END;
 BEGIN PERFORM public.ff76_report_approval_save(d,b,'unauthorized','QA'); RAISE EXCEPTION 'staff approval accepted' USING ERRCODE='XX000'; EXCEPTION WHEN insufficient_privilege THEN NULL; END;
 INSERT INTO ff_private.step12_staff_session_cutoffs(user_id,not_before) VALUES(c,now()+interval '1 minute');
 BEGIN PERFORM public.ff_report_preset_save('qa',ARRAY['finance'],'daily'); RAISE EXCEPTION 'cutoff save accepted' USING ERRCODE='XX000'; EXCEPTION WHEN insufficient_privilege THEN IF SQLERRM IS DISTINCT FROM 'جلسة غير صالحة' THEN RAISE; END IF; END;
 BEGIN PERFORM public.ff_report_preset_list(); RAISE EXCEPTION 'cutoff read accepted' USING ERRCODE='XX000'; EXCEPTION WHEN insufficient_privilege THEN IF SQLERRM IS DISTINCT FROM 'جلسة غير صالحة' THEN RAISE; END IF; END;
 IF NOT EXISTS(SELECT FROM public.ff_report_presets WHERE owner_id=c AND title='qa' AND sections=ARRAY['summary']) THEN RAISE EXCEPTION 'cutoff changed preset'; END IF;
 RAISE NOTICE 'PASS five report RPCs: expired/cutoff denial, manager-only grant and approval, audit, unique upserts and owner isolation';
END $qa$;
ROLLBACK;
