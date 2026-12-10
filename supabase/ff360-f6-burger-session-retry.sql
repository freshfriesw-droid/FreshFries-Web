-- F6: shared active-session gate and exact effective ticket replay; no new roles or policies.
BEGIN;
DO $guard$ BEGIN
 IF md5(pg_get_functiondef('public.ff_burger_my_branch()'::regprocedure)) IS DISTINCT FROM 'cf8ca87f3901b93a62b90bf828fe46d3' THEN RAISE EXCEPTION 'unexpected ff_burger_my_branch baseline'; END IF;
 IF md5(pg_get_functiondef('public.ff_burger_confirm_notes(uuid)'::regprocedure)) IS DISTINCT FROM 'dfb79cec69671acc09c5529684154259' THEN RAISE EXCEPTION 'unexpected ff_burger_confirm_notes baseline'; END IF;
 IF md5(pg_get_functiondef('public.ff_burger_presence_ping(boolean)'::regprocedure)) IS DISTINCT FROM 'c646429adf8f6839c10fe12518973ef5' THEN RAISE EXCEPTION 'unexpected ff_burger_presence_ping baseline'; END IF;
 IF md5(pg_get_functiondef('public.ff_burger_send(uuid,text,uuid,text,jsonb,text,uuid)'::regprocedure)) IS DISTINCT FROM '8cd7cf03f0dfac685fe4cf20cf50d964' THEN RAISE EXCEPTION 'unexpected ff_burger_send baseline'; END IF;
 IF md5(pg_get_functiondef('public.ff_burger_transition(uuid,text)'::regprocedure)) IS DISTINCT FROM '3e51dbd6fbdc2bd3d200dbbc001184d0' THEN RAISE EXCEPTION 'unexpected ff_burger_transition baseline'; END IF;
END $guard$;
CREATE OR REPLACE FUNCTION public.ff_burger_my_branch()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_role text; v_branches jsonb;
BEGIN
 IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION 'جلسة غير صالحة' USING ERRCODE='42501'; END IF;
 SELECT role INTO v_role FROM public.ff_profiles WHERE user_id=auth.uid() AND active;
 IF v_role IS NULL OR v_role NOT IN ('cashier','assembly','burger_kitchen') THEN
   RAISE EXCEPTION 'غير مصرح بواجهة البرجر' USING ERRCODE='42501'; END IF;
 
 IF v_role='assembly' AND public.ff_v12_assembly_me()->>'is_assembly' IS DISTINCT FROM 'true' THEN
 RAISE EXCEPTION 'صلاحية نقطة التجميع غير متاحة' USING ERRCODE='42501';END IF;
 SELECT coalesce(jsonb_agg(jsonb_build_object('id',b.id,'name',b.name,'code',b.code) ORDER BY b.name),'[]'::jsonb)
 INTO v_branches
 FROM public.ff_user_branches ub JOIN public.ff_branches b ON b.id=ub.branch_id
 WHERE ub.user_id=auth.uid() AND b.active;
 IF jsonb_array_length(v_branches)=0 THEN RAISE EXCEPTION 'الحساب غير مرتبط بفرع نشط' USING ERRCODE='42501'; END IF;
 IF v_role IN ('assembly','burger_kitchen') AND jsonb_array_length(v_branches)<>1 THEN
   RAISE EXCEPTION 'يلزم تحديد فرع واحد فقط لحساب قسم البرجر' USING ERRCODE='42501'; END IF;
 RETURN jsonb_build_object('role',v_role,'branches',v_branches);
END $function$
;

CREATE OR REPLACE FUNCTION public.ff_burger_confirm_notes(p_ticket uuid)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_ticket public.ff_burger_tickets%ROWTYPE;
BEGIN
 PERFORM public.ff_burger_my_branch();
 IF NOT EXISTS (SELECT 1 FROM public.ff_profiles p WHERE p.user_id=auth.uid() AND p.active AND p.role='burger_kitchen') THEN
  RAISE EXCEPTION 'يؤكد التنفيذ موظف البرجر المستلم فقط' USING ERRCODE='42501'; END IF;
 SELECT * INTO v_ticket FROM public.ff_burger_tickets WHERE id=p_ticket FOR UPDATE;
 IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION 'جلسة غير صالحة' USING ERRCODE='42501'; END IF;
 IF NOT FOUND OR v_ticket.status<>'preparing' OR v_ticket.kitchen_id IS DISTINCT FROM auth.uid() THEN
  RAISE EXCEPTION 'لا يمكن اعتماد الملاحظات لهذا الطلب' USING ERRCODE='42501'; END IF;
 
   IF NOT EXISTS(SELECT 1 FROM public.ff_user_branches ub JOIN public.ff_branches b ON b.id=ub.branch_id AND b.active
   WHERE ub.user_id=auth.uid() AND ub.branch_id=v_ticket.branch_id) THEN
   RAISE EXCEPTION 'طلب يخص فرعًا آخر' USING ERRCODE='42501';END IF;
  IF NOT ff_private.a04_burger_has_notes(v_ticket.notes,v_ticket.items) THEN RETURN true;END IF;
 IF v_ticket.notes_confirmed_at IS NULL THEN
  UPDATE public.ff_burger_tickets SET notes_confirmed_at=clock_timestamp(),notes_confirmed_by=auth.uid()
  WHERE id=p_ticket;
 END IF;
 RETURN true;
