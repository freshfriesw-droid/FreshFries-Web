-- F6 D17/D24: exclude checked-out drivers at selection and deadline calculation.
BEGIN;
SET LOCAL lock_timeout='5s';
DO $guard$
BEGIN
 IF md5(pg_get_functiondef('public.ff38__offer_next(uuid,uuid)'::regprocedure))<>'57747ae3106b3c6a3b773eb2345e5e72' OR md5(pg_get_functiondef('public.ff60_offer_deadline()'::regprocedure))<>'9ee8f7fe9e3a102e29aef159e3f22ef1' THEN RAISE EXCEPTION 'Dispatch baseline changed';END IF;
END $guard$;
CREATE OR REPLACE FUNCTION public.ff38__offer_next(p_order uuid, p_driver uuid DEFAULT NULL::uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
    DECLARE v_order public.ff_orders%ROWTYPE; v_driver uuid; v_offer uuid; v_count int; v_eligible int; v_idle int; v_last timestamptz; v_used int; v_waiting int;
    BEGIN
     PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtext('ff38-o-' || p_order::text));
      SELECT * INTO v_order FROM public.ff_orders WHERE id=p_order FOR UPDATE;
       IF NOT FOUND OR v_order.order_type <> 'delivery' OR v_order.status IN ('delivered','cancelled','reservation_completed') THEN
        RETURN jsonb_build_object('state','not_dispatchable');
         END IF;
          -- Serialize all new offers/assignments in this branch across concurrent requests.
           PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtext('ff38-branch-rr-' || v_order.branch_id::text));
            IF EXISTS (SELECT 1 FROM public.ff38_delivery_tasks WHERE order_id=p_order) THEN
             RETURN jsonb_build_object('state','already_assigned');
              END IF;
               UPDATE public.ff38_dispatch_offers SET status='expired',responded_at=now()
                WHERE order_id=p_order AND status='offered' AND expires_at<=now();
                 IF EXISTS(SELECT 1 FROM public.ff38_dispatch_offers WHERE order_id=p_order AND status='offered') THEN
                  RETURN jsonb_build_object('state','pending');
                   END IF;
                    -- Eligible drivers are active, on shift, connected and belong to the SAME branch.
                     -- When all eligible drivers already carry open deliveries, assign directly in
                      -- round-robin order. This bypasses the acceptance timer and queue limits.
                       SELECT count(*), count(*) FILTER (WHERE NOT EXISTS (
                        SELECT 1 FROM public.ff38_delivery_tasks t
                         WHERE t.driver_id=d.id AND t.delivered_at IS NULL))
                          INTO v_eligible,v_idle
                           FROM public.ff_drivers d JOIN public.ff38_driver_presence p ON p.driver_id=d.id
                            WHERE d.branch_id=v_order.branch_id AND d.active=true
 AND (p_driver IS NOT NULL OR NOT EXISTS(SELECT 1 FROM ff_private.automatic_dispatch_exclusions pin WHERE pin.branch_id=v_order.branch_id AND pin.driver_id=d.id))
                             AND p.state IN ('ready','busy') AND p.checked_in_at IS NOT NULL AND p.checked_out_at IS NULL
                              AND p.last_seen_at>now()-interval '90 seconds'
                               AND (p_driver IS NULL OR d.id=p_driver);

                                IF v_eligible>0 AND v_idle=0 THEN
                                 -- Branch allocation lock already held from the beginning of dispatch.
                                  SELECT d.id INTO v_driver
                                   FROM public.ff_drivers d
                                    JOIN public.ff38_driver_presence p ON p.driver_id=d.id
                                     CROSS JOIN LATERAL (
                                       SELECT count(*)::int AS active_count,
                                         count(*) FILTER (WHERE pg_catalog.lower(pg_catalog.btrim(o.area_snapshot)) = pg_catalog.lower(pg_catalog.btrim(v_order.area_snapshot)))::int AS same_area,
                                           count(*) FILTER (WHERE t.phase IN ('on_way','arrived'))::int AS onway
                                             FROM public.ff38_delivery_tasks t JOIN public.ff_orders o ON o.id=t.order_id
                                               WHERE t.driver_id=d.id AND t.delivered_at IS NULL
                                                ) a
                                                 CROSS JOIN LATERAL (
                                                   SELECT count(*)::int AS waiting_count FROM public.ff38_dispatch_offers f
                                                     WHERE f.driver_id=d.id AND f.status='offered' AND f.expires_at>now()
                                                      ) w
                                                       WHERE d.branch_id=v_order.branch_id AND d.active=true
 AND (p_driver IS NOT NULL OR NOT EXISTS(SELECT 1 FROM ff_private.automatic_dispatch_exclusions pin WHERE pin.branch_id=v_order.branch_id AND pin.driver_id=d.id))
                                                         AND p.state IN ('ready','busy') AND p.checked_in_at IS NOT NULL AND p.checked_out_at IS NULL
                                                           AND p.last_seen_at>now()-interval '90 seconds'
                                                             AND (p_driver IS NULL OR d.id=p_driver)
                                                               AND a.active_count>0
                                                                 AND a.active_count+w.waiting_count<5
                                                                   AND w.waiting_count=0
                                                                     AND (a.active_count<2 OR a.same_area>0)
 AND NOT EXISTS(SELECT 1 FROM public.ff38_dispatch_offers old
 WHERE old.order_id=p_order AND old.driver_id=d.id AND old.status IN ('rejected','expired'))
                                                                      ORDER BY
                                                                        CASE WHEN public.ff52_is_route_priority(d.id,v_order.branch_id,v_order.area_snapshot) THEN 0 ELSE 1 END ASC,
                                                                          CASE WHEN a.same_area>0 THEN 0 ELSE 1 END ASC,
                                                                            CASE WHEN a.onway>0 THEN 0 ELSE 1 END ASC,
                                                                              a.active_count ASC,
                                                                                (SELECT max(t.assigned_at) FROM public.ff38_delivery_tasks t WHERE t.driver_id=d.id) ASC NULLS FIRST,
                                                                                  d.sort_order ASC,d.id ASC
                                                                                   LIMIT 1;
                                                                                    IF v_driver IS NOT NULL THEN
                                                                                      -- Lock driver presence and re-evaluate capacity after concurrent acceptances.
                                                                                        PERFORM 1 FROM public.ff38_driver_presence WHERE driver_id=v_driver AND state IN ('ready','busy') AND checked_in_at IS NOT NULL AND checked_out_at IS NULL AND last_seen_at>clock_timestamp()-interval '90 seconds' FOR UPDATE;
 IF NOT FOUND THEN RETURN jsonb_build_object('state','queued','reason','driver_no_longer_available'); END IF;
                                                                                          SELECT count(*) INTO v_used FROM public.ff38_delivery_tasks
                                                                                             WHERE driver_id=v_driver AND delivered_at IS NULL;
                                                                                               SELECT count(*) INTO v_waiting FROM public.ff38_dispatch_offers
                                                                                                  WHERE driver_id=v_driver AND status='offered' AND expires_at>now();
                                                                                                    IF v_used+v_waiting>=5 THEN
                                                                                                       RETURN jsonb_build_object('state','queued','reason','driver_at_capacity');
                                                                                                         END IF;
                                                                                                          INSERT INTO public.ff38_delivery_tasks(order_id,driver_id) VALUES(p_order,v_driver);
                                                                                                           UPDATE public.ff_orders SET driver_id=v_driver,status='sent',sent_at=coalesce(sent_at,now()),updated_at=now() WHERE id=p_order;
                                                                                                            UPDATE public.ff38_driver_presence SET state='busy',updated_at=now() WHERE driver_id=v_driver;
                                                                                                             INSERT INTO public.ff_audit_log(actor_id,action,entity_type,entity_id,branch_id,details)
 VALUES(auth.uid(),'step10_dispatch_evidence','dispatch_report_evidence',p_order::text,v_order.branch_id,
 jsonb_build_object('mode',CASE WHEN p_driver IS NULL THEN 'automatic' ELSE 'manual' END,'kind','cumulative','driver_id',v_driver,'special',EXISTS(SELECT 1 FROM ff_private.special_courier_capacity c WHERE c.driver_id=v_driver)));
 RETURN jsonb_build_object('state','assigned_cumulative','driver_id',v_driver,'order_id',p_order);
                                                                                                              END IF;
                                                                                                               -- The whole branch is busy and no safe cumulative candidate is available.
                                                                                                                RETURN jsonb_build_object('state','queued','reason','capacity_or_area');
                                                                                                                 END IF;

                                                                                                                  -- Normal offers: 10 minutes for acceptance. Prefer idle drivers.
                                                                                                                   SELECT d.id INTO v_driver
                                                                                                                    FROM public.ff_drivers d
                                                                                                                     JOIN public.ff38_driver_presence p ON p.driver_id=d.id
                                                                                                                      CROSS JOIN LATERAL (
                                                                                                                       SELECT count(*)::int AS active_count,
                                                                                                                        count(*) FILTER (WHERE pg_catalog.lower(pg_catalog.btrim(o.area_snapshot)) = pg_catalog.lower(pg_catalog.btrim(v_order.area_snapshot)))::int AS same_area,
                                                                                                                         count(*) FILTER (WHERE t.phase IN ('on_way','arrived'))::int AS onway
                                                                                                                          FROM public.ff38_delivery_tasks t JOIN public.ff_orders o ON o.id=t.order_id
                                                                                                                           WHERE t.driver_id=d.id AND t.delivered_at IS NULL
                                                                                                                            ) a
                                                                                                                             CROSS JOIN LATERAL (
                                                                                                                              SELECT count(*)::int AS waiting_count FROM public.ff38_dispatch_offers f
                                                                                                                               WHERE f.driver_id=d.id AND f.status='offered' AND f.expires_at>now()
                                                                                                                                ) w
                                                                                                                                 WHERE d.branch_id=v_order.branch_id AND d.active=true
 AND (p_driver IS NOT NULL OR NOT EXISTS(SELECT 1 FROM ff_private.automatic_dispatch_exclusions pin WHERE pin.branch_id=v_order.branch_id AND pin.driver_id=d.id))
                                                                                                                                  AND p.state IN ('ready','busy') AND p.checked_in_at IS NOT NULL AND p.checked_out_at IS NULL
                                                                                                                                   AND p.last_seen_at>now()-interval '90 seconds'
                                                                                                                                    AND a.active_count+w.waiting_count<5
                                                                                                                                     AND (a.active_count+w.waiting_count<2 OR a.same_area>0)
                                                                                                                                      AND (p_driver IS NULL OR d.id=p_driver)
                                                                                                                                       AND NOT EXISTS(SELECT 1 FROM public.ff38_dispatch_offers y WHERE y.driver_id=d.id AND y.status='offered' AND y.expires_at>now())
                                                                                                                                        AND NOT EXISTS(SELECT 1 FROM public.ff38_dispatch_offers old
                                                                                                                                         WHERE old.order_id=p_order AND old.driver_id=d.id AND old.status IN ('rejected','expired'))
                                                                                                                                          ORDER BY
                                                                                                                                           CASE WHEN a.active_count+w.waiting_count=0 THEN 0 ELSE 1 END ASC,
                                                                                                                                            CASE WHEN public.ff52_is_route_priority(d.id,v_order.branch_id,v_order.area_snapshot) THEN 0 ELSE 1 END ASC,
                                                                                                                                             CASE WHEN a.same_area>0 THEN 0 ELSE 1 END ASC,
                                                                                                                                              CASE WHEN a.onway>0 THEN 0 ELSE 1 END ASC,
                                                                                                                                               a.active_count+w.waiting_count ASC,
                                                                                                                                                (SELECT max(offered_at) FROM public.ff38_dispatch_offers h WHERE h.driver_id=d.id) ASC NULLS FIRST,
                                                                                                                                                 d.sort_order ASC,d.id ASC
                                                                                                                                                  LIMIT 1;
                                                                                                                                                   IF v_driver IS NULL THEN RETURN jsonb_build_object('state','queued','reason','no_eligible_driver'); END IF;
                                                                                                                                                    PERFORM 1 FROM public.ff38_driver_presence WHERE driver_id=v_driver AND state IN ('ready','busy') AND checked_in_at IS NOT NULL AND checked_out_at IS NULL AND last_seen_at>clock_timestamp()-interval '90 seconds' FOR UPDATE;
 IF NOT FOUND THEN RETURN jsonb_build_object('state','queued','reason','driver_no_longer_available'); END IF;
                                                                                                                                                     SELECT count(*) INTO v_used FROM public.ff38_delivery_tasks WHERE driver_id=v_driver AND delivered_at IS NULL;
                                                                                                                                                      SELECT count(*) INTO v_waiting FROM public.ff38_dispatch_offers
                                                                                                                                                        WHERE driver_id=v_driver AND status='offered' AND expires_at>now();
                                                                                                                                                         IF v_used+v_waiting>=5 THEN RETURN jsonb_build_object('state','queued','reason','driver_at_capacity'); END IF;
                                                                                                                                                          INSERT INTO public.ff38_dispatch_offers(order_id,driver_id,expires_at,created_by)
                                                                                                                                                           VALUES(p_order,v_driver,now()+interval '10 minutes',auth.uid()) RETURNING id INTO v_offer;
                                                                                                                                                            INSERT INTO public.ff_audit_log(actor_id,action,entity_type,entity_id,branch_id,details)
 VALUES(auth.uid(),'step10_dispatch_evidence','dispatch_report_evidence',p_order::text,v_order.branch_id,
 jsonb_build_object('mode',CASE WHEN p_driver IS NULL THEN 'automatic' ELSE 'manual' END,'kind','offer','offer_id',v_offer,'driver_id',v_driver,'special',EXISTS(SELECT 1 FROM ff_private.special_courier_capacity c WHERE c.driver_id=v_driver)));
 RETURN jsonb_build_object('state','offered','offer_id',v_offer,'driver_id',v_driver);

                                                                                                                                                             END $function$;
