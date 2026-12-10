-- Disposable only; reuse earlier synthetic tables and replace the unrelated catalog stub.
DO $$ BEGIN IF current_database()<>'ff360_atomic_qa' THEN RAISE EXCEPTION 'disposable database only'; END IF; END $$;
CREATE SCHEMA IF NOT EXISTS extensions;
CREATE EXTENSION IF NOT EXISTS pgcrypto WITH SCHEMA extensions;
ALTER TABLE public.ff_branches ADD COLUMN IF NOT EXISTS code text;
CREATE TABLE public.ff_menu_categories(id uuid PRIMARY KEY,name text,active boolean DEFAULT true);
CREATE TABLE public.ff_menu_items(id uuid PRIMARY KEY,category_id uuid,name text,price numeric,active boolean DEFAULT true,sort_order integer DEFAULT 0,extra jsonb DEFAULT '{}'::jsonb);
CREATE TABLE ff_private.ff360_menu_sync_map(option_id text PRIMARY KEY,sku text,luxe_item_id uuid,requires_meal boolean,linked_addons jsonb);
CREATE TABLE ff_private.ff360_menu_sync_state(singleton boolean PRIMARY KEY,snapshot jsonb,snapshot_hash text,source_at timestamptz,last_status text);
CREATE TABLE public.ff_burger_presence(user_id uuid PRIMARY KEY,branch_id uuid,online boolean,last_seen_at timestamptz);
CREATE TABLE public.ff_burger_tickets(id uuid PRIMARY KEY DEFAULT gen_random_uuid(),client_token uuid NOT NULL UNIQUE,branch_id uuid,order_kind text,delivery_order_id uuid,invoice_ref text DEFAULT '',cashier_id uuid,cashier_name text,kitchen_id uuid,kitchen_name text,items jsonb,notes text DEFAULT '',status text DEFAULT 'sent',sent_at timestamptz DEFAULT now(),accepted_at timestamptz,ready_at timestamptz,acknowledged_at timestamptz,acknowledged_by uuid,notes_confirmed_at timestamptz,notes_confirmed_by uuid);
CREATE TABLE public.ff_offers(id uuid PRIMARY KEY DEFAULT gen_random_uuid(),name text,active boolean DEFAULT true);
DROP FUNCTION ff_private.ff360_validate_menu_rows(jsonb,text);
CREATE OR REPLACE FUNCTION ff_private.ff360_inactive_offer_name(p_name text)
 RETURNS boolean
 LANGUAGE sql
 STABLE
 SET search_path TO ''
AS $function$
 SELECT EXISTS(SELECT 1 FROM public.ff_offers f WHERE NOT f.active AND lower(btrim(f.name))=lower(btrim(p_name)))
 AND NOT EXISTS(SELECT 1 FROM public.ff_menu_items m JOIN public.ff_menu_categories c ON c.id=m.category_id WHERE m.active AND c.active AND lower(btrim(m.name))=lower(btrim(p_name)))
$function$
;

CREATE OR REPLACE FUNCTION ff_private.a04_burger_has_notes(p_notes text, p_items jsonb)
 RETURNS boolean
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO ''
AS $function$
 SELECT length(btrim(coalesce(p_notes,'')))>0 OR EXISTS(
 SELECT 1 FROM jsonb_array_elements(coalesce(p_items,'[]'::jsonb)) i
 WHERE length(btrim(coalesce(i->>'item_notes','')))>0);
$function$
;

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
                                                    END $function$
;

