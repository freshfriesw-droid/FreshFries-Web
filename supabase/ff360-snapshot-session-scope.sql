-- F3/F6/F12: existing current-session authority on shared operational read scopes.
BEGIN;
SET LOCAL lock_timeout='5s';
DO $guard$
BEGIN
 IF md5(pg_get_functiondef('ff_private.a08_dashboard_scope(uuid)'::regprocedure))<>'3e0438e7d87d166d1ea66b5d49aead20' THEN RAISE EXCEPTION 'Scope baseline changed: a08_dashboard_scope';END IF;
 IF md5(pg_get_functiondef('public.ff38_snapshot()'::regprocedure))<>'af903f101584a53872da42059c22d405' THEN RAISE EXCEPTION 'Scope baseline changed: ff38_snapshot';END IF;
 IF md5(pg_get_functiondef('public.ff_v12_assembly_me()'::regprocedure))<>'1a069c31acd5ea7864f69ff5a3058f1b' THEN RAISE EXCEPTION 'Scope baseline changed: ff_v12_assembly_me';END IF;
END $guard$;
CREATE OR REPLACE FUNCTION ff_private.a08_dashboard_scope(p_branch uuid)
 RETURNS TABLE(role_name text, branch_ids uuid[], driver_id uuid)
 LANGUAGE plpgsql
 STABLE
 SET search_path TO ''
AS $function$
DECLARE uid uuid:=auth.uid(); r text; branches uuid[]; driver uuid;
BEGIN
 select p.role into r from public.ff_profiles p where p.user_id=uid and p.active;
 if uid is null or not public.ff_step12_session_valid() or r is null or r not in ('manager','supervisor','customer_service','cashier','driver','assembly','burger_kitchen') then
  raise exception 'حساب موظف فعّال مطلوب' using errcode='42501'; end if;
 if r in ('supervisor','customer_service') and not public.ff38_permission_allowed(uid,'view_reports') then
  raise exception 'ليست لديك صلاحية المؤشرات' using errcode='42501';end if;
 
 if exists(select 1 from public.ff38_staff_permission_overrides where user_id=uid and permission_key='view_reports' and allowed=false) then
 raise exception 'صلاحية المؤشرات مسحوبة' using errcode='42501';end if;
 if r='assembly' and public.ff_v12_assembly_me()->>'is_assembly' is distinct from 'true' then
 raise exception 'صلاحية التجميع مسحوبة' using errcode='42501';end if;
 if r='burger_kitchen' then perform public.ff_burger_my_branch();end if;
 if r='driver' then
  select d.id,array[d.branch_id] into driver,branches from public.ff38_driver_links l join public.ff_drivers d on d.id=l.driver_id and d.active where l.user_id=uid;
  if driver is null then raise exception 'حساب الموصل غير مربوط' using errcode='42501';end if;
 elsif r<>'manager' then
  select array_agg(distinct ub.branch_id) into branches from public.ff_user_branches ub where ub.user_id=uid;
 end if;
 if r='customer_service' or (r='supervisor' and coalesce(cardinality(branches),0)=0) then
 select array_agg(b.id) into branches from public.ff_branches b where b.active;end if;
 if p_branch is not null and not exists(select 1 from public.ff_branches b where b.id=p_branch and (r='manager' or b.id=any(branches))) then
  raise exception 'الفرع غير مصرح به' using errcode='42501';end if;
 if r<>'manager' and coalesce(cardinality(branches),0)=0 then raise exception 'لم يحدد فرع للحساب' using errcode='42501';end if;

 RETURN QUERY SELECT r,branches,driver;