END $function$
;

CREATE OR REPLACE FUNCTION public.ff_burger_presence_ping(p_online boolean DEFAULT true)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_branch uuid;
BEGIN
 PERFORM public.ff_burger_my_branch();
 IF NOT EXISTS(SELECT 1 FROM public.ff_profiles p WHERE p.user_id=auth.uid() AND p.active AND p.role='burger_kitchen') THEN
  RAISE EXCEPTION 'الحضور لقسم البرجر فقط' USING ERRCODE='42501';
 END IF;
 SELECT ub.branch_id INTO v_branch FROM public.ff_user_branches ub JOIN public.ff_branches b ON b.id=ub.branch_id AND b.active
 WHERE ub.user_id=auth.uid() LIMIT 1;
 IF v_branch IS NULL THEN RAISE EXCEPTION 'حساب البرجر بلا فرع' USING ERRCODE='42501';END IF;
 INSERT INTO public.ff_burger_presence(user_id,branch_id,online,last_seen_at)
 VALUES(auth.uid(),v_branch,coalesce(p_online,true),clock_timestamp())
 ON CONFLICT(user_id) DO UPDATE SET branch_id=EXCLUDED.branch_id,online=EXCLUDED.online,
 last_seen_at=EXCLUDED.last_seen_at;
 IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION 'جلسة غير صالحة' USING ERRCODE='42501'; END IF;
 RETURN true;
END $function$
;