CREATE OR REPLACE FUNCTION public.ff60_offer_deadline()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_branch uuid;
  v_has_backup boolean := false;
  v_fast integer := 180;
  v_slow integer := 600;
begin
  if new.status <> 'offered' then return new; end if;
  select branch_id into v_branch from public.ff_orders where id=new.order_id;
  if v_branch is null then raise exception 'تعذر تحديد فرع عرض التوصيل'; end if;
  select exists (
    select 1 from public.ff_drivers d
    join public.ff38_driver_presence p on p.driver_id=d.id
    where d.branch_id=v_branch and d.id<>new.driver_id and d.active
      and p.state='ready' and p.checked_in_at is not null and p.checked_out_at is null
      and p.last_seen_at>now()-interval '90 seconds'
      and not exists(select 1 from ff_private.automatic_dispatch_exclusions e
                     where e.branch_id=v_branch and e.driver_id=d.id)
      and not exists(select 1 from public.ff38_delivery_tasks t
                     where t.driver_id=d.id and t.delivered_at is null)
      and not exists(select 1 from public.ff38_dispatch_offers f
                     where f.driver_id=d.id and f.status='offered' and f.expires_at>now())
      and not exists(select 1 from public.ff38_dispatch_offers prior
                     where prior.order_id=new.order_id and prior.driver_id=d.id
                       and prior.status in ('rejected','expired'))
  ) into v_has_backup;
  select fast_seconds,slow_seconds into v_fast,v_slow
    from public.ff60_offer_policy where singleton=1;
  new.expires_at:=coalesce(new.offered_at,now())+
    pg_catalog.make_interval(secs=>case when v_has_backup then coalesce(v_fast,180) else coalesce(v_slow,600) end);
  return new;
end $function$;
DO $verify$
BEGIN
 IF (SELECT proacl::text FROM pg_proc WHERE oid='public.ff38__offer_next(uuid,uuid)'::regprocedure)<>'{postgres=X/postgres,service_role=X/postgres}' OR (SELECT proacl::text FROM pg_proc WHERE oid='public.ff60_offer_deadline()'::regprocedure)<>'{postgres=X/postgres,service_role=X/postgres}' THEN RAISE EXCEPTION 'Dispatch grants changed';END IF;
END $verify$;
COMMIT;