END $function$;
CREATE OR REPLACE FUNCTION public.ff38_snapshot()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
                                DECLARE v_role text;v_driver uuid;v_branch uuid;v_data jsonb;
                                BEGIN
                                 SELECT role INTO v_role FROM public.ff_profiles WHERE user_id=auth.uid() AND active LIMIT 1;
                                  IF NOT public.ff_step12_session_valid() OR v_role IS NULL OR v_role NOT IN ('manager','customer_service','cashier','driver','supervisor') THEN
                                    RAISE EXCEPTION 'حسابك غير مفعل في نظام v38' USING ERRCODE='42501'; END IF;
                                     SELECT driver_id INTO v_driver FROM public.ff38_driver_links WHERE user_id=auth.uid();
                                      IF v_role='driver' AND v_driver IS NULL THEN RAISE EXCEPTION 'يجب أن يربط المدير حسابك بالموصل أولاً' USING ERRCODE='42501'; END IF;
                                       
                                        SELECT jsonb_build_object(
                                          'role',v_role,'user_id',auth.uid(),'driver_id',v_driver,
                                            'my_presence',(SELECT p.state FROM public.ff38_driver_presence p WHERE p.driver_id=v_driver),
                                              'branches',(SELECT coalesce(jsonb_agg(jsonb_build_object('id',b.id,'name',b.name,'code',b.code) ORDER BY b.name),'[]'::jsonb)
                                                  FROM public.ff_branches b WHERE b.active AND ff_private.a10_branch_visible(v_role,b.id)),
                                                    'drivers',CASE WHEN v_role IN ('manager','customer_service','supervisor') THEN
                                                       (SELECT coalesce(jsonb_agg(jsonb_build_object('id',d.id,'name',d.name,'branch_id',d.branch_id,
                                                            'state',coalesce(p.state,'offline'),'last_seen_at',p.last_seen_at,
                                                                 'connected',coalesce(p.last_seen_at>now()-interval '90 seconds',false),
                                                                      'active_count',(SELECT count(*) FROM public.ff38_delivery_tasks t WHERE t.driver_id=d.id AND t.delivered_at IS NULL)) ORDER BY d.name),'[]'::jsonb)
                                                                           FROM public.ff_drivers d LEFT JOIN public.ff38_driver_presence p ON p.driver_id=d.id WHERE d.active AND ff_private.a10_branch_visible(v_role,d.branch_id))
                                                                              ELSE '[]'::jsonb END,
                                                                                'offers',(SELECT coalesce(jsonb_agg(jsonb_build_object('id',f.id,'order_id',f.order_id,'driver_id',f.driver_id,
                                                                                     'status',f.status,'expires_at',f.expires_at,'order_number',o.order_number,'area',o.area_snapshot,
                                                                                          'branch_id',o.branch_id,'offered_at',f.offered_at) ORDER BY f.offered_at DESC),'[]'::jsonb)
                                                                                              FROM public.ff38_dispatch_offers f JOIN public.ff_orders o ON o.id=f.order_id
                                                                                                  WHERE f.status='offered' AND f.expires_at>now() AND ff_private.a10_branch_visible(v_role,o.branch_id) AND (v_role IN ('manager','customer_service','supervisor') OR (v_role='driver' AND f.driver_id=v_driver))),
                                                                                                    'orders',(SELECT coalesce(jsonb_agg(jsonb_build_object(
                                                                                                          'id',o.id,'number',o.order_number,'branch_id',o.branch_id,'area',o.area_snapshot,
                                                                                                                'phone',CASE WHEN v_role='driver' AND (t.driver_id IS DISTINCT FROM v_driver) THEN '' ELSE o.phone_snapshot END,
                                                                                                                      'notes',o.notes,'delivery_fee',o.delivery_fee,'items_total',o.items_total,'total',o.total,
                                                                                                                            'status',o.status,'driver_id',t.driver_id,'driver_name',assigned_driver.name,'phase',t.phase,'cashier_stage',t.cashier_stage,
                                                                                                                                  'created_at',o.created_at,'assigned_at',t.assigned_at,'picked_up_at',t.picked_up_at,
                                                                                                                                        'delivered_at',t.delivered_at,
                                                                                                                                              'items',(SELECT coalesce(jsonb_agg(jsonb_build_object('name',it.item_name,'item_notes',it.item_notes,'qty',it.quantity,'price',it.unit_price) ORDER BY it.item_name),'[]'::jsonb)
                                                                                                                                                      FROM public.ff_order_items it WHERE it.order_id=o.id)) ORDER BY o.created_at DESC),'[]'::jsonb)
                                                                                                                                                          FROM (SELECT candidate.* FROM public.ff_orders candidate
 WHERE candidate.order_type='delivery' AND candidate.created_at>now()-interval '14 days'
 AND ff_private.a10_branch_visible(v_role,candidate.branch_id)
 AND (v_role IN ('manager','customer_service','supervisor')
 OR (v_role='cashier' AND ff_private.a05_can_read_order(candidate.id))
 OR (v_role='driver' AND EXISTS(SELECT 1 FROM public.ff38_delivery_tasks dt WHERE dt.order_id=candidate.id AND dt.driver_id=v_driver)))
 ORDER BY candidate.created_at DESC LIMIT 300) o
                                                                                                                                                              LEFT JOIN public.ff38_delivery_tasks t ON t.order_id=o.id
                                                                                                                                                                  LEFT JOIN public.ff_drivers assigned_driver ON assigned_driver.id=t.driver_id
                                                                                                                                                                      WHERE ff_private.a10_branch_visible(v_role,o.branch_id)
 AND (v_role IN ('manager','customer_service','supervisor')
                                                                                                                                                                                       OR (v_role='cashier' AND ff_private.a05_can_read_order(o.id))
                                                                                                                                                                                                  OR (v_role='driver' AND t.driver_id=v_driver))
                                                                                                                                                                                                      )
                                                                                                                                                                                                       ) INTO v_data;
                                                                                                                                                                                                        RETURN v_data;
                                                                                                                                                                                                        END $function$;
