-- Synthetic rows only; reuse the existing disposable database and exact helper definitions.
DO $$ BEGIN IF current_database()<>'ff360_atomic_qa' THEN RAISE EXCEPTION 'disposable database only'; END IF; END $$;
ALTER TABLE public.ff_orders ADD COLUMN IF NOT EXISTS order_number bigint, ADD COLUMN IF NOT EXISTS driver_id uuid, ADD COLUMN IF NOT EXISTS customer_id uuid, ADD COLUMN IF NOT EXISTS phone_snapshot text, ADD COLUMN IF NOT EXISTS cancel_reason text, ADD COLUMN IF NOT EXISTS updated_at timestamptz DEFAULT now(), ADD COLUMN IF NOT EXISTS delivered_at timestamptz;
ALTER TABLE public.ff38_delivery_tasks ADD COLUMN IF NOT EXISTS picked_up_at timestamptz, ADD COLUMN IF NOT EXISTS arrived_at timestamptz, ADD COLUMN IF NOT EXISTS delivered_at timestamptz, ADD COLUMN IF NOT EXISTS updated_at timestamptz DEFAULT now();
CREATE TABLE public.ff38_dispatch_offers(id uuid PRIMARY KEY DEFAULT gen_random_uuid(),order_id uuid,driver_id uuid,status text,expires_at timestamptz,responded_at timestamptz);
CREATE TABLE public.ff38_driver_presence(driver_id uuid PRIMARY KEY,state text,updated_at timestamptz,last_seen_at timestamptz);
CREATE TABLE public.ff38_order_cancellation_audit(order_id uuid,actor_id uuid,reason text);
CREATE TABLE public.ff_luxe_cancel_ack(order_id uuid PRIMARY KEY,branch_id uuid,cancelled_by uuid,reason text,acknowledged_by uuid,acknowledged_at timestamptz);
CREATE TABLE public.ff_luxe_driver_cancel_skip(order_id uuid,user_id uuid,PRIMARY KEY(order_id,user_id));
CREATE TABLE public.ff49_cashier_receipts(order_id uuid PRIMARY KEY,invoice_ref text,invoiced_by uuid,invoiced_at timestamptz);
CREATE TABLE public.ff_luxe_late_invoice_refs(order_id uuid PRIMARY KEY,invoice_ref text,entered_by uuid,entered_at timestamptz DEFAULT now());
CREATE TABLE public.ff_luxe_driver_feedback(order_id uuid,driver_user_id uuid,customer_service_stars integer,cashier_stars integer,customer_stars integer,overall_stars integer,note text,UNIQUE(order_id,driver_user_id));
CREATE TABLE public.ff41_cases(id uuid PRIMARY KEY DEFAULT gen_random_uuid(),kind text,branch_id uuid,order_id uuid,subject text,description text,customer_name text,customer_phone text,contact_channel text,priority text,created_by uuid,created_at timestamptz DEFAULT now());
CREATE TABLE public.ff41_case_events(case_id uuid,actor_id uuid,action text,old_status text,new_status text,note text);
CREATE TABLE public.ff_luxe_driver_grievances(id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,order_id uuid,driver_user_id uuid,category text,details text,case_id uuid);
CREATE TABLE public.ff_order_events(order_id uuid,old_status text,new_status text,note text,actor_id uuid);
CREATE TABLE public.ff49_order_details(order_id uuid,customer_name text);
CREATE TABLE public.ff_customers(id uuid PRIMARY KEY,name text);
CREATE TABLE public.ff_v9_assembly_access(user_id uuid,branch_id uuid,enabled boolean);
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
CREATE OR REPLACE FUNCTION ff_private.cashier_can_view_completed(p_order uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
select exists(
 select 1 from public.ff_orders o
 left join public.ff38_delivery_tasks t on t.order_id=o.id
 join public.ff_profiles p on p.user_id=auth.uid() and p.active and p.role='cashier'
 join public.ff_user_branches ub on ub.user_id=p.user_id and ub.branch_id=o.branch_id
 left join public.ff_luxe_cashier_order_desks od on od.order_id=o.id
 left join public.ff_luxe_cashier_staff_desks sd on sd.user_id=p.user_id
 where o.id=p_order and o.order_type='delivery'
 and (o.status in ('delivered','cancelled','canceled','closed')
      or (t.cashier_stage='handed_over' and o.status not in ('cancelled','canceled','closed')))
 and (sd.user_id is null or od.order_id is null or od.desk_code=sd.desk_code)
);
$function$
;
CREATE OR REPLACE FUNCTION ff_private.ff_luxe_completed_can_view(p_order uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
 select exists(
  select 1 from public.ff_orders o
  left join public.ff38_delivery_tasks t on t.order_id=o.id
  join public.ff_profiles p on p.user_id=auth.uid() and p.active
  left join public.ff_luxe_cashier_order_desks od on od.order_id=o.id
  left join public.ff_luxe_cashier_staff_desks sd on sd.user_id=p.user_id
  where o.id=p_order and o.order_type='delivery'
    and (o.status in ('delivered','cancelled','canceled','closed')
       or (t.cashier_stage='handed_over' and o.status not in ('cancelled','canceled','closed')))
    and (
      p.role='manager'
      or (p.role='supervisor' and ff_private.a10_branch_visible(p.role,o.branch_id))
      or (p.role='customer_service' and (
         not exists(select 1 from public.ff_user_branches b where b.user_id=p.user_id)
         or exists(select 1 from public.ff_user_branches b
                   where b.user_id=p.user_id and b.branch_id=o.branch_id)
      ))
      or (p.role='cashier' and exists(select 1 from public.ff_user_branches b
         where b.user_id=p.user_id and b.branch_id=o.branch_id)
         and (sd.user_id is null or od.order_id is null or sd.desk_code=od.desk_code))
      or (p.role='assembly' and exists(
         select 1 from public.ff_v9_assembly_access a
         where a.user_id=p.user_id and a.branch_id=o.branch_id and a.enabled
      ))
      or (p.role='driver' and exists(
         select 1 from public.ff38_driver_links l
         where l.user_id=p.user_id and l.driver_id=coalesce(t.driver_id,o.driver_id)
      ))
    )
 );
$function$
;
CREATE OR REPLACE FUNCTION public.ff41_case_create(p_kind text, p_subject text, p_description text, p_branch uuid DEFAULT NULL::uuid, p_order uuid DEFAULT NULL::uuid, p_priority text DEFAULT 'normal'::text, p_customer_name text DEFAULT NULL::text, p_customer_phone text DEFAULT NULL::text, p_channel text DEFAULT 'phone'::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
 DECLARE
 v_uid uuid:=auth.uid();v_role text;v_branch uuid:=p_branch;
 v_subject text:=pg_catalog.btrim(COALESCE(p_subject,''));
 v_description text:=pg_catalog.btrim(COALESCE(p_description,''));
 v_priority text:=COALESCE(p_priority,'normal');v_order_branch uuid;v_order_phone text;
 v_customer_name text:=NULLIF(pg_catalog.btrim(COALESCE(p_customer_name,'')),'');
 v_customer_phone text:=NULLIF(pg_catalog.btrim(COALESCE(p_customer_phone,'')),'');
 v_id uuid;v_recent integer;
 BEGIN
 IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION 'جلسة غير صالحة' USING ERRCODE='42501';END IF;
 SELECT role INTO v_role FROM public.ff_profiles WHERE user_id=v_uid AND active=true;
 IF v_uid IS NULL OR v_role IS NULL THEN
 RAISE EXCEPTION 'الحساب غير مفعل' USING ERRCODE='42501'; END IF;
 IF p_kind NOT IN ('customer_complaint','staff_grievance') OR p_kind IS NULL THEN
 RAISE EXCEPTION 'نوع البلاغ غير صالح'; END IF;
 IF pg_catalog.char_length(v_subject) NOT BETWEEN 4 AND 140 THEN
 RAISE EXCEPTION 'عنوان البلاغ يجب أن يكون بين 4 و140 حرفاً'; END IF;
 IF pg_catalog.char_length(v_description) NOT BETWEEN 10 AND 4000 THEN
 RAISE EXCEPTION 'تفاصيل البلاغ يجب أن تكون بين 10 و4000 حرف'; END IF;
 IF v_priority NOT IN ('low','normal','high') THEN RAISE EXCEPTION 'درجة الأولوية غير صالحة'; END IF;

 IF p_kind='customer_complaint' THEN
 IF v_role NOT IN ('manager','customer_service','cashier') THEN
 RAISE EXCEPTION 'تسجيل شكوى العميل غير متاح لدورك' USING ERRCODE='42501'; END IF;
 IF p_channel IS NULL OR p_channel NOT IN ('phone','whatsapp','walk_in','other') THEN
 RAISE EXCEPTION 'قناة التواصل غير صالحة'; END IF;
 IF v_customer_name IS NOT NULL AND pg_catalog.char_length(v_customer_name) NOT BETWEEN 2 AND 120 THEN
 RAISE EXCEPTION 'اسم العميل يجب أن يكون بين 2 و120 حرفاً'; END IF;
 IF v_customer_phone IS NOT NULL AND (pg_catalog.char_length(v_customer_phone) NOT BETWEEN 6 AND 30
 OR v_customer_phone !~ '^[+0-9 ()-]+$') THEN
 RAISE EXCEPTION 'رقم التواصل غير صالح'; END IF;
 IF p_order IS NOT NULL THEN
 SELECT o.branch_id,o.phone_snapshot INTO v_order_branch,v_order_phone FROM public.ff_orders o
 WHERE o.id=p_order AND o.order_type='delivery';
 IF v_order_branch IS NULL OR NOT ff_private.a10_branch_visible(v_role,v_order_branch) OR (v_role='cashier' AND NOT ff_private.a10_cashier_order_visible(p_order)) THEN RAISE EXCEPTION 'طلب التوصيل غير متاح لحسابك' USING ERRCODE='42501';END IF;
 IF v_branch IS NULL THEN v_branch:=v_order_branch; END IF;
 IF v_branch<>v_order_branch THEN RAISE EXCEPTION 'الطلب لا يتبع الفرع المحدد'; END IF;
 IF v_customer_phone IS NULL AND v_order_phone IS NOT NULL THEN
 v_customer_phone:=pg_catalog.btrim(v_order_phone);
 IF pg_catalog.char_length(v_customer_phone) NOT BETWEEN 6 AND 30 OR
 v_customer_phone !~ '^[+0-9 ()-]+$' THEN v_customer_phone:=NULL; END IF;
 END IF;
 END IF;
 IF v_branch IS NULL THEN RAISE EXCEPTION 'يرجى اختيار فرع الشكوى'; END IF;
 ELSE
 IF v_role='manager' THEN
 RAISE EXCEPTION 'تظلم الموظف يجب أن يُقدّم من حساب الموظف نفسه' USING ERRCODE='42501'; END IF;
 IF p_order IS NOT NULL THEN RAISE EXCEPTION 'التظلم الوظيفي لا يرتبط بطلب عميل'; END IF;
 -- Automatically associate a driver with their own branch; do not trust client branch input.
 IF v_role='driver' THEN
 SELECT d.branch_id INTO v_order_branch FROM public.ff38_driver_links l
 JOIN public.ff_drivers d ON d.id=l.driver_id AND d.active=true
 WHERE l.user_id=v_uid;
 IF v_order_branch IS NULL THEN RAISE EXCEPTION 'حساب الموصل غير مربوط بفرع' USING ERRCODE='42501'; END IF;
 IF v_branch IS NOT NULL AND v_branch<>v_order_branch THEN
 RAISE EXCEPTION 'لا يمكنك تحديد فرع آخر' USING ERRCODE='42501'; END IF;
 v_branch:=v_order_branch;
 END IF;
 IF v_role='cashier' AND v_branch IS NULL THEN
 SELECT b.branch_id INTO v_branch FROM public.ff_user_branches b
 WHERE b.user_id=v_uid ORDER BY b.branch_id LIMIT 1;
 END IF;
 END IF;
 IF v_branch IS NOT NULL AND NOT EXISTS (
 SELECT 1 FROM public.ff_branches WHERE id=v_branch AND active=true
 ) THEN RAISE EXCEPTION 'الفرع غير متاح'; END IF;
 IF v_branch IS NOT NULL AND NOT ff_private.a10_branch_visible(v_role,v_branch) THEN RAISE EXCEPTION 'الفرع غير مصرح' USING ERRCODE='42501';END IF;
 IF v_branch IS NOT NULL AND v_role='cashier' AND NOT EXISTS (
 SELECT 1 FROM public.ff_user_branches b
 WHERE b.user_id=v_uid AND b.branch_id=v_branch
 ) THEN RAISE EXCEPTION 'الفرع غير مصرح لك' USING ERRCODE='42501'; END IF;

 PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtext('ff41-create-'||v_uid::text));
 IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION 'جلسة غير صالحة' USING ERRCODE='42501';END IF;

 SELECT count(*)::integer INTO v_recent FROM public.ff41_cases
 WHERE created_by=v_uid AND created_at>now()-interval '24 hours';
 IF v_recent>=20 THEN RAISE EXCEPTION 'تم بلوغ حد 20 بلاغاً خلال 24 ساعة'; END IF;
 INSERT INTO public.ff41_cases(kind,branch_id,order_id,subject,description,customer_name,customer_phone,contact_channel,priority,created_by)
 VALUES(p_kind,v_branch,p_order,v_subject,v_description,
 CASE WHEN p_kind='customer_complaint' THEN v_customer_name ELSE NULL END,
 CASE WHEN p_kind='customer_complaint' THEN v_customer_phone ELSE NULL END,
 CASE WHEN p_kind='customer_complaint' THEN p_channel ELSE NULL END,
 v_priority,v_uid)
 RETURNING id INTO v_id;
 INSERT INTO public.ff41_case_events(case_id,actor_id,action,old_status,new_status,note)
 VALUES(v_id,v_uid,'created',NULL,'open','تم تسجيل البلاغ');
 RETURN pg_catalog.jsonb_build_object('saved',true,'case_id',v_id,'status','open');
 END $function$
;
CREATE OR REPLACE FUNCTION public.ff51_rate_driver(p_order uuid, p_stars integer, p_note text DEFAULT ''::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
 DECLARE v_role text;v_branch uuid;v_driver uuid;v_stage text;
 BEGIN
 SELECT role INTO v_role FROM public.ff_profiles WHERE user_id=auth.uid() AND active;
 SELECT o.branch_id,t.driver_id,t.cashier_stage INTO v_branch,v_driver,v_stage
 FROM public.ff_orders o JOIN public.ff38_delivery_tasks t ON t.order_id=o.id WHERE o.id=p_order;
 IF v_role IS NULL OR v_role NOT IN ('manager','cashier')
 OR (v_role='cashier' AND NOT EXISTS(SELECT 1 FROM public.ff_user_branches
 WHERE user_id=auth.uid() AND branch_id=v_branch)) THEN
 RAISE EXCEPTION 'التقييم للكاشير المخول فقط' USING ERRCODE='42501'; END IF;
 IF v_driver IS NULL OR v_stage<>'handed_over' OR p_stars NOT BETWEEN 1 AND 5 THEN
 RAISE EXCEPTION 'يجب تسليم الطلب للموصل قبل تقييمه (1-5)'; END IF;
 IF v_role='cashier' AND NOT ff_private.a10_cashier_order_visible(p_order) THEN RAISE EXCEPTION 'الطلب خارج نقطة الكاشير المصرح بها' USING ERRCODE='42501';END IF;
 IF v_role='customer_service' AND NOT EXISTS(SELECT FROM public.ff_orders o WHERE o.id=p_order AND o.created_by=auth.uid()) THEN RAISE EXCEPTION 'الطلب لا يخص موظف الخدمة' USING ERRCODE='42501';END IF;
 IF p_stars IS NULL OR NOT EXISTS(SELECT FROM public.ff_orders o WHERE o.id=p_order AND o.status NOT IN ('cancelled','canceled','closed')) THEN RAISE EXCEPTION 'التقييم غير متاح لهذا الطلب';END IF;
 INSERT INTO public.ff51_driver_ratings(order_id,driver_id,stars,note,rater_id,rater_role)
 VALUES(p_order,v_driver,p_stars,left(coalesce(p_note,''),500),auth.uid(),
 CASE WHEN v_role='manager' THEN 'manager' ELSE 'cashier' END);
 RETURN jsonb_build_object('saved',true);
 END $function$
;
CREATE OR REPLACE FUNCTION public.ff_luxe_ack_cashier_cancel(p_order uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_branch uuid;
BEGIN
 SELECT branch_id INTO v_branch FROM public.ff_luxe_cancel_ack WHERE order_id=p_order FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'إلغاء الطلب غير موجود'; END IF;
 IF NOT EXISTS(SELECT 1 FROM public.ff_profiles p WHERE p.user_id=auth.uid() AND p.active AND (p.role='manager' OR (p.role='cashier' AND EXISTS(SELECT 1 FROM public.ff_user_branches ub WHERE ub.user_id=auth.uid() AND ub.branch_id=v_branch)))) THEN RAISE EXCEPTION 'غير مصرح' USING ERRCODE='42501'; END IF;
 IF NOT public.ff_is_manager() AND NOT ff_private.a10_cashier_order_visible(p_order) THEN RAISE EXCEPTION 'الطلب غير متاح لهذه الوجهة' USING ERRCODE='42501'; END IF;
 UPDATE public.ff_luxe_cancel_ack SET acknowledged_by=coalesce(acknowledged_by,auth.uid()),acknowledged_at=coalesce(acknowledged_at,now()) WHERE order_id=p_order;
 RETURN jsonb_build_object('acknowledged',true);
END;$function$
;
CREATE OR REPLACE FUNCTION public.ff_luxe_cancel_assigned(p_order uuid, p_reason text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare v_order public.ff_orders%rowtype;v_phase text;v_driver uuid;v_role text;
begin
 if auth.uid() is null or not public.ff38_permission_allowed(auth.uid(),'cancel_order') then
  raise exception 'لا تملك صلاحية إلغاء الطلبات' using errcode='42501';
 end if;
 if length(btrim(coalesce(p_reason,''))) not between 1 and 500 then raise exception 'سبب الإلغاء مطلوب';end if;
 select role into v_role from public.ff_profiles where user_id=auth.uid() and active;
 if v_role not in ('manager','customer_service','supervisor','cashier') then raise exception 'الدور غير مخول بالإلغاء' using errcode='42501';end if;
 select * into v_order from public.ff_orders where id=p_order for update;
 if not found then raise exception 'الطلب غير موجود';end if;
 if v_role not in ('manager','customer_service') and not exists(
   select 1 from public.ff_user_branches b where b.user_id=auth.uid() and b.branch_id=v_order.branch_id
 ) then raise exception 'الفرع غير مصرح' using errcode='42501';end if;
 IF v_role='cashier' AND NOT ff_private.a10_cashier_order_visible(p_order) THEN RAISE EXCEPTION 'الطلب غير متاح لهذه الوجهة' USING ERRCODE='42501'; END IF;
 if v_order.status in ('cancelled','delivered','reservation_completed')
    or v_order.order_type is distinct from 'delivery'
 then raise exception 'حالة الطلب لا تسمح بالإلغاء';end if;
 select phase,driver_id into v_phase,v_driver from public.ff38_delivery_tasks where order_id=p_order for update;
 if v_phase is null then raise exception 'استخدم إلغاء الطلب قبل الإسناد';end if;
 if v_phase='delivered' then raise exception 'لا يمكن إلغاء طلب تم تسليمه للعميل';end if;
 update public.ff_orders set status='cancelled',cancel_reason=btrim(p_reason),updated_at=now() where id=p_order;
 update public.ff38_delivery_tasks set delivered_at=coalesce(delivered_at,now()),updated_at=now() where order_id=p_order;
 update public.ff38_dispatch_offers set status='expired',responded_at=now() where order_id=p_order and status='offered';
 insert into public.ff38_order_cancellation_audit(order_id,actor_id,reason) values(p_order,auth.uid(),btrim(p_reason));
 insert into public.ff_luxe_cancel_ack(order_id,branch_id,cancelled_by,reason)
 values(p_order,v_order.branch_id,auth.uid(),btrim(p_reason))
 on conflict(order_id) do nothing;
 if v_driver is not null then
  update public.ff38_driver_presence p set
   state='ready',updated_at=now(),last_seen_at=now()
  where p.driver_id=v_driver and p.state='busy'
   and not exists(select 1 from public.ff38_delivery_tasks t where t.driver_id=v_driver and t.delivered_at is null)
   and not exists(select 1 from public.ff38_dispatch_offers f where f.driver_id=v_driver and f.status='offered' and f.expires_at>now());
 end if;
 return jsonb_build_object('cancelled',true,'order_number',v_order.order_number,
  'cashier_ack_required',true,'driver_released',v_driver is not null);
end;$function$
;
CREATE OR REPLACE FUNCTION public.ff_luxe_cashier_completed_invoice(p_order uuid, p_invoice_ref text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare v_order public.ff_orders%rowtype;v_stage text;v_existing text;v_in_table boolean;
 v_ref text:=btrim(coalesce(p_invoice_ref,''));
begin
 if not ff_private.cashier_can_view_completed(p_order) then
  raise exception 'الطلب غير منتهٍ أو غير تابع لكاشيرك' using errcode='42501';
 end if;
 select * into v_order from public.ff_orders o where o.id=p_order for update;
 select cashier_stage into v_stage from public.ff38_delivery_tasks where order_id=p_order;
 if v_order.status in ('cancelled','canceled','closed') or
    not (v_order.status='delivered' or v_stage='handed_over') then
  raise exception 'لا يمكن إضافة فاتورة لطلب ملغي أو لم يكتمل';
 end if;
 if length(v_ref) not between 1 and 80 then
  raise exception 'أدخل رقم الفاتورة الصحيح (من 1 إلى 80 حرفًا)';
 end if;
 select true,invoice_ref into v_in_table,v_existing
 from public.ff49_cashier_receipts where order_id=p_order for update;
 if v_in_table then
  if nullif(btrim(coalesce(v_existing,'')),'') is not null then
   raise exception 'رقم الفاتورة مسجل مسبقًا؛ لا يمكن استبداله من الاستكمال';
  end if;
  if exists(select 1 from public.ff_luxe_late_invoice_refs where order_id=p_order) then
   raise exception 'يوجد رقم فاتورة مسجل لهذا الطلب';
  end if;
  update public.ff49_cashier_receipts
   set invoice_ref=v_ref,invoiced_by=auth.uid(),invoiced_at=now()
   where order_id=p_order and nullif(btrim(coalesce(invoice_ref,'')),'') is null;
 else
  if exists(select 1 from public.ff_luxe_late_invoice_refs where order_id=p_order) then
   raise exception 'يوجد رقم فاتورة مسجل لهذا الطلب';
  end if;
  -- Do not fabricate the historical cashier receipt time if none exists.
  insert into public.ff_luxe_late_invoice_refs(order_id,invoice_ref,entered_by)
  values(p_order,v_ref,auth.uid());
 end if;
 insert into public.ff_audit_log(actor_id,action,entity_type,entity_id,branch_id,details)
 values(auth.uid(),'cashier_invoice_completed_later','delivery_order',p_order::text,
        v_order.branch_id,jsonb_build_object('invoice_ref',v_ref,'historical_receipt_exists',coalesce(v_in_table,false)));
 return jsonb_build_object('saved',true,'invoice_ref',v_ref,'late',true);
end;
$function$
;
CREATE OR REPLACE FUNCTION public.ff_luxe_cashier_completed_rating(p_order uuid, p_stars integer, p_note text DEFAULT ''::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare v_result jsonb;
begin
 if not ff_private.cashier_can_view_completed(p_order) then
  raise exception 'الطلب غير تابع لوجهتك' using errcode='42501';
 end if;
 if not exists(select 1 from public.ff38_delivery_tasks t
   join public.ff_orders o on o.id=t.order_id
   where o.id=p_order and o.status not in ('cancelled','canceled','closed')
   and t.cashier_stage='handed_over' and t.driver_id is not null) then
  raise exception 'التقييم متاح بعد تسليم الطلب للموصل فقط';
 end if;
 if exists(select 1 from public.ff51_driver_ratings
           where order_id=p_order and rater_role='cashier') then
  raise exception 'تم إرسال تقييم الكاشير لهذا الطلب مسبقًا';
 end if;
 if p_stars not between 1 and 5 then raise exception 'اختر تقييمًا من 1 إلى 5';end if;
 v_result:=public.ff51_rate_driver(p_order,p_stars,left(coalesce(p_note,''),500));
 return v_result;
end;
$function$
;
CREATE OR REPLACE FUNCTION public.ff_luxe_cashier_completed_report(p_order uuid, p_category text, p_subject text, p_description text, p_priority text DEFAULT 'normal'::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare v_order record;v_result jsonb;v_subject text;
begin
 if not ff_private.cashier_can_view_completed(p_order) then
  raise exception 'الطلب غير تابع لوجهتك' using errcode='42501';
 end if;
 if p_category not in ('operational','management_complaint') then
  raise exception 'نوع البلاغ غير صالح';
 end if;
 if p_priority not in ('normal','high','low') then raise exception 'الأولوية غير صحيحة'; end if;
 v_subject:=btrim(coalesce(p_subject,''));
 if char_length(v_subject) not between 4 and 110 or
    char_length(btrim(coalesce(p_description,''))) not between 10 and 4000 then
  raise exception 'أدخل عنوانًا لا يقل عن 4 أحرف ووصفًا لا يقل عن 10 أحرف';
 end if;
 select o.branch_id,o.order_number,coalesce(d.customer_name,c.name,'عميل') as customer_name,
        o.phone_snapshot into v_order
 from public.ff_orders o
 left join public.ff49_order_details d on d.order_id=o.id
 left join public.ff_customers c on c.id=o.customer_id
 where o.id=p_order;
 v_result:=public.ff41_case_create(
   'customer_complaint',
   case when p_category='management_complaint' then 'شكوى للإدارة: ' else 'بلاغ على طلب: ' end||v_subject,
   btrim(p_description),v_order.branch_id,p_order,p_priority,
   nullif(v_order.customer_name,''),nullif(v_order.phone_snapshot,''),'phone'
 );
 return v_result;
end;
$function$
;
CREATE OR REPLACE FUNCTION public.ff_luxe_completed_universal_action(p_order uuid, p_action text, p_payload jsonb DEFAULT '{}'::jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare v_role text;v_order public.ff_orders%rowtype;
 v_stage text;v_driver uuid;v_receipt boolean;v_current text;v_ref text;
 v_stars integer;v_note text;v_subject text;v_description text;
 v_category text;v_priority text;v_id uuid;v_rating record;
begin
 select role into v_role from public.ff_profiles where user_id=auth.uid() and active;
 if v_role not in ('manager','supervisor','customer_service','cashier','driver','assembly')
   or not ff_private.ff_luxe_completed_can_view(p_order)
 then raise exception 'الطلب غير مصرح به لهذا الحساب' using errcode='42501';end if;
 if p_action not in ('invoice','rating','report') or jsonb_typeof(p_payload)<>'object'
 then raise exception 'الإجراء أو البيانات غير صالحة';end if;
 select * into v_order from public.ff_orders o where o.id=p_order for update;
 select t.cashier_stage,t.driver_id into v_stage,v_driver
 from public.ff38_delivery_tasks t where t.order_id=p_order;
 if p_action='invoice' then
  if v_order.status in ('cancelled','canceled','closed') or
     not (v_order.status='delivered' or v_stage='handed_over')
  then raise exception 'لا يمكن توثيق فاتورة لطلب ملغي أو غير مكتمل';end if;
  v_ref:=btrim(coalesce(p_payload->>'invoice',''));
  if length(v_ref) not between 1 and 80 then raise exception 'رقم الفاتورة من 1 إلى 80 حرفًا';end if;
  select true,r.invoice_ref into v_receipt,v_current
  from public.ff49_cashier_receipts r where r.order_id=p_order for update;
  if nullif(btrim(coalesce(v_current,'')),'') is not null
    or exists(select 1 from public.ff_luxe_late_invoice_refs where order_id=p_order)
  then raise exception 'تم تسجيل رقم فاتورة سابقًا ولا يمكن تغييره من الاستكمال';end if;
  if coalesce(v_receipt,false) then
   update public.ff49_cashier_receipts
   set invoice_ref=v_ref,invoiced_by=auth.uid(),invoiced_at=now()
   where order_id=p_order;
  else
   insert into public.ff_luxe_late_invoice_refs(order_id,invoice_ref,entered_by)
   values(p_order,v_ref,auth.uid());
  end if;
  insert into public.ff_audit_log(actor_id,action,entity_type,entity_id,branch_id,details)
  values(auth.uid(),'completed_invoice_backfill','delivery_order',p_order::text,v_order.branch_id,
         jsonb_build_object('invoice_ref',v_ref,'role',v_role));
  return jsonb_build_object('saved',true,'action','invoice');
 end if;
 if p_action='rating' then
  if v_order.status in ('cancelled','canceled','closed') or v_stage<>'handed_over'
     or v_driver is null then raise exception 'التقييم بعد تسليم الطلب للموصل فقط';end if;
  v_note:=left(btrim(coalesce(p_payload->>'note','')),500);
  if v_role='driver' then
    if v_order.status<>'delivered' then raise exception 'تقييم الموصل بعد التسليم فقط';end if;
    if exists(select 1 from public.ff_luxe_driver_feedback fb
      where fb.order_id=p_order and fb.driver_user_id=auth.uid()) then
      raise exception 'تم تسجيل تقييمك مسبقًا';end if;
    if not exists(select 1 from public.ff38_driver_links l
       where l.user_id=auth.uid() and l.driver_id=v_driver) then
      raise exception 'الموصل لا يستطيع تقييم طلب غير مسند له' using errcode='42501';end if;
    if exists(select 1 from jsonb_array_elements_text(jsonb_build_array(
      p_payload->>'cs',p_payload->>'cashier',p_payload->>'customer',p_payload->>'overall'
    )) elem where elem is null or elem !~ '^[1-5]$') then
      raise exception 'اختر كل التقييمات من 1 إلى 5';end if;
    insert into public.ff_luxe_driver_feedback(
      order_id,driver_user_id,customer_service_stars,cashier_stars,customer_stars,overall_stars,note)
    values(p_order,auth.uid(),(p_payload->>'cs')::integer,(p_payload->>'cashier')::integer,
      (p_payload->>'customer')::integer,(p_payload->>'overall')::integer,v_note);
  else
    if v_role='customer_service' and v_order.created_by is distinct from auth.uid() then raise exception 'تقييم الطلب بواسطة منشئه فقط' using errcode='42501';end if;
    if coalesce(p_payload->>'stars','') !~ '^[1-5]$' then
      raise exception 'اختر تقييمًا من 1 إلى 5';end if;
    v_stars:=(p_payload->>'stars')::integer;
    if exists(select 1 from public.ff51_driver_ratings
      where order_id=p_order and rater_role=v_role) then
      raise exception 'تم تسجيل تقييم هذا الدور مسبقًا';end if;
    insert into public.ff51_driver_ratings(order_id,driver_id,stars,note,rater_id,rater_role)
    values(p_order,v_driver,v_stars,v_note,auth.uid(),v_role);
  end if;
  return jsonb_build_object('saved',true,'action','rating','role',v_role);
 end if;
 -- All user roles can report their own completed delivery orders. Cases remain
 -- in the existing management review center, never in the order status workflow.
 v_category:=coalesce(p_payload->>'category','operational');
 v_priority:=coalesce(p_payload->>'priority','normal');
 v_subject:=btrim(coalesce(p_payload->>'subject',''));
 v_description:=btrim(coalesce(p_payload->>'description',''));
 if v_category not in ('operational','management_complaint')
    or v_priority not in ('low','normal','high')
 then raise exception 'نوع البلاغ أو الأولوية غير صالح';end if;
 if length(v_subject) not between 4 and 110
   or length(v_description) not between 10 and 4000
 then raise exception 'عنوان البلاغ من 4 أحرف والوصف من 10 أحرف على الأقل';end if;
 if (select count(*) from public.ff41_cases fc
   where fc.created_by=auth.uid() and fc.created_at>now()-interval '24 hours')>=20
 then raise exception 'تم بلوغ 20 بلاغًا خلال 24 ساعة';end if;
 insert into public.ff41_cases(kind,branch_id,order_id,subject,description,
   customer_name,customer_phone,contact_channel,priority,created_by)
 select 'customer_complaint',o.branch_id,o.id,
        left((case when v_category='management_complaint'
          then 'شكوى للإدارة: ' else 'بلاغ على طلب: ' end)||v_subject,140),
        v_description,
        nullif(coalesce(nullif(dt.customer_name,''),nullif(c.name,'')),''),
        nullif(o.phone_snapshot,''),'phone',v_priority,auth.uid()
 from public.ff_orders o
 left join public.ff49_order_details dt on dt.order_id=o.id
 left join public.ff_customers c on c.id=o.customer_id
 where o.id=p_order returning id into v_id;
 if v_id is null then raise exception 'تعذر إنشاء البلاغ';end if;
 return jsonb_build_object('saved',true,'action','report','case_id',v_id);
end;
$function$
;
CREATE OR REPLACE FUNCTION public.ff_luxe_driver_grievance(p_order uuid, p_category text, p_details text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_driver uuid; v_branch uuid; v_id bigint; v_case uuid; v_order_number bigint; v_subject text;
BEGIN
 IF auth.uid() IS NULL OR NOT EXISTS(SELECT FROM public.ff_profiles WHERE user_id=auth.uid() AND active AND role='driver') THEN RAISE EXCEPTION 'الموصل فقط' USING ERRCODE='42501';END IF;
 IF p_category IS NULL OR p_category NOT IN ('delivery_fee','cashier','customer_service','customer','other') OR length(btrim(coalesce(p_details,''))) NOT BETWEEN 10 AND 1500 THEN RAISE EXCEPTION 'حدد النوع واكتب تفاصيل لا تقل عن عشرة أحرف';END IF;
 SELECT d.id,d.branch_id INTO v_driver,v_branch FROM public.ff38_driver_links l JOIN public.ff_drivers d ON d.id=l.driver_id AND d.active WHERE l.user_id=auth.uid();
 IF v_driver IS NULL THEN RAISE EXCEPTION 'حساب الموصل غير مربوط' USING ERRCODE='42501';END IF;
 IF p_order IS NOT NULL THEN
  SELECT o.branch_id,o.order_number INTO v_branch,v_order_number FROM public.ff_orders o JOIN public.ff38_delivery_tasks t ON t.order_id=o.id WHERE o.id=p_order AND t.driver_id=v_driver;
  IF v_order_number IS NULL THEN RAISE EXCEPTION 'الطلب لا يخص الموصل' USING ERRCODE='42501';END IF;
 END IF;
 PERFORM pg_advisory_xact_lock(hashtext('ff41-create-'||auth.uid()::text));
 IF (SELECT count(*) FROM public.ff41_cases WHERE created_by=auth.uid() AND created_at>now()-interval '24 hours')>=20 THEN RAISE EXCEPTION 'تم بلوغ حد البلاغات اليومي';END IF;
 v_subject:='تظلم موصل — '||CASE p_category WHEN 'delivery_fee' THEN 'رسوم التوصيل' WHEN 'cashier' THEN 'الكاشير' WHEN 'customer_service' THEN 'خدمة العملاء' WHEN 'customer' THEN 'العميل' ELSE 'أخرى' END||CASE WHEN v_order_number IS NULL THEN '' ELSE ' · طلب #'||v_order_number::text END;
 INSERT INTO public.ff41_cases(kind,branch_id,subject,description,priority,created_by) VALUES('staff_grievance',v_branch,v_subject,btrim(p_details),'normal',auth.uid()) RETURNING id INTO v_case;
 INSERT INTO public.ff_luxe_driver_grievances(order_id,driver_user_id,category,details,case_id) VALUES(p_order,auth.uid(),p_category,btrim(p_details),v_case) RETURNING id INTO v_id;
 INSERT INTO public.ff41_case_events(case_id,actor_id,action,new_status,note) VALUES(v_case,auth.uid(),'created','open','تم تسجيل تظلم الموصل الخاص');
 RETURN jsonb_build_object('submitted',true,'id',v_id,'case_id',v_case);
END $function$
;
CREATE OR REPLACE FUNCTION public.ff_luxe_driver_rate_order(p_order uuid, p_cs integer, p_cashier integer, p_customer integer, p_overall integer, p_note text DEFAULT ''::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_driver uuid;
BEGIN
 IF auth.uid() IS NULL OR NOT EXISTS (SELECT 1 FROM public.ff_profiles WHERE user_id=auth.uid() AND active AND role='driver') THEN RAISE EXCEPTION 'الموصل فقط' USING ERRCODE='42501'; END IF;
 IF p_cs IS NULL OR p_cashier IS NULL OR p_customer IS NULL OR p_overall IS NULL OR p_cs NOT BETWEEN 1 AND 5 OR p_cashier NOT BETWEEN 1 AND 5 OR p_customer NOT BETWEEN 1 AND 5 OR p_overall NOT BETWEEN 1 AND 5 THEN RAISE EXCEPTION 'التقييم من 1 إلى 5'; END IF;
 SELECT l.driver_id INTO v_driver FROM public.ff38_driver_links l WHERE l.user_id=auth.uid() LIMIT 1;
 IF v_driver IS NULL OR NOT EXISTS(SELECT 1 FROM public.ff38_delivery_tasks t JOIN public.ff_orders o ON o.id=t.order_id WHERE t.order_id=p_order AND t.driver_id=v_driver AND o.status='delivered') THEN RAISE EXCEPTION 'الطلب لا يخص حساب الموصل' USING ERRCODE='42501'; END IF;
 INSERT INTO public.ff_luxe_driver_feedback(order_id,driver_user_id,customer_service_stars,cashier_stars,customer_stars,overall_stars,note)
 VALUES(p_order,auth.uid(),p_cs,p_cashier,p_customer,p_overall,left(coalesce(p_note,''),1000))
 ON CONFLICT(order_id,driver_user_id) DO NOTHING;
 IF NOT FOUND THEN RAISE EXCEPTION 'تم تسجيل تقييمك لهذا الطلب مسبقًا';END IF;
 RETURN jsonb_build_object('saved',true);
END;$function$
;
CREATE OR REPLACE FUNCTION public.ff_luxe_manager_driver_progress(p_order uuid, p_phase text, p_reason text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_order public.ff_orders%ROWTYPE;
  v_task public.ff38_delivery_tasks%ROWTYPE;
  v_remaining integer;
BEGIN
  IF auth.uid() IS NULL OR NOT public.ff_is_manager() THEN
    RAISE EXCEPTION 'هذه العملية للمدير العام فقط' USING ERRCODE='42501';
  END IF;
  IF length(pg_catalog.btrim(coalesce(p_reason,''))) NOT BETWEEN 5 AND 500 THEN
    RAISE EXCEPTION 'اكتب سبب التدخل الإداري (5 إلى 500 حرف)';
  END IF;
  IF p_phase NOT IN ('on_way','arrived','delivered') THEN
    RAISE EXCEPTION 'مرحلة توصيل غير صالحة';
  END IF;
  SELECT * INTO v_order FROM public.ff_orders WHERE id=p_order FOR UPDATE;
  IF NOT FOUND OR v_order.order_type<>'delivery'
     OR v_order.status IN ('cancelled','delivered','reservation_completed') THEN
    RAISE EXCEPTION 'الطلب ملغى أو مكتمل أو غير صالح للتغيير';
  END IF;
  SELECT * INTO v_task FROM public.ff38_delivery_tasks
    WHERE order_id=p_order FOR UPDATE;
  IF NOT FOUND OR v_task.driver_id IS NULL OR v_task.delivered_at IS NOT NULL THEN
    RAISE EXCEPTION 'ليس للطلب موصل نشط';
  END IF;
  IF p_phase='on_way' AND v_task.phase='assigned'
     AND v_task.cashier_stage='handed_over' THEN
    UPDATE public.ff38_delivery_tasks SET phase='on_way',
      picked_up_at=coalesce(picked_up_at,now()),updated_at=now() WHERE order_id=p_order;
  ELSIF p_phase='arrived' AND v_task.phase='on_way' THEN
    UPDATE public.ff38_delivery_tasks SET phase='arrived',
      arrived_at=coalesce(arrived_at,now()),updated_at=now() WHERE order_id=p_order;
  ELSIF p_phase='delivered' AND v_task.phase IN ('on_way','arrived') THEN
    UPDATE public.ff38_delivery_tasks SET phase='delivered',
      delivered_at=now(),updated_at=now() WHERE order_id=p_order;
    UPDATE public.ff_orders SET status='delivered',
      delivered_at=now(),updated_at=now() WHERE id=p_order;
  ELSE
    RAISE EXCEPTION 'هذه الخطوة غير متاحة، تحقق من استلام الكاشير وتسلسل مراحل التوصيل';
  END IF;
  SELECT count(*) INTO v_remaining FROM public.ff38_delivery_tasks
    WHERE driver_id=v_task.driver_id AND delivered_at IS NULL;
  IF p_phase='delivered' THEN
    UPDATE public.ff38_driver_presence SET state='ready',
      last_seen_at=now(),updated_at=now()
      WHERE driver_id=v_task.driver_id AND state='busy' AND v_remaining=0
      AND NOT EXISTS(
        SELECT 1 FROM public.ff38_dispatch_offers f
        WHERE f.driver_id=v_task.driver_id AND f.status='offered' AND f.expires_at>now()
      );
  END IF;
  INSERT INTO public.ff_audit_log(actor_id,action,entity_type,entity_id,branch_id,details)
    VALUES(auth.uid(),'manager_driver_progress','order',p_order::text,v_order.branch_id,
      pg_catalog.jsonb_build_object('from',v_task.phase,'to',p_phase,
      'reason',pg_catalog.btrim(p_reason),'driver_id',v_task.driver_id));
  INSERT INTO public.ff_order_events(order_id,old_status,new_status,note,actor_id)
    VALUES(p_order,v_order.status,
      CASE WHEN p_phase='delivered' THEN 'delivered' ELSE v_order.status END,
      pg_catalog.left('تدخل إداري: '||v_task.phase||' ← '||p_phase||
      '؛ السبب: '||pg_catalog.btrim(p_reason),2000),auth.uid());
  RETURN pg_catalog.jsonb_build_object(
    'ok',true,'phase',p_phase,'previous_phase',v_task.phase,
    'remaining',v_remaining,'performed_by_manager',true
  );
END;
$function$
;
CREATE OR REPLACE FUNCTION public.ff_luxe_skip_driver_cancel(p_order uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_user uuid:=auth.uid();
BEGIN
 IF v_user IS NULL OR p_order IS NULL THEN
  RAISE EXCEPTION 'تسجيل الدخول مطلوب' USING ERRCODE='42501';
 END IF;
 IF NOT EXISTS (
  SELECT 1
  FROM public.ff_luxe_cancel_ack a
  JOIN public.ff_orders o ON o.id=a.order_id
  JOIN public.ff38_delivery_tasks t ON t.order_id=a.order_id
  JOIN public.ff38_driver_links l ON l.driver_id=t.driver_id
  JOIN public.ff_profiles p ON p.user_id=l.user_id
  WHERE a.order_id=p_order AND o.status IN ('cancelled','canceled')
    AND l.user_id=v_user AND p.active AND p.role='driver'
 ) THEN
  RAISE EXCEPTION 'إشعار الإلغاء غير مصرح لك' USING ERRCODE='42501';
 END IF;
 INSERT INTO public.ff_luxe_driver_cancel_skip(order_id,user_id)
 VALUES(p_order,v_user)
 ON CONFLICT(order_id,user_id) DO NOTHING;
 RETURN jsonb_build_object('skipped',true);
END;
$function$
;
