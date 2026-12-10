-- Disposable PostgreSQL only; reuse exact auth, branch, driver and desk fixtures.
DO $$ BEGIN IF current_database()<>'ff360_atomic_qa' THEN RAISE EXCEPTION 'disposable database only'; END IF; END $$;
ALTER TABLE public.ff41_cases ADD COLUMN IF NOT EXISTS status text DEFAULT 'open';
CREATE TABLE public.ff39_messages(id uuid PRIMARY KEY DEFAULT gen_random_uuid(),sender_id uuid NOT NULL,title text NOT NULL,body text NOT NULL,target_role text NOT NULL DEFAULT 'all',target_branch uuid,requires_ack boolean NOT NULL DEFAULT false,created_at timestamptz NOT NULL DEFAULT now(),priority text NOT NULL DEFAULT 'information',internal_route text,archived_at timestamptz,cancelled_at timestamptz);
CREATE TABLE public.ff39_message_recipients(message_id uuid NOT NULL,user_id uuid NOT NULL,read_at timestamptz,acknowledged_at timestamptz,PRIMARY KEY(message_id,user_id));
CREATE TABLE public.ff_a11_message_audit(actor_id uuid,event text,message_id uuid,detail jsonb);
CREATE TABLE public.ff_a11_message_grants(user_id uuid,target_role text,branch_id uuid,max_priority text,revoked_at timestamptz,expires_at timestamptz);
CREATE TABLE public.ff_case_alert_receipts(case_id uuid NOT NULL,user_id uuid NOT NULL,seen_at timestamptz NOT NULL DEFAULT now(),PRIMARY KEY(case_id,user_id));
CREATE TABLE public.ff48_client_diagnostics(id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,user_id uuid NOT NULL,role text NOT NULL,event_code text NOT NULL,action_key text NOT NULL,client_version text NOT NULL,occurred_at timestamptz NOT NULL DEFAULT now());
CREATE TABLE public.ff48_release_manifest(release_key text PRIMARY KEY,database_version text NOT NULL,channel text DEFAULT 'staging',installed_at timestamptz DEFAULT now());
CREATE OR REPLACE FUNCTION ff_private.a11_priority(p text)
 RETURNS integer
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO ''
AS $function$ SELECT CASE p WHEN 'information' THEN 1 WHEN 'operational' THEN 2 WHEN 'urgent' THEN 3 ELSE 0 END $function$
;

