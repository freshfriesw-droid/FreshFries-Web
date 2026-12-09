-- Exact captured runtime routines and synthetic minimal tables. No real records/credentials.
DO $$ BEGIN IF current_database()<>'ff360_atomic_qa' THEN RAISE EXCEPTION 'disposable database only';END IF;END $$;
CREATE SCHEMA auth;CREATE SCHEMA ff_private;
CREATE TABLE auth.users(id uuid primary key,deleted_at timestamptz,banned_until timestamptz);
CREATE TABLE auth.sessions(id uuid primary key,user_id uuid,created_at timestamptz,not_after timestamptz);
CREATE FUNCTION auth.jwt() RETURNS jsonb LANGUAGE sql STABLE SET search_path TO '' AS $$ SELECT coalesce(nullif(current_setting('request.jwt.claims',true),''),'{}')::jsonb $$;
CREATE FUNCTION auth.uid() RETURNS uuid LANGUAGE sql STABLE SET search_path TO '' AS $$ SELECT (auth.jwt()->>'sub')::uuid $$;
CREATE TABLE ff_private.step12_staff_session_cutoffs(user_id uuid,not_before timestamptz);
CREATE TABLE public.ff_profiles(user_id uuid primary key,role text,active boolean);
CREATE TABLE public.ff_user_branches(user_id uuid,branch_id uuid);
CREATE TABLE public.ff38_staff_permission_overrides(user_id uuid,permission_key text,allowed boolean);
CREATE TABLE public.ff38_role_permission_defaults(role text,permission_key text,allowed boolean);
CREATE TABLE public.ff_branches(id uuid primary key,active boolean);
CREATE TABLE public.ff_luxe_cashier_desks(code text,branch_id uuid,active boolean);
CREATE TABLE public.ff_orders(id uuid primary key,branch_id uuid,created_by uuid,order_type text,items_total numeric,total numeric,delivery_fee numeric);
CREATE TABLE public.ff_order_items(order_id uuid,item_name text,quantity numeric,unit_price numeric,line_total numeric,item_notes text);
CREATE TABLE ff_private.a12_legacy_registry(id uuid);
CREATE TABLE public.ff49_reservations(id uuid primary key default gen_random_uuid(),branch_id uuid,customer_name text,customer_phone text,pickup_at timestamptz,pickup_unspecified boolean,items jsonb,notes text,created_by uuid,status text default 'new');
CREATE TABLE public.ff49_reservation_events(reservation_id uuid,old_status text,new_status text,actor_id uuid,note text);
CREATE TABLE public.ff70_atomic_requests(actor_id uuid,request_id uuid,payload_hash text not null,result jsonb not null,primary key(actor_id,request_id));
-- Stub only unrelated catalog admission and delivery creation, explicitly deny actual delivery creation.
CREATE FUNCTION ff_private.ff360_validate_menu_rows(jsonb,text) RETURNS void LANGUAGE plpgsql AS $$ BEGIN IF jsonb_typeof($1) IS DISTINCT FROM 'array' OR $2<>'priced' THEN RAISE EXCEPTION 'fixture validation';END IF;END $$;
CREATE FUNCTION public.ff49_create_delivery_order(uuid,text,text,jsonb,numeric,text,text,text,text) RETURNS jsonb LANGUAGE plpgsql AS $$ BEGIN RAISE EXCEPTION 'delivery creation outside this isolated fixture';END $$;
CREATE OR REPLACE FUNCTION public.ff_step12_session_valid()
 RETURNS boolean
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_uid uuid; v_session uuid; v_claim text;
BEGIN
 v_uid:=auth.uid(); v_claim:=auth.jwt()->>'session_id';
 IF v_uid IS NULL OR v_claim IS NULL OR v_claim !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' THEN RETURN false; END IF;
 v_session:=v_claim::uuid;
 RETURN EXISTS(SELECT 1 FROM auth.sessions s JOIN auth.users u ON u.id=s.user_id
 WHERE s.id=v_session AND s.user_id=v_uid AND u.deleted_at IS NULL
 AND (u.banned_until IS NULL OR u.banned_until<=statement_timestamp())
 AND (s.not_after IS NULL OR s.not_after>statement_timestamp())
 AND NOT EXISTS(SELECT 1 FROM public.ff_profiles p WHERE p.user_id=v_uid AND NOT p.active)
 AND NOT EXISTS(SELECT 1 FROM ff_private.step12_staff_session_cutoffs c
 WHERE c.user_id=v_uid AND (s.created_at IS NULL OR s.created_at<c.not_before)));