CREATE OR REPLACE FUNCTION ff_private.ff360_validate_menu_rows(p_items jsonb, p_kind text)
 RETURNS integer
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare s jsonb; snapshot_digest text; at_source timestamptz; st text; e jsonb; o jsonb; mp record; n numeric; pr numeric; nm text; opt_id text; ref text; aid text; parent_count int; parent_opt text; parent_qty numeric; max_qty numeric; total_qty numeric; checked int:=0;
begin
 if p_kind is null or p_kind not in ('priced','addition','burger') then raise exception 'invalid menu scope' using errcode='22023';end if;
 if jsonb_typeof(p_items) is distinct from 'array' then raise exception 'invalid menu rows' using errcode='22023';end if;
 -- Known inactive offer names must not bypass the activation gate via manual sale input.
 if p_kind in ('priced','addition') and exists(select 1 from jsonb_array_elements(p_items) j where ff_private.ff360_inactive_offer_name(case when p_kind='addition' then j->>'item_name' else j->>'name' end)) then
  raise exception 'العرض غير نشط ولا يمكن إضافته إلى طلب جديد' using errcode='22023';
 end if;
 -- The existing authorized manual-entry workflow remains distinct. Never claim unmarked rows are verified.
 if not exists(select 1 from jsonb_array_elements(p_items) j where j ?| array['ff360_option_id','ff360_sku','ff360_ref','ff360_addon_id']) then return 0;end if;
 if jsonb_array_length(p_items) not between 1 and 100 or octet_length(p_items::text)>250000 then raise exception 'invalid menu selection size' using errcode='22023';end if;
 select snapshot,snapshot_hash,source_at,last_status into s,snapshot_digest,at_source,st from ff_private.ff360_menu_sync_state where singleton;
 if jsonb_typeof(s) is distinct from 'object' or s->>'version' is distinct from 'V14' or jsonb_typeof(s->'options') is distinct from 'object' or jsonb_typeof(s->'rules') is distinct from 'object' or jsonb_typeof(s->'addonSkus') is distinct from 'object' or snapshot_digest is distinct from encode(extensions.digest(s::text,'sha256'),'hex') or at_source is null or at_source<clock_timestamp()-interval '15 minutes' or at_source>clock_timestamp()+interval '1 minute' or st is null or st not in ('known_products_synced','known_products_synced_offers_need_mapping') then raise exception 'المنيو المركزي غير متحقق؛ أعد المزامنة' using errcode='22023';end if;
 for e in select value from jsonb_array_elements(p_items) loop
  if not (e ?| array['ff360_option_id','ff360_sku','ff360_ref','ff360_addon_id']) then continue;end if;
  if jsonb_typeof(e->'ff360_option_id') is distinct from 'string' or jsonb_typeof(e->'ff360_sku') is distinct from 'string' then raise exception 'رمز الصنف غير صالح' using errcode='22023';end if;
  opt_id:=e->>'ff360_option_id';o:=s->'options'->opt_id;
  select m.sku,m.luxe_item_id,m.requires_meal,m.linked_addons,i.name,i.price,i.active,c.active category_active,c.name category_name into mp from ff_private.ff360_menu_sync_map m join public.ff_menu_items i on i.id=m.luxe_item_id join public.ff_menu_categories c on c.id=i.category_id where m.option_id=opt_id;
  if not found or jsonb_typeof(o) is distinct from 'object' or mp.sku is distinct from e->>'ff360_sku' or o->>'sku' is distinct from mp.sku or o->'available' is distinct from 'true'::jsonb or mp.active is distinct from true or mp.category_active is distinct from true or split_part(mp.sku,'-',2) not in ('MN','BG','SM','DR','ADD') or mp.category_name is distinct from (case split_part(mp.sku,'-',2) when 'MN' then 'الوجبات الرئيسية' when 'BG' then 'البرجر' when 'SM' then 'السمبوسة' when 'DR' then 'المشروبات' when 'ADD' then 'الإضافات' end) or mp.price is distinct from (o->>'price')::numeric then raise exception 'الصنف غير متاح أو غير متزامن' using errcode='22023';end if;
  if p_kind='burger' then
   if opt_id !~ '^b[1-4]$' or e->>'id' is distinct from mp.luxe_item_id::text or coalesce(e->>'qty','') !~ '^[1-9][0-9]?$' or e ?| array['ff360_ref','ff360_addon_id'] then raise exception 'صنف البرجر الرسمي غير صالح' using errcode='22023';end if;
  else
   if p_kind='addition' then nm:=e->>'item_name';n:=(e->>'quantity')::numeric;pr:=(e->>'unit_price')::numeric;else nm:=e->>'name';n:=(e->>'qty')::numeric;pr:=(e->>'price')::numeric;end if;
   if nm is distinct from mp.name or n is null or n::text in ('NaN','Infinity','-Infinity') or n not between 1 and 100 or n<>trunc(n) or pr is distinct from (o->>'price')::numeric then raise exception 'السعر أو الكمية أو اسم الصنف لا يطابق المرجع' using errcode='22023';end if;
   ref:=e->>'ff360_ref';aid:=e->>'ff360_addon_id';
   -- Bread can be sold independently or linked to a meal by its approved identity.
   if mp.requires_meal or aid is not null then
    if mp.requires_meal then
     if aid is null or not (mp.linked_addons ? aid) then raise exception 'الإضافة غير مرتبطة بالوجبة الرسمية' using errcode='22023';end if;
    else
     if not coalesce((aid='white_bread' and mp.sku='FF-ADD-008' and opt_id='a13') or (aid='brown_bread' and mp.sku='FF-ADD-009' and opt_id='a14'),false) then raise exception 'الإضافة غير مرتبطة بالوجبة الرسمية' using errcode='22023';end if;
    end if;
    if ref is null or ref !~ '^FF360-[0-9a-f]{8}-[1-9][0-9]{0,2}$' or aid is null or s->'addonSkus'->>aid is distinct from mp.sku or coalesce(e->>'item_notes','') is distinct from 'إضافة مرتبطة '||ref then raise exception 'الإضافة غير مرتبطة بالوجبة الرسمية' using errcode='22023';end if;
    select count(*),min(j->>'ff360_option_id'),min(case when p_kind='addition' then (j->>'quantity')::numeric else (j->>'qty')::numeric end) into parent_count,parent_opt,parent_qty
      from jsonb_array_elements(p_items) j where j->>'ff360_ref'=ref and not(j ? 'ff360_addon_id') and j ? 'ff360_option_id';
    if parent_count<>1 then raise exception 'مرجع وجبة الإضافة غير فريد' using errcode='22023';end if;
    select max((r->>'maxPerUnit')::numeric) into max_qty from jsonb_array_elements(coalesce(s->'rules'->parent_opt,'[]'::jsonb)) r where r->>'addonId'=aid;
    select sum(case when p_kind='addition' then (j->>'quantity')::numeric else (j->>'qty')::numeric end) into total_qty from jsonb_array_elements(p_items) j where j->>'ff360_ref'=ref and j->>'ff360_addon_id'=aid;
    if max_qty is null or parent_qty is null or total_qty is null or total_qty>max_qty*parent_qty then raise exception 'كمية الإضافة تتجاوز قاعدة الوجبة' using errcode='22023';end if;
   elsif aid is not null or (ref is not null and (ref !~ '^FF360-[0-9a-f]{8}-[1-9][0-9]{0,2}$' or position('وجبة مرتبطة '||ref in coalesce(e->>'item_notes',''))=0)) then raise exception 'مرجع الوجبة غير صالح' using errcode='22023';end if;
  end if;
  checked:=checked+1;
 end loop;
 return checked;
