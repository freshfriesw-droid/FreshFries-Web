-- Operations DB only: preserve exact existing atomic entry point and ACL.
BEGIN;
DO $guard$
BEGIN
 IF md5(pg_get_functiondef('public.ff27_submit(uuid,text,jsonb)'::regprocedure)) IS DISTINCT FROM '5b249ef1f4fb33dfd013d4239895fd59' OR md5(pg_get_functiondef('public.ff49_create_reservation(uuid,text,text,timestamptz,jsonb,text)'::regprocedure)) IS DISTINCT FROM '891d8356b06aaa8b62f864ff0c6f579f' THEN RAISE EXCEPTION 'atomic receipt baseline changed';END IF;
END $guard$;
CREATE OR REPLACE FUNCTION public.ff27_submit(p_request uuid, p_kind text, p_input jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  actor uuid := auth.uid();
  payload_hash text;
  prior public.ff70_atomic_requests%rowtype;
  result jsonb;
  branch uuid;
  replay_role text;
  desk text;
  previous_desk text;
  saved_order uuid;
  expected_items_total numeric;
  status_kind text; prior_kind text; prior_branch uuid;
  saved_reservation uuid; expected_pickup timestamptz;
begin
  if actor is null or public.ff_step12_session_valid() is distinct from true then raise exception 'جلسة غير صالحة' using errcode='42501'; end if;
  if p_request is null or p_kind is null or p_kind not in ('delivery','reservation','delivery_status','reservation_status')
     or jsonb_typeof(p_input) is distinct from 'object' then
    raise exception 'نوع الطلب غير مسموح';
  end if;
  if jsonb_typeof(p_input->'p_items') is distinct from 'array'
     or jsonb_array_length(p_input->'p_items') not between 1 and 50 then
    raise exception 'أصناف الطلب غير صالحة';
  end if;
  status_kind := case p_kind when 'delivery_status' then 'delivery' when 'reservation_status' then 'reservation' else p_kind end;
  payload_hash := md5(status_kind||':'||p_input::text);
  perform pg_advisory_xact_lock(hashtextextended(actor::text||':'||p_request::text,0));

  if public.ff_step12_session_valid() is distinct from true then raise exception 'جلسة غير صالحة' using errcode='42501'; end if;
  select * into prior from public.ff70_atomic_requests where actor_id=actor and request_id=p_request;
  if p_kind in ('delivery_status','reservation_status') then
    -- This read is serialized with submission of the same actor/request. It never creates a receipt.
    branch := (p_input->>'p_branch')::uuid;
    select p.role into replay_role from public.ff_profiles p where p.user_id=actor and p.active;
    if replay_role is null
       or public.ff38_permission_allowed(actor,'create_order') is distinct from true
       or not exists(select 1 from public.ff_branches b where b.id=branch and b.active)
       or public.ff49_can_work_branch(branch,ARRAY[replay_role]) is distinct from true
       or (status_kind='reservation' and replay_role not in ('manager','customer_service')) then
      raise exception 'لا تملك صلاحية التحقق من هذا الطلب' using errcode='42501';
    end if;
    if prior.request_id is null then return jsonb_build_object('state','not_found'); end if;
    -- Resolve actual stored scope, not caller-provided branch, before revealing even a status.
    if prior.result ? 'order_id' and not (prior.result ? 'reservation_id') then
      prior_kind:='delivery';
      select o.branch_id into prior_branch from public.ff_orders o where o.id=(prior.result->>'order_id')::uuid and o.created_by=actor and o.order_type='delivery';
    elsif prior.result ? 'reservation_id' and not (prior.result ? 'order_id') then
      prior_kind:='reservation';
      select r.branch_id into prior_branch from public.ff49_reservations r where r.id=(prior.result->>'reservation_id')::uuid and r.created_by=actor;
    end if;
    if prior_branch is null then raise exception 'نتيجة العملية السابقة غير متاحة؛ راجع سجل الطلبات' using errcode='55000';end if;
    if not exists(select 1 from public.ff_branches b where b.id=prior_branch and b.active)
       or public.ff49_can_work_branch(prior_branch,ARRAY[replay_role]) is distinct from true
       or (prior_kind='reservation' and replay_role not in ('manager','customer_service')) then
      raise exception 'لا تملك صلاحية التحقق من نتيجة العملية السابقة' using errcode='42501';
    end if;
    if prior_kind is distinct from status_kind or prior_branch is distinct from branch or prior.payload_hash is distinct from payload_hash then
      return jsonb_build_object('state','conflict');
    end if;
    return jsonb_build_object('state','confirmed','result',prior.result);
  end if;
  if found then
    -- Recheck current authorization after acquiring the request lock.
    select p.role into replay_role from public.ff_profiles p
      where p.user_id=actor and p.active;
    branch := (p_input->>'p_branch')::uuid;
    if replay_role is null
       or public.ff38_permission_allowed(actor,'create_order') is distinct from true
       or not exists(select 1 from public.ff_branches b where b.id=branch and b.active)
       or public.ff49_can_work_branch(branch,ARRAY[replay_role]) is distinct from true
       or (p_kind='reservation' and replay_role not in ('manager','customer_service')) then
      raise exception 'لا تملك صلاحية إعادة المحاولة لهذا الطلب' using errcode='42501';
    end if;
    if prior.payload_hash is distinct from payload_hash then raise exception 'المعرّف مستخدم لطلب بمحتوى مختلف'; end if;
    if exists(select 1 from ff_private.a12_legacy_registry t where t.id::text=prior.result->>'order_id' and not exists(select 1 from public.ff_orders o where o.id=t.id)) then raise exception 'تم تصفير الطلب التجريبي؛ استخدم معرف طلب جديد';end if;
    -- A receipt is not proof that the original source still exists in the permitted scope.
    if prior.result ? 'order_id' and not (prior.result ? 'reservation_id') then
      prior_kind:='delivery';
      select o.branch_id into prior_branch from public.ff_orders o where o.id=(prior.result->>'order_id')::uuid and o.created_by=actor and o.order_type='delivery';
    elsif prior.result ? 'reservation_id' and not (prior.result ? 'order_id') then
      prior_kind:='reservation';
      select r.branch_id into prior_branch from public.ff49_reservations r where r.id=(prior.result->>'reservation_id')::uuid and r.created_by=actor;
    end if;
    if prior_branch is null then raise exception 'نتيجة العملية السابقة غير متاحة؛ راجع سجل الطلبات' using errcode='55000';end if;
    if not exists(select 1 from public.ff_branches b where b.id=prior_branch and b.active)
       or public.ff49_can_work_branch(prior_branch,ARRAY[replay_role]) is distinct from true
       or (prior_kind='reservation' and replay_role not in ('manager','customer_service')) then
      raise exception 'لا تملك صلاحية التحقق من نتيجة العملية السابقة' using errcode='42501';
    end if;
    if prior_kind is distinct from p_kind or prior_branch is distinct from branch then
      raise exception 'نتيجة العملية السابقة لا تطابق نوع الطلب أو الفرع' using errcode='55000';
    end if;
    return prior.result;
  end if;

  branch := (p_input->>'p_branch')::uuid;
  if p_kind='delivery' then
    -- Zero is valid only when the caller explicitly supplies it.
    if nullif(btrim(p_input->>'p_delivery_fee'),'') is null
       or btrim(p_input->>'p_delivery_fee') !~ '^[0-9]+([.][0-9]+)?$' then
      raise exception 'أدخل أجرة التوصيل صراحةً، حتى لو كانت صفرًا' using errcode='22023';
    end if;
    desk := nullif(p_input->>'p_desk','');
    if desk is not null and not exists (
      select 1 from public.ff_luxe_cashier_desks d where d.code=desk and d.branch_id=branch and d.active
    ) then raise exception 'وجهة الكاشير غير متوافقة مع الفرع'; end if;
    previous_desk := current_setting('ff_luxe.cashier_desk',true);
    perform set_config('ff_luxe.cashier_desk',coalesce(desk,''),true);
    -- ff49 validates contact details and calls ff38, which writes items and their notes before dispatch.
    result := public.ff49_create_delivery_order(branch,p_input->>'p_phone',p_input->>'p_area',p_input->'p_items',
      (p_input->>'p_delivery_fee')::numeric,coalesce(p_input->>'p_notes',''),
      p_input->>'p_customer_name',p_input->>'p_channel',p_input->>'p_full_address');
    perform set_config('ff_luxe.cashier_desk',coalesce(previous_desk,''),true);
    -- Verify the exact persisted item multiset and total before committing.
    -- A mismatch rolls back order, dispatch, notifications and request token.
    saved_order := (result->>'order_id')::uuid;
    SELECT sum((e->>'qty')::numeric*(e->>'price')::numeric)
      INTO expected_items_total FROM jsonb_array_elements(p_input->'p_items') e;
    IF saved_order IS NULL OR NOT EXISTS(
      SELECT 1 FROM public.ff_orders o WHERE o.id=saved_order AND o.created_by=actor
      AND o.branch_id=branch AND o.items_total=expected_items_total
      AND o.delivery_fee=(p_input->>'p_delivery_fee')::numeric
      AND o.total=expected_items_total+(p_input->>'p_delivery_fee')::numeric
    ) THEN RAISE EXCEPTION 'عدم تطابق إجمالي الطلب المحفوظ' USING ERRCODE='22023'; END IF;
    IF EXISTS(
      (SELECT i.item_name,i.quantity,i.unit_price,i.line_total,i.item_notes
       FROM public.ff_order_items i WHERE i.order_id=saved_order
       EXCEPT ALL
       SELECT btrim(e->>'name'),(e->>'qty')::numeric,(e->>'price')::numeric,
         (e->>'qty')::numeric*(e->>'price')::numeric,coalesce(e->>'item_notes','')
       FROM jsonb_array_elements(p_input->'p_items') e)
      UNION ALL
      (SELECT btrim(e->>'name'),(e->>'qty')::numeric,(e->>'price')::numeric,
         (e->>'qty')::numeric*(e->>'price')::numeric,coalesce(e->>'item_notes','')
       FROM jsonb_array_elements(p_input->'p_items') e
       EXCEPT ALL
       SELECT i.item_name,i.quantity,i.unit_price,i.line_total,i.item_notes
       FROM public.ff_order_items i WHERE i.order_id=saved_order)
    ) THEN RAISE EXCEPTION 'عدم تطابق الأصناف أو الكميات أو الأسعار أو الملاحظات المحفوظة' USING ERRCODE='22023'; END IF;
  else
    expected_pickup := (p_input->>'p_pickup')::timestamptz;
    result := public.ff49_create_reservation(branch,p_input->>'p_customer_name',p_input->>'p_phone',
      expected_pickup,p_input->'p_items',coalesce(p_input->>'p_notes',''));
    saved_reservation := (result->>'reservation_id')::uuid;
    -- Verify the exact persisted reservation and its initial event before recording the receipt.
    -- now() is transaction-stable; the unspecified-pickup sentinel is identical to creation.
    if saved_reservation is null or result->>'status' is distinct from 'new' or not exists(
      select 1 from public.ff49_reservations r where r.id=saved_reservation
      and r.created_by=actor and r.branch_id=branch and r.status='new'
      and r.customer_name=btrim(p_input->>'p_customer_name') and r.customer_phone=btrim(p_input->>'p_phone')
      and r.pickup_at=coalesce(expected_pickup,now()) and r.pickup_unspecified=(expected_pickup is null)
      and r.items=p_input->'p_items' and r.notes=left(coalesce(p_input->>'p_notes',''),2000)
    ) or (select count(*) from public.ff49_reservation_events e where e.reservation_id=saved_reservation)<>1
      or not exists(select 1 from public.ff49_reservation_events e where e.reservation_id=saved_reservation
         and e.old_status is null and e.new_status='new' and e.actor_id=actor)
    then raise exception 'عدم تطابق بيانات الحجز أو سجل الإنشاء المحفوظ' using errcode='22023';end if;
  end if;
  if public.ff_step12_session_valid() is distinct from true then raise exception 'جلسة غير صالحة' using errcode='42501'; end if;
  insert into public.ff70_atomic_requests(actor_id,request_id,payload_hash,result)
  values(actor,p_request,payload_hash,result);
  return result;
end $function$
;
DO $acl$
BEGIN
 IF has_function_privilege('anon','public.ff27_submit(uuid,text,jsonb)','EXECUTE') OR NOT has_function_privilege('authenticated','public.ff27_submit(uuid,text,jsonb)','EXECUTE') OR has_function_privilege('authenticated','public.ff49_create_reservation(uuid,text,text,timestamptz,jsonb,text)','EXECUTE') THEN RAISE EXCEPTION 'atomic boundary changed';END IF;
END $acl$;
COMMIT;