EXCEPTION WHEN invalid_text_representation THEN RETURN false;
END $function$
;
CREATE OR REPLACE FUNCTION public.ff38_permission_allowed(p_user uuid, p_key text)
 RETURNS boolean
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
                                              DECLARE v_role text;v_active boolean;v_allowed boolean;
                                              BEGIN
                                               -- Only own account or active manager may query another employee's permission.
                                                IF auth.uid() IS NULL OR (p_user IS DISTINCT FROM auth.uid() AND NOT EXISTS(
                                                  SELECT 1 FROM public.ff_profiles WHERE user_id=auth.uid() AND role='manager' AND active=true
                                                   )) THEN RAISE EXCEPTION 'غير مصرح' USING ERRCODE='42501'; END IF;
                                                    SELECT role,active INTO v_role,v_active FROM public.ff_profiles WHERE user_id=p_user;
                                                     IF NOT FOUND OR NOT v_active THEN RETURN false; END IF;
                                                      IF v_role='manager' THEN RETURN true; END IF;
                                                       SELECT o.allowed INTO v_allowed FROM public.ff38_staff_permission_overrides o
                                                        WHERE o.user_id=p_user AND o.permission_key=p_key;
                                                         IF FOUND THEN RETURN v_allowed; END IF;
                                                          RETURN COALESCE((SELECT d.allowed FROM public.ff38_role_permission_defaults d
                                                           WHERE d.role=v_role AND d.permission_key=p_key),false);
                                                           END $function$
;
CREATE OR REPLACE FUNCTION public.ff49_can_work_branch(p_branch uuid, p_roles text[])
 RETURNS boolean
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
                                                         DECLARE v_role text;
                                                         BEGIN
                                                          SELECT role INTO v_role FROM public.ff_profiles WHERE user_id=auth.uid() AND active=true;
                                                           IF v_role IS NULL OR NOT v_role=ANY(p_roles) THEN RETURN false; END IF;
                                                            IF v_role IN ('manager','customer_service') THEN RETURN true; END IF;
                                                             RETURN EXISTS(SELECT 1 FROM public.ff_user_branches
                                                               WHERE user_id=auth.uid() AND branch_id=p_branch);
                                                               END $function$