end $function$
;
CREATE OR REPLACE FUNCTION public.ff_burger_my_branch()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_role text; v_branches jsonb;
BEGIN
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

CREATE OR REPLACE FUNCTION public.ff_burger_list(p_limit integer DEFAULT 75)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_role text;v_branches jsonb;
BEGIN
 PERFORM public.ff_burger_my_branch();
 SELECT role INTO v_role FROM public.ff_profiles WHERE user_id=auth.uid() AND active;
 IF v_role IS NULL OR v_role NOT IN ('cashier','assembly','burger_kitchen') THEN RAISE EXCEPTION 'غير مصرح' USING ERRCODE='42501'; END IF;
 RETURN coalesce((
 SELECT jsonb_agg(to_jsonb(s) ORDER BY s.sent_at DESC)
 FROM (SELECT t.id,t.branch_id,t.order_kind,t.delivery_order_id,t.invoice_ref,
   t.cashier_name,t.kitchen_id,t.kitchen_name,t.items,t.notes,t.notes_confirmed_at,t.status,t.sent_at,t.accepted_at,t.ready_at,
   t.acknowledged_at,b.name AS branch_name,
   CASE WHEN t.accepted_at IS NOT NULL AND t.ready_at IS NOT NULL THEN
    greatest(0,extract(epoch from(t.ready_at-t.accepted_at))::integer) ELSE NULL END AS prep_seconds
 FROM public.ff_burger_tickets t JOIN public.ff_branches b ON b.id=t.branch_id
 WHERE b.active AND EXISTS(SELECT 1 FROM public.ff_user_branches ub WHERE ub.user_id=auth.uid() AND ub.branch_id=t.branch_id)
 ORDER BY CASE WHEN t.status IN ('sent','preparing','ready') THEN 0 ELSE 1 END,
   t.sent_at DESC LIMIT LEAST(GREATEST(coalesce(p_limit,75),1),150)
 ) s),'[]'::jsonb);
END $function$
;

