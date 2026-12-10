-- Synthetic staff and applications only. No actual permission grant or employee write.
BEGIN;
DO $qa$
DECLARE
 m uuid:=gen_random_uuid();c uuid:=gen_random_uuid();s uuid:=gen_random_uuid();e uuid:=gen_random_uuid();
 sm uuid:=gen_random_uuid();sc uuid:=gen_random_uuid();ss uuid:=gen_random_uuid();se uuid:=gen_random_uuid();expired uuid:=gen_random_uuid();
 b uuid:=gen_random_uuid();b2 uuid:=gen_random_uuid();o uuid:=gen_random_uuid();drv uuid;app uuid;cmd text;x jsonb;
BEGIN
 INSERT INTO auth.users(id,email) VALUES(m,'manager@example.invalid'),(c,'cashier@example.invalid'),(s,'supervisor@example.invalid'),(e,'employee@example.invalid');
 INSERT INTO auth.sessions(id,user_id,created_at,not_after) VALUES(sm,m,now(),now()+interval '1 hour'),(sc,c,now(),now()+interval '1 hour'),(ss,s,now(),now()+interval '1 hour'),(se,e,now(),now()+interval '1 hour'),(expired,m,now()-interval '2 hours',now()-interval '1 hour');
 INSERT INTO public.ff_profiles(user_id,role,active,display_name) VALUES(m,'manager',true,'QA Manager'),(c,'cashier',true,'QA Cashier'),(s,'supervisor',true,'QA Supervisor'),(e,'customer_service',true,'QA Employee');
 INSERT INTO public.ff_branches VALUES(b,true),(b2,true);
 INSERT INTO public.ff_user_branches VALUES(c,b);
 INSERT INTO public.ff38_role_permission_defaults(role,permission_key,allowed) VALUES('cashier','edit_order',false);
 INSERT INTO public.ff_luxe_cashier_desks(code,branch_id,active,label) VALUES('qa-a',b,true,'QA A'),('qa-b',b,true,'QA B'),('qa-other',b2,true,'QA Other');
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',m,'session_id',expired,'role','authenticated')::text,true);
 FOREACH cmd IN ARRAY ARRAY[
 'select public.ff38_admin_link_user(''employee@example.invalid'',''QA Employee'',''driver'','||quote_literal(b)||'::uuid)',
 format('select public.ff38_admin_permission_audit(%L::uuid)',c),
 format('select public.ff38_admin_permission_matrix(%L::uuid)',c),
 format('select public.ff38_admin_set_permission(%L::uuid,%L,true)',c,'edit_order'),
 'select public.ff38_admin_staff_audit()',
 'select public.ff38_admin_staff_list()',
 format('select public.ff38_admin_staff_set_access(%L::uuid,%L,ARRAY[%L::uuid])',c,'cashier',b2),
 format('select public.ff38_admin_staff_set_active(%L::uuid,false)',c),
 format('select public.ff62_assembly_set_branch(%L::uuid,%L::uuid,true)',c,b2),
 format('select public.ff68_admin_staff_set_role(%L::uuid,%L,ARRAY[%L::uuid])',c,'assembly',b2),
 'select public.ff_luxe_manager_prepare_staff(''QA Applicant'',''+12025550123'',''applicant@example.invalid'',''cashier'',''QA qualification'',''QA synthetic address'',25,''single'',2)',
 format('select public.ff_luxe_set_cashier_desk(%L::uuid,%L)',c,'qa-a')
 ] LOOP
  BEGIN EXECUTE cmd;RAISE EXCEPTION 'expired staff operation accepted' USING ERRCODE='XX000';
  EXCEPTION WHEN insufficient_privilege THEN IF SQLERRM IS DISTINCT FROM 'جلسة غير صالحة' THEN RAISE EXCEPTION 'mandatory staff session gate not reached: %',SQLERRM;END IF;END;
 END LOOP;
 IF EXISTS(SELECT FROM public.ff38_staff_permission_overrides) OR EXISTS(SELECT FROM public.ff38_staff_permission_audit) OR EXISTS(SELECT FROM public.ff38_staff_admin_audit) OR EXISTS(SELECT FROM public.ff61_employee_applications) OR EXISTS(SELECT FROM public.ff_v9_assembly_access) OR EXISTS(SELECT FROM public.ff_luxe_cashier_staff_desks) THEN RAISE EXCEPTION 'expired staff operation changed state';END IF;
 IF NOT EXISTS(SELECT FROM public.ff_profiles WHERE user_id=c AND active AND role='cashier') OR NOT EXISTS(SELECT FROM public.ff_user_branches WHERE user_id=c AND branch_id=b) THEN RAISE EXCEPTION 'expired staff scope changed';END IF;
 -- Valid manager read, edit and audit retain the existing contract.
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',m,'session_id',sm,'role','authenticated')::text,true);
 x:=public.ff38_admin_staff_list();
 IF jsonb_array_length(x) IS DISTINCT FROM 4 OR NOT EXISTS(SELECT FROM jsonb_array_elements(x) j WHERE j->>'user_id'=c::text AND j->>'role'='cashier') THEN RAISE EXCEPTION 'staff list failed';END IF;
 x:=public.ff38_admin_permission_matrix(c);
 IF jsonb_array_length(x) IS DISTINCT FROM 1 OR x->0->>'effective' IS DISTINCT FROM 'false' THEN RAISE EXCEPTION 'permission baseline failed';END IF;
 x:=public.ff38_admin_set_permission(c,'edit_order',true);
 IF x->>'saved' IS DISTINCT FROM 'true' OR NOT EXISTS(SELECT FROM public.ff38_staff_permission_overrides WHERE user_id=c AND permission_key='edit_order' AND allowed) THEN RAISE EXCEPTION 'permission edit failed';END IF;
 x:=public.ff38_admin_permission_matrix(c);IF x->0->>'effective' IS DISTINCT FROM 'true' THEN RAISE EXCEPTION 'permission matrix failed';END IF;
 x:=public.ff38_admin_permission_audit(c);IF jsonb_array_length(x) IS DISTINCT FROM 1 OR x->0->>'new_override' IS DISTINCT FROM 'true' THEN RAISE EXCEPTION 'permission audit failed';END IF;
 x:=public.ff38_admin_set_permission(c,'edit_order',NULL);
 IF x->>'saved' IS DISTINCT FROM 'true' OR EXISTS(SELECT FROM public.ff38_staff_permission_overrides WHERE user_id=c) THEN RAISE EXCEPTION 'permission reset failed';END IF;
 -- Role transitions retain single-branch assembly rules and clear previous cashier desk.
 x:=public.ff_luxe_set_cashier_desk(c,'qa-a');IF x->>'desk' IS DISTINCT FROM 'qa-a' THEN RAISE EXCEPTION 'manager desk assignment failed';END IF;
 x:=public.ff68_admin_staff_set_role(c,'assembly',ARRAY[b]);
 IF x->>'saved' IS DISTINCT FROM 'true' OR NOT EXISTS(SELECT FROM public.ff_profiles WHERE user_id=c AND role='assembly') OR NOT EXISTS(SELECT FROM public.ff_v9_assembly_access WHERE user_id=c AND branch_id=b AND enabled) OR EXISTS(SELECT FROM public.ff_luxe_cashier_staff_desks WHERE user_id=c) THEN RAISE EXCEPTION 'assembly conversion failed';END IF;
 IF NOT EXISTS(SELECT FROM public.ff_audit_log WHERE actor_id=m AND action='a05_cashier_desk_reset' AND entity_id=c::text AND details->>'old_desk'='qa-a' AND details->>'new_role'='assembly') THEN RAISE EXCEPTION 'assembly desk removal audit missing';END IF;
 x:=public.ff62_assembly_set_branch(c,b2,true);
 IF x->>'enabled' IS DISTINCT FROM 'true' OR (SELECT count(*) FROM public.ff_v9_assembly_access WHERE user_id=c AND enabled)<>1 OR NOT EXISTS(SELECT FROM public.ff_v9_assembly_access WHERE user_id=c AND branch_id=b2 AND enabled) OR EXISTS(SELECT FROM public.ff_user_branches WHERE user_id=c AND branch_id=b) THEN RAISE EXCEPTION 'assembly transfer failed';END IF;
 x:=public.ff68_admin_staff_set_role(c,'cashier',ARRAY[b]);
 IF x->>'changed' IS DISTINCT FROM 'true' OR EXISTS(SELECT FROM public.ff_v9_assembly_access WHERE user_id=c AND enabled) THEN RAISE EXCEPTION 'assembly revocation failed';END IF;
 x:=public.ff38_admin_staff_set_access(c,'cashier',ARRAY[b,b2]);
 IF x->>'changed' IS DISTINCT FROM 'true' OR (SELECT count(*) FROM public.ff_user_branches WHERE user_id=c)<>2 THEN RAISE EXCEPTION 'staff access edit failed';END IF;
 x:=public.ff38_admin_staff_set_access(c,'cashier',ARRAY[b]);
 -- Existing employee linkage and driver safety, without creating a real account.
 x:=public.ff38_admin_link_user('employee@example.invalid','QA Driver','driver',b);
 IF x->>'linked' IS DISTINCT FROM 'true' OR x->>'user_id' IS DISTINCT FROM e::text THEN RAISE EXCEPTION 'existing account link failed';END IF;
 SELECT driver_id INTO drv FROM public.ff38_driver_links WHERE user_id=e;
 IF drv IS NULL OR NOT EXISTS(SELECT FROM public.ff_profiles WHERE user_id=e AND role='driver' AND display_name='QA Driver') THEN RAISE EXCEPTION 'driver linkage failed';END IF;
 INSERT INTO public.ff_orders(id,branch_id,created_by,order_type,status) VALUES(o,b,m,'delivery','sent');
 INSERT INTO public.ff38_delivery_tasks(order_id,driver_id,phase,cashier_stage) VALUES(o,drv,'assigned','ready');
 BEGIN PERFORM public.ff38_admin_staff_set_active(e,false);RAISE EXCEPTION 'active driver disabled' USING ERRCODE='XX000';EXCEPTION WHEN raise_exception THEN NULL;END;
 UPDATE public.ff38_delivery_tasks SET delivered_at=now(),phase='delivered' WHERE order_id=o;
 x:=public.ff38_admin_staff_set_active(e,false);
 IF x->>'changed' IS DISTINCT FROM 'true' OR EXISTS(SELECT FROM public.ff_profiles WHERE user_id=e AND active) OR EXISTS(SELECT FROM public.ff_drivers WHERE id=drv AND active) THEN RAISE EXCEPTION 'driver deactivation failed';END IF;
 x:=public.ff38_admin_staff_set_active(e,true);
 IF x->>'active' IS DISTINCT FROM 'true' OR NOT EXISTS(SELECT FROM public.ff_profiles WHERE user_id=e AND active) THEN RAISE EXCEPTION 'reactivation failed';END IF;
 x:=public.ff38_admin_staff_audit();IF jsonb_array_length(x)<5 THEN RAISE EXCEPTION 'staff audit failed';END IF;
 -- Manager prepares a pending application, never an auth account; duplicate is denied.
 x:=public.ff_luxe_manager_prepare_staff('QA Applicant','+12025550123','applicant@example.invalid','cashier','QA qualification','QA synthetic address',25,'single',2);
 app:=(x->>'application_id')::uuid;
 IF x->>'ok' IS DISTINCT FROM 'true' OR NOT EXISTS(SELECT FROM public.ff61_employee_applications WHERE id=app AND status='pending') OR EXISTS(SELECT FROM auth.users WHERE email='applicant@example.invalid') THEN RAISE EXCEPTION 'application preparation failed';END IF;
 BEGIN PERFORM public.ff_luxe_manager_prepare_staff('QA Applicant','+12025550123','applicant@example.invalid','cashier','QA qualification','QA synthetic address',25,'single',2);RAISE EXCEPTION 'duplicate application accepted' USING ERRCODE='XX000';EXCEPTION WHEN raise_exception THEN NULL;END;
 -- Existing approval delegation remains limited to its recent approved cashier.
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',s,'session_id',ss,'role','authenticated')::text,true);
 BEGIN PERFORM public.ff38_admin_staff_list();RAISE EXCEPTION 'supervisor staff list accepted' USING ERRCODE='XX000';EXCEPTION WHEN insufficient_privilege THEN NULL;END;
 BEGIN PERFORM public.ff_luxe_set_cashier_desk(c,'qa-b');RAISE EXCEPTION 'undelegated desk accepted' USING ERRCODE='XX000';EXCEPTION WHEN insufficient_privilege THEN NULL;END;
 INSERT INTO public.ff61_application_delegations VALUES(s,true);
 UPDATE public.ff61_employee_applications SET status='approved',approved_user_id=c,approved_role='cashier',decided_by=s,decided_at=now() WHERE id=app;
 x:=public.ff_luxe_set_cashier_desk(c,'qa-b');
 IF x->>'desk' IS DISTINCT FROM 'qa-b' OR NOT EXISTS(SELECT FROM public.ff_luxe_cashier_staff_desks WHERE user_id=c AND desk_code='qa-b' AND assigned_by=s) THEN RAISE EXCEPTION 'delegated cashier desk failed';END IF;
 BEGIN PERFORM public.ff_luxe_set_cashier_desk(c,'qa-other');RAISE EXCEPTION 'foreign desk accepted' USING ERRCODE='XX000';EXCEPTION WHEN raise_exception THEN NULL;END;
 INSERT INTO ff_private.step12_staff_session_cutoffs(user_id,not_before) VALUES(s,now()+interval '1 minute');
 BEGIN PERFORM public.ff_luxe_set_cashier_desk(c,'qa-a');RAISE EXCEPTION 'cutoff delegation accepted' USING ERRCODE='XX000';EXCEPTION WHEN insufficient_privilege THEN IF SQLERRM IS DISTINCT FROM 'جلسة غير صالحة' THEN RAISE;END IF;END;
 IF NOT EXISTS(SELECT FROM public.ff_luxe_cashier_staff_desks WHERE user_id=c AND desk_code='qa-b') THEN RAISE EXCEPTION 'cutoff changed desk';END IF;
 RAISE NOTICE 'PASS twelve staff RPCs: expired/cutoff denial, manager reads and edits, permission audit, assembly conversion, driver safety, application deduplication, delegated desk isolation';
END $qa$;
ROLLBACK;
