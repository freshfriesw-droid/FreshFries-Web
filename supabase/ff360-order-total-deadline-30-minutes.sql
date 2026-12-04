-- Owner instruction 2026-12-04: total active delivery age, fixed 30 minute maximum; offer acceptance remains separate.
BEGIN;
CREATE OR REPLACE FUNCTION public.ff40_operations_alerts(p_branch uuid DEFAULT NULL::uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
 DECLARE
 v_uid uuid:=auth.uid();
 v_role text;
 v_result jsonb;
 BEGIN
 SELECT role INTO v_role FROM public.ff_profiles WHERE user_id=v_uid AND active=true;
 IF v_role IS NULL OR v_role NOT IN ('manager','customer_service','supervisor','cashier')
 OR NOT public.ff38_permission_allowed(v_uid,'view_reports') THEN
 RAISE EXCEPTION 'ليس لديك صلاحية متابعة التنبيهات التشغيلية' USING ERRCODE='42501';
 END IF;
 IF p_branch IS NOT NULL AND NOT EXISTS(SELECT 1 FROM public.ff_branches WHERE id=p_branch AND ff_private.a10_branch_visible(v_role,p_branch)) THEN RAISE EXCEPTION 'الفرع غير مصرح به' USING ERRCODE='42501'; END IF;

 WITH scope AS MATERIALIZED (
 SELECT o.id,o.order_number,o.branch_id,o.status,o.created_at,o.area_snapshot,
 t.order_id AS task_order_id,t.driver_id,t.phase,t.cashier_stage,
 t.assigned_at,t.picked_up_at,t.delivered_at
 FROM public.ff_orders o
 LEFT JOIN public.ff38_delivery_tasks t ON t.order_id=o.id
 WHERE o.order_type='delivery'
 AND o.status NOT IN ('delivered','cancelled','canceled','closed')
 AND o.created_at>now()-interval '14 days'
 AND (p_branch IS NULL OR o.branch_id=p_branch)
 AND ff_private.a10_branch_visible(v_role,o.branch_id) AND (v_role<>'cashier' OR ff_private.a05_can_read_order(o.id))
 ),
 alerts AS (
 SELECT 'waiting'::text AS kind,2 AS severity,s.id AS order_id,s.order_number,s.branch_id,
 'طلب ينتظر الموصل'::text AS title,
 'بلغ عمر الطلب 30 دقيقة ولم يُسند بعد'::text AS description,
 s.created_at AS since_at
 FROM scope s WHERE s.task_order_id IS NULL AND s.created_at<=now()-interval '30 minutes'
 UNION ALL
 SELECT 'cashier',2,s.id,s.order_number,s.branch_id,'تأخر تجهيز الطلب',
 'بلغ عمر الطلب 30 دقيقة ولم يؤكد الكاشير تسليمه للموصل',s.created_at
 FROM scope s WHERE s.task_order_id IS NOT NULL AND s.cashier_stage<>'handed_over'
 AND s.created_at<=now()-interval '30 minutes'
 UNION ALL
 SELECT 'delivery',3,s.id,s.order_number,s.branch_id,'تأخر تسليم الطلب',
 'بلغ عمر الطلب 30 دقيقة ولم يُسجل تسليمه',s.created_at
 FROM scope s WHERE s.cashier_stage='handed_over' AND s.phase IS DISTINCT FROM 'delivered'
 AND s.created_at<=now()-interval '30 minutes' AND s.delivered_at IS NULL
 UNION ALL
 SELECT 'addition',2,s.id,s.order_number,s.branch_id,'إضافة لم تُفوتر',
 'إضافة على الطلب تنتظر تأكيد فاتورة الكاشير ل30 دقيقة',a.created_at
 FROM scope s JOIN public.ff38_order_additions a ON a.order_id=s.id
 WHERE a.status='pending' AND a.created_at<=now()-interval '30 minutes'
 UNION ALL
 SELECT 'driver_offline',3,s.id,s.order_number,s.branch_id,'موصل غير متصل',
 'الموصل مرتبط بطلب نشط واتصاله منقطع لأكثر من 3 دقائق',
 COALESCE(p.last_seen_at,s.assigned_at)
 FROM scope s JOIN public.ff38_driver_presence p ON p.driver_id=s.driver_id
 WHERE s.task_order_id IS NOT NULL AND s.delivered_at IS NULL
 AND s.assigned_at<=now()-interval '5 minutes'
 AND (p.state='offline' OR p.last_seen_at IS NULL OR p.last_seen_at<=now()-interval '3 minutes')
 ),
 selected AS (
 SELECT kind,severity,order_id,order_number,branch_id,title,description,
 since_at,pg_catalog.floor(EXTRACT(EPOCH FROM(now()-since_at))/60)::integer AS age_minutes
 FROM alerts ORDER BY severity DESC,since_at ASC,order_number LIMIT 50
 )
 SELECT pg_catalog.jsonb_build_object(
 'items',COALESCE((SELECT pg_catalog.jsonb_agg(to_jsonb(x) ORDER BY x.severity DESC,x.since_at ASC) FROM selected x),'[]'::jsonb),
 'count',(SELECT count(*) FROM selected),
 'checked_at',now()
 ) INTO v_result;
 RETURN v_result;
 END $function$
;
CREATE OR REPLACE FUNCTION public.ff80_dashboard_metrics(p_branch uuid DEFAULT NULL::uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE r text; branches uuid[]; driver uuid; work_day date:=public.ff_business_date(now()); result jsonb;
BEGIN
 SELECT role_name,branch_ids,driver_id INTO r,branches,driver FROM ff_private.a08_dashboard_scope(p_branch);
 WITH scoped AS MATERIALIZED (SELECT * FROM ff_private.a08_order_rows(p_branch,r,branches,driver,work_day)),
 ready AS MATERIALIZED (SELECT * FROM ff_private.a08_ready_rows(p_branch,r,branches)),
 order_counts AS (SELECT branch_id,count(*) AS orders,count(*) FILTER(WHERE status='delivered') AS completed,count(*) FILTER(WHERE status NOT IN ('delivered','cancelled') AND created_at<=now()-interval '30 minutes') AS late FROM scoped GROUP BY branch_id),
 ready_counts AS (SELECT branch_id,count(*) AS ready_count FROM ready GROUP BY branch_id),
 activity AS (SELECT s.order_number,s.branch_id,b.name AS branch_name,s.status,s.updated_at FROM scoped s JOIN public.ff_branches b ON b.id=s.branch_id WHERE r IN ('manager','supervisor','customer_service','cashier','driver') ORDER BY s.updated_at DESC,s.order_id DESC LIMIT 5)
 SELECT jsonb_build_object('business_day',work_day,'role',r,'orders_today',(SELECT count(*) FROM scoped),
 'late_today',(SELECT count(*) FROM scoped WHERE status NOT IN ('delivered','cancelled') AND created_at<=now()-interval '30 minutes'),
 'completed_today',(SELECT count(*) FROM scoped WHERE status='delivered'),
 'available_drivers',CASE WHEN r IN ('manager','supervisor','customer_service') THEN (SELECT count(*) FROM ready) ELSE NULL END,
 'branch_status',coalesce((SELECT jsonb_agg(jsonb_build_object('branch_id',b.id,'branch_name',b.name,'active',b.active,'orders_today',coalesce(c.orders,0),'completed_today',coalesce(c.completed,0),'late_today',coalesce(c.late,0),'available_drivers',CASE WHEN r IN ('manager','supervisor','customer_service') THEN coalesce(rc.ready_count,0) ELSE NULL END) ORDER BY b.code,b.id)
 FROM public.ff_branches b LEFT JOIN order_counts c ON c.branch_id=b.id LEFT JOIN ready_counts rc ON rc.branch_id=b.id
 WHERE (p_branch IS NULL OR b.id=p_branch) AND (r='manager' OR b.id=ANY(branches)) AND (r IN ('manager','supervisor','customer_service','cashier','driver'))),'[]'::jsonb),
 'recent_activity',coalesce((SELECT jsonb_agg(to_jsonb(a) ORDER BY a.updated_at DESC,a.order_number DESC) FROM activity a),'[]'::jsonb))
 INTO result;
 -- Extend only the existing authorized manager read; retain the original A08 response for other roles.
 IF r='manager' AND ff_private.ff360_manager_context(p_branch) THEN
  BEGIN
  result:=result||jsonb_build_object('ff360_center',ff_private.ff360_center_envelope(p_branch,result));
  EXCEPTION WHEN OTHERS THEN
   -- A failure of the new center cannot interrupt the existing A08 dashboard.
   result:=result||jsonb_build_object('ff360_center',null);
  END;
 END IF;
 RETURN result;
END $function$
;
CREATE OR REPLACE FUNCTION ff_private.push_late_orders()
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare r record;v_count integer:=0;v_key text;
begin
 for r in
  select o.id,t.driver_id,t.cashier_stage,t.phase
  from public.ff_orders o
  join public.ff38_delivery_tasks t on t.order_id=o.id
  where o.order_type='delivery'
    and o.status not in ('cancelled','canceled','delivered')
    and t.phase <> 'delivered'
    and o.created_at between now()-interval '24 hours' and now()-interval '30 minutes'
  order by o.created_at asc limit 200
 loop
  v_key:='late:'||r.id||':'||(floor(extract(epoch from now())/900))::bigint;
  if r.cashier_stage <> 'handed_over' then
    v_count:=v_count+ff_private.push_enqueue(r.id,'late',v_key,array['cashier','manager']);
  elsif r.cashier_stage='handed_over' then
    v_count:=v_count+ff_private.push_enqueue(r.id,'late',v_key,array['manager','customer_service']);
  end if;
 end loop;
 return v_count;
end;
$function$
;
DO $qa$
DECLARE def text;
BEGIN
 SELECT pg_get_functiondef('public.ff40_operations_alerts(uuid)'::regprocedure) INTO def;
 IF def LIKE '%interval ''25 minutes''%' OR def LIKE '%interval ''40 minutes''%' OR def LIKE '%interval ''15 minutes''%' OR def NOT LIKE '%s.created_at<=now()-interval ''30 minutes''%' THEN RAISE EXCEPTION 'old deadline remains';END IF;
 IF (now()-interval '29 minutes 59 seconds')<=now()-interval '30 minutes' OR NOT ((now()-interval '30 minutes')<=now()-interval '30 minutes') THEN RAISE EXCEPTION 'deadline boundary';END IF;
 IF NOT has_function_privilege('authenticated','public.ff40_operations_alerts(uuid)','EXECUTE') THEN RAISE EXCEPTION 'existing access changed';END IF;
END $qa$;
COMMIT;