;
CREATE OR REPLACE FUNCTION public.ff49_create_reservation(p_branch uuid, p_customer_name text, p_phone text, p_pickup timestamp with time zone, p_items jsonb, p_notes text DEFAULT ''::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
                                                                                     DECLARE v_id uuid; v_count int;
                                                                                     BEGIN
 IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION 'جلسة غير صالحة' USING ERRCODE='42501';END IF;
                                                                                      IF NOT public.ff49_can_work_branch(p_branch,ARRAY['manager','customer_service'])
                                                                                       OR NOT public.ff38_permission_allowed(auth.uid(),'create_order') THEN
                                                                                         RAISE EXCEPTION 'غير مصرح بإنشاء حجز' USING ERRCODE='42501'; END IF;
                                                                                          IF NOT EXISTS(SELECT 1 FROM public.ff_branches WHERE id=p_branch AND active) THEN
  RAISE EXCEPTION 'الفرع غير صحيح' USING ERRCODE='22023';
 END IF;
 IF jsonb_typeof(p_items) IS DISTINCT FROM 'array' THEN
  RAISE EXCEPTION 'راجع اسم العميل والهاتف والموعد والأصناف' USING ERRCODE='22023';
 END IF;
 IF (p_pickup IS NOT NULL AND p_pickup<=now()-interval '5 minutes')
                                                                                           OR length(btrim(coalesce(p_customer_name,''))) NOT BETWEEN 2 AND 100
                                                                                            OR length(btrim(coalesce(p_phone,''))) NOT BETWEEN 5 AND 40
                                                                                             OR jsonb_array_length(p_items) NOT BETWEEN 1 AND 50 THEN
                                                                                               RAISE EXCEPTION 'راجع اسم العميل والهاتف والموعد والأصناف' USING ERRCODE='22023'; END IF;
                                                                                                PERFORM ff_private.ff360_validate_menu_rows(p_items,'priced');
 SELECT count(*)::int INTO v_count FROM jsonb_to_recordset(p_items) AS x(name text,qty numeric,price numeric)
                                                                                                 WHERE length(btrim(coalesce(name,'')))>0 AND qty>0 AND price>=0
 AND qty::text NOT IN ('NaN','Infinity','-Infinity') AND price::text NOT IN ('NaN','Infinity','-Infinity');
                                                                                                  IF v_count<>jsonb_array_length(p_items) OR EXISTS(SELECT 1 FROM jsonb_to_recordset(p_items) AS x(name text,qty numeric,price numeric) WHERE qty NOT BETWEEN 1 AND 100 OR qty<>trunc(qty) OR price<>round(price,2) OR price>=1000000000000) OR EXISTS(SELECT 1 FROM jsonb_array_elements(p_items) x WHERE jsonb_typeof(x->'qty') IS DISTINCT FROM 'number' OR jsonb_typeof(x->'price') IS DISTINCT FROM 'number' OR (x ? 'item_notes' AND jsonb_typeof(x->'item_notes') NOT IN ('string','null'))) THEN RAISE EXCEPTION 'أصناف الحجز غير صحيحة' USING ERRCODE='22023'; END IF;
                                                                                                   INSERT INTO public.ff49_reservations(branch_id,customer_name,customer_phone,pickup_at,items,notes,created_by,pickup_unspecified)
                                                                                                    VALUES(p_branch,btrim(p_customer_name),btrim(p_phone),coalesce(p_pickup,now()),p_items,left(coalesce(p_notes,''),2000),auth.uid(),p_pickup IS NULL)
                                                                                                     RETURNING id INTO v_id;
                                                                                                      INSERT INTO public.ff49_reservation_events(reservation_id,new_status,actor_id,note)
                                                                                                       VALUES(v_id,'new',auth.uid(),'تم إنشاء الحجز');
                                                                                                        RETURN jsonb_build_object('reservation_id',v_id,'status','new');
                                                                                                        END $function$
;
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
       or not public.ff38_permission_allowed(actor,'create_order')
       or not exists(select 1 from public.ff_branches b where b.id=branch and b.active)
       or not public.ff49_can_work_branch(branch,ARRAY[replay_role])
       or (p_kind='reservation' and replay_role not in ('manager','customer_service')) then
      raise exception 'لا تملك صلاحية إعادة المحاولة لهذا الطلب' using errcode='42501';
    end if;
    if prior.payload_hash<>payload_hash then raise exception 'المعرّف مستخدم لطلب بمحتوى مختلف'; end if;
    if exists(select 1 from ff_private.a12_legacy_registry t where t.id::text=prior.result->>'order_id' and not exists(select 1 from public.ff_orders o where o.id=t.id)) then raise exception 'تم تصفير الطلب التجريبي؛ استخدم معرف طلب جديد';end if;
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
    result := public.ff49_create_reservation(branch,p_input->>'p_customer_name',p_input->>'p_phone',
      (p_input->>'p_pickup')::timestamptz,p_input->'p_items',coalesce(p_input->>'p_notes',''));
  end if;
  insert into public.ff70_atomic_requests(actor_id,request_id,payload_hash,result)
  values(actor,p_request,payload_hash,result);
  return result;
end $function$
;

REVOKE ALL ON FUNCTION public.ff27_submit(uuid,text,jsonb),public.ff49_create_reservation(uuid,text,text,timestamptz,jsonb,text) FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION public.ff27_submit(uuid,text,jsonb) TO authenticated,service_role;
GRANT EXECUTE ON FUNCTION public.ff49_create_reservation(uuid,text,text,timestamptz,jsonb,text) TO service_role;