CREATE OR REPLACE FUNCTION public.ff_v12_assembly_me()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
                                          DECLARE v_role text;v_branch uuid;v_name text;v_count integer;
                                          BEGIN
                                           SELECT p.role INTO v_role FROM public.ff_profiles p WHERE p.user_id=auth.uid() AND p.active;
                                            IF NOT public.ff_step12_session_valid() OR v_role IS DISTINCT FROM 'assembly' THEN RETURN pg_catalog.jsonb_build_object('is_assembly',false); END IF;
                                             SELECT count(*), (array_agg(a.branch_id))[1] INTO v_count,v_branch
                                              FROM public.ff_v9_assembly_access a
                                               JOIN public.ff_user_branches ub ON ub.user_id=a.user_id AND ub.branch_id=a.branch_id
                                                JOIN public.ff_branches b ON b.id=a.branch_id AND b.active
                                                 WHERE a.user_id=auth.uid() AND a.enabled;
                                                  IF v_count<>1 THEN RETURN pg_catalog.jsonb_build_object('is_assembly',false,'reason','assembly_branch_count'); END IF;
                                                   SELECT name INTO v_name FROM public.ff_branches WHERE id=v_branch;
                                                    RETURN pg_catalog.jsonb_build_object('is_assembly',true,'branch',pg_catalog.jsonb_build_object('id',v_branch,'name',v_name));
                                                    END $function$;
DO $verify$
BEGIN
 IF (SELECT proacl::text FROM pg_proc WHERE oid='ff_private.a08_dashboard_scope(uuid)'::regprocedure)<>'{postgres=X/postgres}' THEN RAISE EXCEPTION 'Grant changed: a08_dashboard_scope';END IF;
 IF (SELECT proacl::text FROM pg_proc WHERE oid='public.ff38_snapshot()'::regprocedure)<>'{postgres=X/postgres,authenticated=X/postgres,service_role=X/postgres}' THEN RAISE EXCEPTION 'Grant changed: ff38_snapshot';END IF;
 IF (SELECT proacl::text FROM pg_proc WHERE oid='public.ff_v12_assembly_me()'::regprocedure)<>'{postgres=X/postgres,authenticated=X/postgres,service_role=X/postgres}' THEN RAISE EXCEPTION 'Grant changed: ff_v12_assembly_me';END IF;
END $verify$;
COMMIT;