CREATE OR REPLACE FUNCTION ff_private.a10_branch_visible(p_role text, p_branch uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE
 SET search_path TO ''
AS $function$
 SELECT p_role='manager' OR (p_branch IS NOT NULL AND (
 EXISTS(SELECT FROM public.ff_user_branches u WHERE u.user_id=auth.uid() AND u.branch_id=p_branch)
 OR ((p_role='customer_service' OR (p_role='supervisor' AND NOT EXISTS(SELECT FROM public.ff_user_branches u WHERE u.user_id=auth.uid()))) AND EXISTS(SELECT FROM public.ff_branches b WHERE b.id=p_branch AND b.active))
 OR (p_role='driver' AND EXISTS(SELECT FROM public.ff38_driver_links l JOIN public.ff_drivers d ON d.id=l.driver_id WHERE l.user_id=auth.uid() AND d.active AND d.branch_id=p_branch))
 ))
$function$
;

CREATE OR REPLACE FUNCTION ff_private.a10_cashier_order_visible(p_order uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE
 SET search_path TO ''
AS $function$
 SELECT EXISTS(SELECT FROM public.ff_orders o JOIN public.ff_profiles p ON p.user_id=auth.uid() AND p.active AND p.role='cashier' JOIN public.ff_user_branches u ON u.user_id=p.user_id AND u.branch_id=o.branch_id LEFT JOIN public.ff_luxe_cashier_order_desks od ON od.order_id=o.id LEFT JOIN public.ff_luxe_cashier_staff_desks sd ON sd.user_id=p.user_id WHERE o.id=p_order AND o.order_type='delivery' AND (sd.user_id IS NULL OR od.order_id IS NULL OR sd.desk_code=od.desk_code))
$function$
;

CREATE OR REPLACE FUNCTION ff_private.a10_case_visible(p_role text, p_kind text, p_creator uuid, p_branch uuid, p_order uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE
 SET search_path TO ''
AS $function$
 SELECT p_role='manager' OR (p_kind='staff_grievance' AND p_creator=auth.uid()) OR (p_kind='customer_complaint' AND p_role IN ('customer_service','supervisor','cashier') AND ff_private.a10_branch_visible(p_role,p_branch) AND (p_role<>'cashier' OR p_order IS NULL OR ff_private.a10_cashier_order_visible(p_order)))
$function$
;

CREATE OR REPLACE FUNCTION ff_private.a11_message_audience(p_role text, p_branch uuid, p_people uuid[])
 RETURNS TABLE(user_id uuid, display_name text, role text)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
 SELECT p.user_id,p.display_name,p.role FROM public.ff_profiles p
 WHERE p.active AND p.user_id<>auth.uid() AND (p_role='all' OR p.role=p_role)
 AND (p_people IS NULL OR p.user_id=ANY(p_people))
 AND (p.role<>'assembly' OR EXISTS(SELECT FROM public.ff_v9_assembly_access a JOIN public.ff_branches b ON b.id=a.branch_id AND b.active WHERE a.user_id=p.user_id AND a.enabled AND (p_branch IS NULL OR a.branch_id=p_branch)))
 AND (p.role<>'driver' OR EXISTS(SELECT FROM public.ff38_driver_links l JOIN public.ff_drivers d ON d.id=l.driver_id JOIN public.ff_branches b ON b.id=d.branch_id AND b.active WHERE l.user_id=p.user_id AND d.active AND (p_branch IS NULL OR d.branch_id=p_branch)))
 AND (p_branch IS NULL OR p.role IN ('assembly','driver','manager','customer_service') OR EXISTS(SELECT FROM public.ff_user_branches u WHERE u.user_id=p.user_id AND u.branch_id=p_branch))
 ORDER BY p.user_id LIMIT 501
$function$
;

CREATE OR REPLACE FUNCTION ff_private.a11_message_allowed(p_role text, p_branch uuid, p_priority text)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
 SELECT EXISTS(SELECT FROM public.ff_profiles p WHERE p.user_id=auth.uid() AND p.active)
 AND p_role IN ('all','manager','customer_service','cashier','driver','supervisor','assembly','burger_kitchen')
 AND ff_private.a11_priority(p_priority)>0
 AND (p_branch IS NULL OR EXISTS(SELECT FROM public.ff_branches b WHERE b.id=p_branch AND b.active))
 AND (public.ff_is_manager() OR EXISTS(SELECT FROM public.ff_a11_message_grants g
 WHERE g.user_id=auth.uid() AND g.revoked_at IS NULL AND g.expires_at>now()
 AND (g.target_role='all' OR g.target_role=p_role)
 AND (g.branch_id IS NULL OR g.branch_id=p_branch)
 AND ff_private.a11_priority(g.max_priority)>=ff_private.a11_priority(p_priority)))
$function$
;

CREATE OR REPLACE FUNCTION public.ff_a11_message_send(p_title text, p_body text, p_role text, p_branch uuid, p_priority text, p_people uuid[], p_expected uuid[], p_ack boolean DEFAULT false, p_route text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_uid uuid:=auth.uid();v_ids uuid[];v_n integer;v_msg uuid;
BEGIN
 IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION 'جلسة غير صالحة' USING ERRCODE='42501';END IF;
 PERFORM pg_advisory_xact_lock(hashtext('ff39-send-'||coalesce(v_uid::text,'')));
 IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION 'جلسة غير صالحة' USING ERRCODE='42501';END IF;

 IF ff_private.a11_message_allowed(p_role,p_branch,p_priority) IS DISTINCT FROM true THEN
  INSERT INTO public.ff_a11_message_audit(actor_id,event,detail) VALUES(v_uid,'denied_send',jsonb_build_object('role',p_role,'branch',p_branch,'priority',p_priority));
  RETURN jsonb_build_object('ok',false,'error','غير مخول للإرسال');
 END IF;
 IF char_length(btrim(coalesce(p_title,''))) NOT BETWEEN 2 AND 120 OR char_length(btrim(coalesce(p_body,''))) NOT BETWEEN 1 AND 2000 OR (p_route IS NOT NULL AND p_route NOT IN ('home','messages','attendance','orders','driver','cashier','burger','assembly')) THEN
 RETURN jsonb_build_object('ok',false,'error','عنوان أو محتوى أو رابط غير صالح');END IF;
 IF (SELECT count(*) FROM public.ff39_messages WHERE sender_id=v_uid AND created_at>now()-interval '1 hour')>=30 THEN RETURN jsonb_build_object('ok',false,'error','تم بلوغ حد الإرسال خلال ساعة');END IF;
 SELECT array_agg(x.user_id ORDER BY x.user_id),count(*) INTO v_ids,v_n FROM ff_private.a11_message_audience(p_role,p_branch,p_people) x;
 IF v_n NOT BETWEEN 1 AND 500 OR (p_people IS NOT NULL AND v_n<>(SELECT count(DISTINCT u) FROM unnest(p_people) u)) OR v_ids IS DISTINCT FROM (SELECT array_agg(DISTINCT u ORDER BY u) FROM unnest(p_expected) u) THEN
 RETURN jsonb_build_object('ok',false,'error','تغير الجمهور؛ أعد المعاينة');END IF;
 INSERT INTO public.ff39_messages(sender_id,title,body,target_role,target_branch,requires_ack,priority,internal_route)
 VALUES(v_uid,btrim(p_title),btrim(p_body),p_role,p_branch,coalesce(p_ack,false),p_priority,p_route) RETURNING id INTO v_msg;
 INSERT INTO public.ff39_message_recipients(message_id,user_id) SELECT v_msg,unnest(v_ids);
 INSERT INTO public.ff_a11_message_audit(actor_id,event,message_id,detail) VALUES(v_uid,'sent',v_msg,jsonb_build_object('recipients',v_n,'role',p_role,'branch',p_branch,'priority',p_priority));
 RETURN jsonb_build_object('ok',true,'sent',true,'message_id',v_msg,'recipients',v_n);
END $function$
;
CREATE OR REPLACE FUNCTION public.ff_case_alert_read(p_case uuid)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_role text;
BEGIN
 SELECT role INTO v_role FROM public.ff_profiles WHERE user_id=auth.uid() AND active;
 IF v_role IS NULL OR v_role NOT IN ('manager','supervisor','customer_service') OR NOT EXISTS (
 SELECT 1 FROM public.ff41_cases c WHERE c.id=p_case AND c.kind='customer_complaint'
 AND c.order_id IS NOT NULL
 AND ff_private.a10_case_visible(v_role,c.kind,c.created_by,c.branch_id,c.order_id)
 ) THEN RAISE EXCEPTION 'البلاغ غير متاح لحسابك' USING ERRCODE='42501';END IF;
 INSERT INTO public.ff_case_alert_receipts(case_id,user_id)
 VALUES(p_case,auth.uid()) ON CONFLICT(case_id,user_id) DO NOTHING;
 RETURN true;
END $function$
;

CREATE OR REPLACE FUNCTION public.ff_case_alerts(p_limit integer DEFAULT 50)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_role text; v_count integer;
BEGIN
 SELECT role INTO v_role FROM public.ff_profiles WHERE user_id=auth.uid() AND active;
 IF v_role IS NULL OR v_role NOT IN ('manager','supervisor','customer_service') THEN
 RAISE EXCEPTION 'لا توجد صلاحية الاطلاع على إشعارات الشكاوى' USING ERRCODE='42501';
 END IF;
 SELECT count(*) INTO v_count FROM public.ff41_cases c
 WHERE c.kind='customer_complaint' AND c.order_id IS NOT NULL
 AND c.status IN ('open','in_review')
 AND ff_private.a10_case_visible(v_role,c.kind,c.created_by,c.branch_id,c.order_id)
 AND NOT EXISTS(SELECT 1 FROM public.ff_case_alert_receipts r WHERE r.case_id=c.id AND r.user_id=auth.uid());
 RETURN jsonb_build_object('unread_count',v_count,'items',coalesce((
 SELECT jsonb_agg(to_jsonb(t) ORDER BY t.created_at DESC) FROM
 (SELECT c.id,c.subject,c.priority,c.status,c.created_at,c.branch_id,c.order_id,o.order_number,
 b.name as branch_name, (r.seen_at IS NOT NULL) as seen
 FROM public.ff41_cases c LEFT JOIN public.ff_orders o ON o.id=c.order_id
 LEFT JOIN public.ff_branches b ON b.id=c.branch_id
 LEFT JOIN public.ff_case_alert_receipts r ON r.case_id=c.id AND r.user_id=auth.uid()
 WHERE c.kind='customer_complaint' AND c.order_id IS NOT NULL
 AND ff_private.a10_case_visible(v_role,c.kind,c.created_by,c.branch_id,c.order_id)
 ORDER BY c.created_at DESC LIMIT least(greatest(coalesce(p_limit,50),1),100)) t
 ),'[]'::jsonb));
END $function$
;

CREATE OR REPLACE FUNCTION public.ff39_admin_send(p_title text, p_body text, p_role text DEFAULT 'all'::text, p_branch uuid DEFAULT NULL::uuid, p_requires_ack boolean DEFAULT false)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE ids uuid[];r jsonb;
BEGIN
 IF NOT coalesce(public.ff_is_manager(),false) THEN RAISE EXCEPTION 'MANAGER_ONLY' USING ERRCODE='42501';END IF;
 SELECT array_agg(user_id ORDER BY user_id) INTO ids FROM ff_private.a11_message_audience(p_role,p_branch,NULL);
 r:=public.ff_a11_message_send(p_title,p_body,p_role,p_branch,'information',NULL,ids,p_requires_ack,NULL);
 IF r->>'ok' IS DISTINCT FROM 'true' THEN RAISE EXCEPTION '%',r->>'error';END IF;RETURN r;
END $function$
;

CREATE OR REPLACE FUNCTION public.ff39_admin_sent(p_limit integer DEFAULT 30)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
                                                                                                                                                                                                                                                              DECLARE v_out jsonb;
                                                                                                                                                                                                                                                              BEGIN
                                                                                                                                                                                                                                                               IF auth.uid() IS NULL OR NOT EXISTS (
                                                                                                                                                                                                                                                                 SELECT 1 FROM public.ff_profiles WHERE user_id=auth.uid() AND active=true AND role='manager'
                                                                                                                                                                                                                                                                  ) THEN RAISE EXCEPTION 'عرض سجل الإرسال للمدير فقط' USING ERRCODE='42501'; END IF;
                                                                                                                                                                                                                                                                   IF p_limit IS NULL OR p_limit<1 OR p_limit>100 THEN RAISE EXCEPTION 'عدد غير صالح'; END IF;
                                                                                                                                                                                                                                                                    SELECT COALESCE(pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
                                                                                                                                                                                                                                                                      'id',x.id,'title',x.title,'role',x.target_role,'branch_id',x.target_branch,
                                                                                                                                                                                                                                                                        'requires_ack',x.requires_ack,'created_at',x.created_at,'sender',x.sender,
                                                                                                                                                                                                                                                                          'recipients',x.recipients,'read_count',x.read_count,'ack_count',x.ack_count
                                                                                                                                                                                                                                                                           ) ORDER BY x.created_at DESC,x.id DESC),'[]'::jsonb) INTO v_out
                                                                                                                                                                                                                                                                            FROM (
                                                                                                                                                                                                                                                                              SELECT m.id,m.title,m.target_role,m.target_branch,m.requires_ack,m.created_at,
                                                                                                                                                                                                                                                                                       p.display_name AS sender,count(r.user_id)::integer AS recipients,
                                                                                                                                                                                                                                                                                                count(r.read_at)::integer AS read_count,count(r.acknowledged_at)::integer AS ack_count
                                                                                                                                                                                                                                                                                                  FROM public.ff39_messages m
                                                                                                                                                                                                                                                                                                    JOIN public.ff_profiles p ON p.user_id=m.sender_id
                                                                                                                                                                                                                                                                                                      JOIN public.ff39_message_recipients r ON r.message_id=m.id
                                                                                                                                                                                                                                                                                                        GROUP BY m.id,p.display_name
                                                                                                                                                                                                                                                                                                          ORDER BY m.created_at DESC,m.id DESC LIMIT p_limit
                                                                                                                                                                                                                                                                                                           ) x;
                                                                                                                                                                                                                                                                                                            RETURN v_out;
                                                                                                                                                                                                                                                                                                            END $function$
;

CREATE OR REPLACE FUNCTION public.ff39_inbox(p_limit integer DEFAULT 60, p_unread_only boolean DEFAULT false)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_uid uuid:=auth.uid(); a jsonb; u integer; k integer;
BEGIN
 IF NOT EXISTS(SELECT FROM public.ff_profiles p WHERE p.user_id=v_uid AND p.active) THEN RAISE EXCEPTION 'حساب غير مفعل' USING ERRCODE='42501';END IF;
 IF p_limit IS NULL OR p_limit NOT BETWEEN 1 AND 100 THEN RAISE EXCEPTION 'عدد الرسائل غير صالح';END IF;
 SELECT count(*) FILTER(WHERE r.read_at IS NULL),count(*) FILTER(WHERE m.requires_ack AND r.acknowledged_at IS NULL) INTO u,k FROM public.ff39_message_recipients r JOIN public.ff39_messages m ON m.id=r.message_id WHERE r.user_id=v_uid AND m.cancelled_at IS NULL;
 SELECT coalesce(jsonb_agg(to_jsonb(x) ORDER BY x.created_at DESC,x.id DESC),'[]') INTO a FROM (
 SELECT m.id,m.title,m.body,p.display_name AS sender,m.created_at,r.read_at,m.requires_ack,r.acknowledged_at,m.target_role AS role,m.target_branch AS branch_id,m.priority,m.internal_route
 FROM public.ff39_message_recipients r JOIN public.ff39_messages m ON m.id=r.message_id JOIN public.ff_profiles p ON p.user_id=m.sender_id WHERE r.user_id=v_uid AND m.cancelled_at IS NULL AND (NOT coalesce(p_unread_only,false) OR r.read_at IS NULL) ORDER BY m.created_at DESC,m.id DESC LIMIT p_limit) x;
 RETURN jsonb_build_object('items',a,'unread_count',u,'pending_ack_count',k);
END $function$
;

CREATE OR REPLACE FUNCTION public.ff39_mark_read(p_message uuid, p_ack boolean DEFAULT false)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_uid uuid:=auth.uid();m public.ff39_messages%ROWTYPE;v_read timestamptz;v_ack timestamptz;
BEGIN
 IF NOT EXISTS(SELECT FROM public.ff_profiles p WHERE p.user_id=v_uid AND p.active) THEN RAISE EXCEPTION 'FORBIDDEN' USING ERRCODE='42501';END IF;
 SELECT * INTO m FROM public.ff39_messages WHERE id=p_message FOR UPDATE;
 IF m.id IS NULL OR m.cancelled_at IS NOT NULL THEN RAISE EXCEPTION 'الرسالة غير متاحة' USING ERRCODE='42501';END IF;
 UPDATE public.ff39_message_recipients r SET read_at=coalesce(r.read_at,now()),acknowledged_at=CASE WHEN p_ack IS TRUE AND m.requires_ack THEN coalesce(r.acknowledged_at,now()) ELSE r.acknowledged_at END WHERE r.message_id=p_message AND r.user_id=v_uid RETURNING r.read_at,r.acknowledged_at INTO v_read,v_ack;
 IF NOT FOUND THEN RAISE EXCEPTION 'الرسالة غير متاحة' USING ERRCODE='42501';END IF;
 RETURN jsonb_build_object('saved',true,'read_at',v_read,'acknowledged_at',v_ack);
END $function$
;

CREATE OR REPLACE FUNCTION public.ff48_diagnostics_summary()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
                                                                      DECLARE v_events jsonb;v_count integer;v_version text;v_users integer;
                                                                      BEGIN
                                                                       IF auth.uid() IS NULL OR NOT EXISTS (
                                                                          SELECT 1 FROM public.ff_profiles WHERE user_id=auth.uid() AND role='manager' AND active=true
                                                                           ) THEN RAISE EXCEPTION 'صلاحية المدير العام مطلوبة' USING ERRCODE='42501'; END IF;
                                                                            SELECT database_version INTO v_version FROM public.ff48_release_manifest WHERE release_key='delivery_web';
                                                                             SELECT count(*)::integer,count(DISTINCT user_id)::integer INTO v_count,v_users
                                                                              FROM public.ff48_client_diagnostics WHERE occurred_at>now()-interval '7 days';
                                                                               SELECT COALESCE(pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
                                                                                   'event',event_code,'action',action_key,'role',role,'client_version',client_version,
                                                                                       'count',total,'latest_at',latest_at
                                                                                        ) ORDER BY total DESC,latest_at DESC),'[]'::jsonb) INTO v_events
                                                                                         FROM (
                                                                                            SELECT event_code,action_key,role,client_version,
                                                                                                 count(*)::integer AS total,max(occurred_at) AS latest_at
                                                                                                    FROM public.ff48_client_diagnostics
                                                                                                       WHERE occurred_at>now()-interval '7 days'
                                                                                                          GROUP BY event_code,action_key,role,client_version
                                                                                                             ORDER BY total DESC,latest_at DESC LIMIT 80
                                                                                                              ) grouped;
                                                                                                               RETURN pg_catalog.jsonb_build_object('database_version',v_version,'window_days',7,
                                                                                                                  'total_events',v_count,'affected_accounts',v_users,
                                                                                                                     'events',v_events,'production_certified',false);
                                                                                                                     END;
                                                                                                                     $function$