CREATE OR REPLACE FUNCTION public.ff_burger_menu()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
 PERFORM public.ff_burger_my_branch();
 RETURN coalesce((SELECT jsonb_agg(jsonb_build_object('id',i.id,'name',i.name,'price',i.price,'category',c.name,'ff360_sku',(select min(mp.sku) from ff_private.ff360_menu_sync_map mp where mp.luxe_item_id=i.id),'ff360_options',(select coalesce(jsonb_agg(mp.option_id order by mp.option_id),'[]'::jsonb) from ff_private.ff360_menu_sync_map mp where mp.luxe_item_id=i.id),'image_path',i.extra->>'image_path','image_version',i.extra->>'image_version') ORDER BY
 CASE WHEN c.name='البرجر' THEN i.sort_order ELSE CASE i.name WHEN 'إكسترا سماش' THEN 5 WHEN 'شريحة جبن شيدر' THEN 6 ELSE 99 END END,i.name)
 FROM public.ff_menu_items i JOIN public.ff_menu_categories c ON c.id=i.category_id
 WHERE i.active AND c.active AND (c.name ILIKE '%برجر%' OR (c.name='الإضافات' AND i.name IN ('إكسترا سماش','شريحة جبن شيدر')))),'[]'::jsonb);
END $function$
;

CREATE OR REPLACE FUNCTION public.ff_burger_online_status()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_role text;
BEGIN
 PERFORM public.ff_burger_my_branch();
 SELECT role INTO v_role FROM public.ff_profiles WHERE user_id=auth.uid() AND active;
 IF v_role IS NULL OR v_role NOT IN ('cashier','assembly','burger_kitchen') THEN RAISE EXCEPTION 'غير مصرح' USING ERRCODE='42501'; END IF;
 RETURN coalesce((
  SELECT jsonb_agg(jsonb_build_object(
   'branch_id',b.id,'branch_name',b.name,'online_count',
   (SELECT count(*) FROM public.ff_burger_presence t JOIN public.ff_profiles p ON p.user_id=t.user_id AND p.active AND p.role='burger_kitchen'
    WHERE t.branch_id=b.id AND EXISTS(SELECT 1 FROM public.ff_user_branches current_branch WHERE current_branch.user_id=t.user_id AND current_branch.branch_id=t.branch_id) AND (SELECT count(*) FROM public.ff_user_branches current_branch JOIN public.ff_branches current_b ON current_b.id=current_branch.branch_id AND current_b.active WHERE current_branch.user_id=t.user_id)=1 AND t.online AND t.last_seen_at>now()-interval '75 seconds'),
   'last_seen_at',(SELECT max(t.last_seen_at) FROM public.ff_burger_presence t
    JOIN public.ff_profiles p ON p.user_id=t.user_id AND p.active AND p.role='burger_kitchen' WHERE t.branch_id=b.id AND EXISTS(SELECT 1 FROM public.ff_user_branches current_branch WHERE current_branch.user_id=t.user_id AND current_branch.branch_id=t.branch_id) AND (SELECT count(*) FROM public.ff_user_branches current_branch JOIN public.ff_branches current_b ON current_b.id=current_branch.branch_id AND current_b.active WHERE current_branch.user_id=t.user_id)=1)
   ) ORDER BY b.name)
  FROM public.ff_user_branches ub JOIN public.ff_branches b ON b.id=ub.branch_id AND b.active
  WHERE ub.user_id=auth.uid()
 ),'[]'::jsonb);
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
 v_checked jsonb:='[]'::jsonb;v_sum integer:=0;v_seen uuid[]:=ARRAY[]::uuid[];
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
 SELECT id INTO v_id FROM public.ff_burger_tickets WHERE client_token=p_token AND cashier_id=auth.uid();
 IF v_id IS NOT NULL THEN RETURN jsonb_build_object('saved',true,'id',v_id,'duplicate',true);END IF;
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
 INSERT INTO public.ff_burger_tickets
 (client_token,branch_id,order_kind,delivery_order_id,invoice_ref,cashier_id,cashier_name,items,notes)
 VALUES(p_token,p_branch,p_order_kind,p_delivery_order,btrim(coalesce(p_invoice,'')),auth.uid(),v_name,v_checked,btrim(coalesce(p_notes,'')))
 ON CONFLICT(client_token) DO NOTHING RETURNING id INTO v_id;
 IF v_id IS NULL THEN
 SELECT id INTO v_id FROM public.ff_burger_tickets WHERE client_token=p_token AND cashier_id=auth.uid();
 IF v_id IS NULL THEN RAISE EXCEPTION 'معرّف إرسال مستخدم لحساب آخر';END IF;
 END IF;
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