CREATE OR REPLACE FUNCTION public.ff_burger_send(p_branch uuid, p_order_kind text, p_delivery_order uuid, p_invoice text, p_items jsonb, p_notes text, p_token uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_id uuid;v_name text;v_item jsonb;v_item_id uuid;v_qty integer;
 v_checked jsonb:='[]'::jsonb;v_sum integer:=0;v_seen uuid[]:=ARRAY[]::uuid[];v_old public.ff_burger_tickets%ROWTYPE;v_payload jsonb;v_saved_payload jsonb;
BEGIN
 PERFORM public.ff_burger_my_branch();
 SELECT display_name INTO v_name FROM public.ff_profiles
 WHERE user_id=auth.uid() AND active=true AND role IN ('cashier','assembly');
 IF v_name IS NULL THEN RAISE EXCEPTION 'إرسال أوامر البرجر للكاشير أو نقطة التجميع فقط' USING ERRCODE='42501';END IF;
 IF p_branch IS NULL OR NOT EXISTS(
 SELECT 1 FROM public.ff_user_branches ub JOIN public.ff_branches b ON b.id=ub.branch_id
 WHERE ub.user_id=auth.uid() AND ub.branch_id=p_branch AND b.active)
 THEN RAISE EXCEPTION 'الفرع غير مصرح به' USING ERRCODE='42501';END IF;
 IF p_token IS NULL THEN RAISE EXCEPTION 'معرّف الإرسال مطلوب';END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended('ff360-burger:'||p_token::text,0));
 PERFORM public.ff_burger_my_branch();
 SELECT * INTO v_old FROM public.ff_burger_tickets WHERE client_token=p_token;
 IF FOUND AND v_old.cashier_id IS DISTINCT FROM auth.uid() THEN RAISE EXCEPTION 'معرّف إرسال مستخدم لحساب آخر' USING ERRCODE='23505';END IF;
 IF v_old.id IS NOT NULL THEN
  -- Compare the effective persisted ticket, not the mutable catalog.
  IF p_items IS NULL OR jsonb_typeof(p_items) IS DISTINCT FROM 'array' OR jsonb_array_length(p_items) NOT BETWEEN 1 AND 20 THEN RAISE EXCEPTION 'محتوى المحاولة السابقة غير صالح' USING ERRCODE='22023';END IF;
  IF EXISTS(SELECT FROM jsonb_array_elements(p_items) j WHERE jsonb_typeof(j) IS DISTINCT FROM 'object' OR j->>'id' IS NULL OR coalesce(j->>'qty','') !~ '^[1-9][0-9]?$' OR (j ? 'item_notes' AND jsonb_typeof(j->'item_notes') NOT IN ('string','null')) OR length(btrim(coalesce(j->>'item_notes','')))>300) THEN RAISE EXCEPTION 'محتوى المحاولة السابقة غير صالح' USING ERRCODE='22023';END IF;
  SELECT coalesce(jsonb_agg(jsonb_build_object('id',(j->>'id')::uuid,'qty',(j->>'qty')::integer,'item_notes',nullif(btrim(coalesce(j->>'item_notes','')),'')) ORDER BY ord),'[]'::jsonb) INTO v_payload FROM jsonb_array_elements(p_items) WITH ORDINALITY AS t(j,ord);
  SELECT coalesce(jsonb_agg(jsonb_build_object('id',(j->>'id')::uuid,'qty',(j->>'qty')::integer,'item_notes',nullif(btrim(coalesce(j->>'item_notes','')),'')) ORDER BY ord),'[]'::jsonb) INTO v_saved_payload FROM jsonb_array_elements(v_old.items) WITH ORDINALITY AS t(j,ord);
  IF v_old.branch_id IS DISTINCT FROM p_branch OR v_old.order_kind IS DISTINCT FROM p_order_kind OR v_old.delivery_order_id IS DISTINCT FROM p_delivery_order OR v_old.invoice_ref IS DISTINCT FROM btrim(coalesce(p_invoice,'')) OR v_old.notes IS DISTINCT FROM btrim(coalesce(p_notes,'')) OR v_saved_payload IS DISTINCT FROM v_payload THEN RAISE EXCEPTION 'تغير محتوى طلب البرجر؛ راجع الطلب المحفوظ قبل الإرسال' USING ERRCODE='23505';END IF;
  PERFORM public.ff_burger_my_branch();
  RETURN jsonb_build_object('saved',true,'id',v_old.id,'duplicate',true);
 END IF;
 IF p_order_kind IS NULL OR p_order_kind NOT IN ('local','delivery') THEN RAISE EXCEPTION 'نوع الطلب غير صالح';END IF;
 IF length(btrim(coalesce(p_invoice,'')))>80 THEN RAISE EXCEPTION 'رقم الفاتورة طويل جدًا';END IF;
 IF length(coalesce(p_notes,''))>1000 THEN RAISE EXCEPTION 'الملاحظات طويلة جدًا';END IF;
 IF p_order_kind='local' AND p_delivery_order IS NOT NULL THEN RAISE EXCEPTION 'الطلب المحلي لا يحتاج رقم طلب توصيل';END IF;
 IF p_order_kind='delivery' AND NOT EXISTS(
 SELECT 1 FROM public.ff_orders o WHERE o.id=p_delivery_order AND o.branch_id=p_branch
 AND o.order_type='delivery' AND o.status NOT IN ('cancelled','canceled','closed','delivered','reservation_completed')
 AND (NOT EXISTS(SELECT 1 FROM public.ff_luxe_cashier_staff_desks sd WHERE sd.user_id=auth.uid())
 OR NOT EXISTS(SELECT 1 FROM public.ff_luxe_cashier_order_desks od WHERE od.order_id=o.id)
 OR EXISTS(SELECT 1 FROM public.ff_luxe_cashier_staff_desks sd JOIN public.ff_luxe_cashier_order_desks od
 ON sd.desk_code=od.desk_code WHERE sd.user_id=auth.uid() AND od.order_id=o.id))
 ) THEN RAISE EXCEPTION 'اختر طلب توصيل تابع لفرعك ووجهة الكاشير المسموحة';END IF;
 IF p_items IS NULL OR jsonb_typeof(p_items)<>'array' OR jsonb_array_length(p_items) NOT BETWEEN 1 AND 20
 THEN RAISE EXCEPTION 'حدد صنف برجر واحدًا على الأقل';END IF;
 PERFORM ff_private.ff360_validate_menu_rows(p_items,'burger');
 FOR v_item IN SELECT value FROM jsonb_array_elements(p_items) LOOP
 IF jsonb_typeof(v_item)<>'object' OR (v_item->>'id') IS NULL OR coalesce(v_item->>'qty','') !~ '^[1-9][0-9]?$'
 THEN RAISE EXCEPTION 'كمية أو صنف البرجر غير صالح';END IF;
 v_item_id:=(v_item->>'id')::uuid;v_qty:=(v_item->>'qty')::integer;
 IF v_item_id=ANY(v_seen) THEN RAISE EXCEPTION 'الصنف مكرر، عدل الكمية في سطر واحد';END IF;
 v_seen:=array_append(v_seen,v_item_id);v_sum:=v_sum+v_qty;
 IF v_sum>100 THEN RAISE EXCEPTION 'الكمية الإجمالية أكبر من المسموح';END IF;
 SELECT i.name INTO v_name FROM public.ff_menu_items i JOIN public.ff_menu_categories c ON c.id=i.category_id
 WHERE i.id=v_item_id AND i.active AND c.active AND
 (c.name ILIKE '%برجر%' OR (c.name='الإضافات' AND i.name IN ('إكسترا سماش','شريحة جبن شيدر')));
 IF v_name IS NULL THEN RAISE EXCEPTION 'يوجد صنف غير فعال أو ليس من قسم البرجر';END IF;
 
 IF (v_item ? 'item_notes' AND jsonb_typeof(v_item->'item_notes') NOT IN ('string','null'))
 OR length(btrim(coalesce(v_item->>'item_notes','')))>300 THEN RAISE EXCEPTION 'ملاحظة الصنف غير صالحة أو تتجاوز 300 حرف';END IF;
 v_checked:=v_checked||jsonb_build_array(jsonb_build_object('id',v_item_id,'name',v_name,'qty',v_qty,'item_notes',nullif(btrim(coalesce(v_item->>'item_notes','')),'')));
 
 END LOOP;
 SELECT display_name INTO v_name FROM public.ff_profiles WHERE user_id=auth.uid();
 PERFORM public.ff_burger_my_branch();
 INSERT INTO public.ff_burger_tickets
 (client_token,branch_id,order_kind,delivery_order_id,invoice_ref,cashier_id,cashier_name,items,notes)
 VALUES(p_token,p_branch,p_order_kind,p_delivery_order,btrim(coalesce(p_invoice,'')),auth.uid(),v_name,v_checked,btrim(coalesce(p_notes,'')))
 ON CONFLICT(client_token) DO NOTHING RETURNING id INTO v_id;
 IF v_id IS NULL THEN RAISE EXCEPTION 'تغير معرّف الإرسال؛ راجع الطلب المحفوظ' USING ERRCODE='23505';END IF;
 PERFORM public.ff_burger_my_branch();
 RETURN jsonb_build_object('saved',true,'id',v_id);
