BEGIN;
-- F6/F12 D125: preserve existing read contracts, policies and ACLs.
DO $guard$ BEGIN
 IF md5(pg_get_functiondef('public.ff40_operations_alerts(uuid)'::regprocedure))<>'7ad53c0e984781f553db86998f86d65c'
 OR md5(pg_get_functiondef('public.ff_luxe_dispatch_preview(uuid,text)'::regprocedure))<>'06c648057638b09516b99f59bfd794df'
 OR md5(pg_get_functiondef('public.ff_step12_session_valid()'::regprocedure))<>'ea261f02b342e146cb03a623fdb38f79'
 THEN RAISE EXCEPTION 'read/session baseline changed'; END IF;
END $guard$;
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
 IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION 'جلسة غير صالحة' USING ERRCODE='42501'; END IF;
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
CREATE OR REPLACE FUNCTION public.ff_luxe_dispatch_preview(p_branch uuid, p_area text DEFAULT ''::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_role text;v_candidate record;v_eligible integer;
BEGIN
 IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION 'جلسة غير صالحة' USING ERRCODE='42501'; END IF;
 SELECT role INTO v_role FROM public.ff_profiles WHERE user_id=auth.uid() AND active=true;
 IF v_role IS NULL OR v_role NOT IN ('manager','customer_service') THEN RAISE EXCEPTION 'غير مصرح' USING ERRCODE='42501'; END IF;
 IF NOT EXISTS(SELECT 1 FROM public.ff_branches WHERE id=p_branch AND active=true) THEN RETURN jsonb_build_object('state','invalid_branch'); END IF;
 SELECT count(*) INTO v_eligible FROM public.ff_drivers d JOIN public.ff38_driver_presence p ON p.driver_id=d.id WHERE d.branch_id=p_branch AND d.active AND p.state IN ('ready','busy') AND p.checked_in_at IS NOT NULL AND p.checked_out_at IS NULL AND p.last_seen_at>now()-interval '90 seconds' AND NOT EXISTS(SELECT 1 FROM ff_private.automatic_dispatch_exclusions pin WHERE pin.branch_id=p_branch AND pin.driver_id=d.id);
 SELECT d.id,d.name,a.active_count+w.waiting_count AS active_count,a.same_area
 INTO v_candidate FROM public.ff_drivers d
 JOIN public.ff38_driver_presence p ON p.driver_id=d.id
 CROSS JOIN LATERAL (SELECT count(*)::int active_count,count(*) FILTER (WHERE lower(btrim(o.area_snapshot))=lower(btrim(coalesce(p_area,''))))::int same_area FROM public.ff38_delivery_tasks t JOIN public.ff_orders o ON o.id=t.order_id WHERE t.driver_id=d.id AND t.delivered_at IS NULL AND o.status<>'cancelled') a
 CROSS JOIN LATERAL (SELECT count(*)::int waiting_count FROM public.ff38_dispatch_offers f WHERE f.driver_id=d.id AND f.status='offered' AND f.expires_at>now()) w
 WHERE d.branch_id=p_branch AND d.active AND p.state IN ('ready','busy') AND p.checked_in_at IS NOT NULL AND p.checked_out_at IS NULL AND p.last_seen_at>now()-interval '90 seconds'
 AND NOT EXISTS(SELECT 1 FROM ff_private.automatic_dispatch_exclusions pin WHERE pin.branch_id=p_branch AND pin.driver_id=d.id)
 AND a.active_count+w.waiting_count<5
 AND (a.active_count+w.waiting_count<2 OR a.same_area>0)
 AND w.waiting_count=0
 ORDER BY CASE WHEN a.active_count+w.waiting_count=0 THEN 0 ELSE 1 END,
 CASE WHEN public.ff52_is_route_priority(d.id,p_branch,coalesce(p_area,'')) THEN 0 ELSE 1 END,
 CASE WHEN a.same_area>0 THEN 0 ELSE 1 END,a.active_count+w.waiting_count,
 (SELECT max(offered_at) FROM public.ff38_dispatch_offers h WHERE h.driver_id=d.id) ASC NULLS FIRST,d.sort_order,d.id
 LIMIT 1;
 IF v_candidate.id IS NULL THEN RETURN jsonb_build_object('state','waiting','eligible',v_eligible); END IF;
 RETURN jsonb_build_object('state','candidate','driver_id',v_candidate.id,'driver_name',v_candidate.name,'active_count',v_candidate.active_count,'notice','توقع لحظي غير نهائي؛ يتغير عند اعتماد الطلب أو قبوله');
END;$function$
;

COMMIT;