;

CREATE OR REPLACE FUNCTION public.ff48_release_info()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
                              DECLARE v_version text;
                              BEGIN
                               IF auth.uid() IS NULL OR NOT EXISTS (
                                  SELECT 1 FROM public.ff_profiles WHERE user_id=auth.uid() AND active=true
                                   ) THEN RAISE EXCEPTION 'حساب غير مصرح' USING ERRCODE='42501'; END IF;
                                    SELECT database_version INTO v_version FROM public.ff48_release_manifest
                                      WHERE release_key='delivery_web';
                                       RETURN pg_catalog.jsonb_build_object('database_version',v_version,
                                          'channel','staging','production_certified',false);
                                          END;
                                          $function$
;

CREATE OR REPLACE FUNCTION public.ff48_report_client_event(p_event text, p_action text, p_client_version text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
                                           DECLARE v_uid uuid:=auth.uid();v_role text;v_recent integer;
                                           BEGIN
                                            IF v_uid IS NULL THEN RAISE EXCEPTION 'غير مصرح' USING ERRCODE='42501'; END IF;
                                             SELECT role INTO v_role FROM public.ff_profiles WHERE user_id=v_uid AND active=true;
                                              IF v_role IS NULL OR v_role NOT IN ('manager','customer_service','cashier','driver','supervisor')
                                               THEN RAISE EXCEPTION 'حساب غير نشط' USING ERRCODE='42501'; END IF;
                                                IF p_event IS NULL OR p_event NOT IN ('rpc_failure','runtime_error','promise_error','version_mismatch')
                                                    OR p_action IS NULL OR p_action !~ '^[a-z][a-z0-9_]{0,79}$'
                                                        OR p_client_version IS NULL OR p_client_version !~ '^v[0-9]+[.][0-9]+$'
                                                            OR pg_catalog.char_length(p_client_version)>30
                                                             THEN RAISE EXCEPTION 'صيغة السجل غير صالحة'; END IF;
                                                              -- Serialize submissions from the same account, so concurrent calls cannot bypass the cap.
                                                               PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('ff48-diag-'||v_uid::text,0));
                                                                -- Practical per-user cap; no ability to log as a different employee.
                                                                 SELECT count(*)::integer INTO v_recent FROM public.ff48_client_diagnostics
                                                                  WHERE user_id=v_uid AND occurred_at>now()-interval '24 hours';
                                                                   IF v_recent>=60 THEN RETURN pg_catalog.jsonb_build_object('saved',false,'rate_limited',true); END IF;
                                                                    INSERT INTO public.ff48_client_diagnostics(user_id,role,event_code,action_key,client_version)
                                                                     VALUES(v_uid,v_role,p_event,p_action,p_client_version);
                                                                      RETURN pg_catalog.jsonb_build_object('saved',true);
                                                                      END;
                                                                      $function$
;