END $function$
;

CREATE OR REPLACE FUNCTION public.ff_burger_transition(p_ticket uuid, p_action text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_role text;v_person text;v_row public.ff_burger_tickets%ROWTYPE;
BEGIN
 PERFORM public.ff_burger_my_branch();
 SELECT role,display_name INTO v_role,v_person FROM public.ff_profiles
 WHERE user_id=auth.uid() AND active;
 IF v_role IS NULL OR v_role NOT IN ('cashier','assembly','burger_kitchen') THEN
   RAISE EXCEPTION 'الدور غير مخول' USING ERRCODE='42501';END IF;
 SELECT * INTO v_row FROM public.ff_burger_tickets WHERE id=p_ticket FOR UPDATE;
 IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION 'جلسة غير صالحة' USING ERRCODE='42501'; END IF;
 IF NOT FOUND THEN RAISE EXCEPTION 'الطلب غير موجود';END IF;
 IF NOT EXISTS(SELECT 1 FROM public.ff_user_branches ub JOIN public.ff_branches b ON b.id=ub.branch_id AND b.active WHERE ub.user_id=auth.uid() AND ub.branch_id=v_row.branch_id)
 THEN RAISE EXCEPTION 'طلب يخص فرعًا آخر' USING ERRCODE='42501';END IF;
 IF p_action='receive' AND v_role='burger_kitchen' AND v_row.status='sent' THEN
  UPDATE public.ff_burger_tickets SET status='preparing',kitchen_id=auth.uid(),kitchen_name=v_person,
     accepted_at=clock_timestamp() WHERE id=p_ticket;
 ELSIF p_action='ready' AND v_role='burger_kitchen' AND v_row.status='preparing'
     AND v_row.kitchen_id=auth.uid() THEN
   IF ff_private.a04_burger_has_notes(v_row.notes,v_row.items) AND v_row.notes_confirmed_at IS NULL THEN
     RAISE EXCEPTION 'أكد تنفيذ الملاحظات المرفقة قبل جاهزية الطلب' USING ERRCODE='42501';
   END IF;
  UPDATE public.ff_burger_tickets SET status='ready',ready_at=clock_timestamp() WHERE id=p_ticket;
 ELSIF p_action='skip' AND v_role IN ('cashier','assembly') AND v_row.status='ready' THEN
  UPDATE public.ff_burger_tickets SET status='acknowledged',acknowledged_at=clock_timestamp(),
     acknowledged_by=auth.uid() WHERE id=p_ticket;
 ELSE RAISE EXCEPTION 'المرحلة تغيرت أو العملية غير مصرح بها؛ حدث القائمة' USING ERRCODE='42501';
 END IF;
 RETURN jsonb_build_object('saved',true,'id',p_ticket,'action',p_action);
END $function$
;

COMMIT;
