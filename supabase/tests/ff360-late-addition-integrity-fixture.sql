-- Minimal isolated schema; existing lifecycle guards and audit trigger are captured verbatim.
DO $$ BEGIN IF current_database()<>'ff360_atomic_qa' THEN RAISE EXCEPTION 'disposable database only';END IF;END $$;
CREATE TABLE public.ff38_driver_links(user_id uuid primary key,driver_id uuid);
CREATE TABLE public.ff38_delivery_tasks(order_id uuid primary key,driver_id uuid not null,phase text not null);
CREATE TABLE public.ff38_order_additions(id uuid primary key,order_id uuid not null,status text not null,amount numeric not null,requested_by uuid not null,invoiced_by uuid,created_at timestamptz default now(),invoiced_at timestamptz,addition_notes text default '');
CREATE TABLE public.ff38_order_addition_items(id uuid primary key default gen_random_uuid(),addition_id uuid,item_name text,quantity numeric,unit_price numeric,line_total numeric,item_notes text);
CREATE TABLE public.ff52_late_addition_consent(addition_id uuid primary key,driver_id uuid not null,state text not null default 'awaiting_driver',created_at timestamptz default now(),driver_decided_at timestamptz,driver_pickup_at timestamptz,rejection_reason text,cancellation_reason text);
CREATE TABLE public.ff52_addition_pos(addition_id uuid primary key,invoice_ref text,recorded_by uuid,recorded_at timestamptz default now());
CREATE TABLE public.ff_drivers(id uuid primary key,branch_id uuid,active boolean);
CREATE TABLE public.ff_luxe_cashier_staff_desks(user_id uuid,desk_code text);
CREATE TABLE public.ff_luxe_cashier_order_desks(order_id uuid,desk_code text);
CREATE TABLE public.ff_audit_log(actor_id uuid,action text,entity_type text,entity_id text,branch_id uuid,details jsonb);
CREATE OR REPLACE FUNCTION public.ff52_late_cancel(p_addition uuid, p_reason text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
                            DECLARE v_state text; v_branch uuid; v_role text;
                            BEGIN
 IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION 'جلسة غير صالحة' USING ERRCODE='42501';END IF;
                             IF NOT public.ff38_permission_allowed(auth.uid(),'edit_order')
                              OR length(btrim(coalesce(p_reason,''))) NOT BETWEEN 5 AND 500 THEN
                                RAISE EXCEPTION 'السبب وصلاحية التعديل مطلوبان' USING ERRCODE='42501'; END IF;
                                 SELECT role INTO v_role FROM public.ff_profiles WHERE user_id=auth.uid() AND active;
 SELECT x.state,o.branch_id INTO v_state,v_branch
 FROM public.ff52_late_addition_consent x
 JOIN public.ff38_order_additions a ON a.id=x.addition_id
 JOIN public.ff_orders o ON o.id=a.order_id
 WHERE x.addition_id=p_addition FOR UPDATE OF x;
 IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION 'جلسة غير صالحة' USING ERRCODE='42501';END IF;

 IF NOT FOUND OR v_role IS NULL OR NOT public.ff49_can_work_branch(v_branch,ARRAY[v_role]) THEN
   RAISE EXCEPTION 'الإضافة غير مصرح بها لهذا الفرع' USING ERRCODE='42501';
 END IF;
                                  IF v_state NOT IN ('awaiting_driver','driver_accepted') THEN
                                    RAISE EXCEPTION 'الإضافة المفوترة لا تلغى هنا؛ عالج فاتورتها خارجيًا أولًا'; END IF;
                                     UPDATE public.ff38_order_additions SET status='cancelled' WHERE id=p_addition;
                                      UPDATE public.ff52_late_addition_consent SET state='cancelled',cancellation_reason=btrim(p_reason)
                                       WHERE addition_id=p_addition;
                                        RETURN jsonb_build_object('cancelled',true);
                                        END $function$
;
CREATE OR REPLACE FUNCTION public.ff52_late_driver_pickup(p_addition uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
                  DECLARE v_driver uuid;v public.ff52_late_addition_consent%ROWTYPE;v_phase text;
                  BEGIN
 IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION 'جلسة غير صالحة' USING ERRCODE='42501';END IF;
                   SELECT driver_id INTO v_driver FROM public.ff38_driver_links l JOIN public.ff_profiles p
                    ON p.user_id=l.user_id AND p.role='driver' AND p.active WHERE l.user_id=auth.uid();
                     SELECT * INTO v FROM public.ff52_late_addition_consent WHERE addition_id=p_addition FOR UPDATE;
 IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION 'جلسة غير صالحة' USING ERRCODE='42501';END IF;

                      IF NOT FOUND OR v.driver_id IS DISTINCT FROM v_driver OR v.state<>'invoiced' THEN
                        RAISE EXCEPTION 'يجب اعتماد الفاتورة أولًا ويكون الاستلام للموصل صاحب الطلب' USING ERRCODE='42501'; END IF;
                         SELECT t.phase INTO v_phase FROM public.ff38_delivery_tasks t JOIN public.ff38_order_additions a ON a.order_id=t.order_id WHERE a.id=p_addition FOR UPDATE OF t;
 IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION 'جلسة غير صالحة' USING ERRCODE='42501';END IF;

                          IF v_phase NOT IN ('on_way','arrived') THEN RAISE EXCEPTION 'الرحلة مكتملة ولا يمكن تسجيل استلام متأخر'; END IF;
                           UPDATE public.ff52_late_addition_consent SET state='picked_up',driver_pickup_at=now() WHERE addition_id=p_addition;
                            RETURN jsonb_build_object('picked_up',true);
                            END $function$
;
CREATE OR REPLACE FUNCTION public.ff52_late_invoice(p_addition uuid, p_invoice_ref text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
    DECLARE v_branch uuid;v_state text;v_phase text;
    BEGIN
 IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION 'جلسة غير صالحة' USING ERRCODE='42501';END IF;
     SELECT o.branch_id,c.state,t.phase INTO v_branch,v_state,v_phase
       FROM public.ff52_late_addition_consent c
          JOIN public.ff38_order_additions a ON a.id=c.addition_id
              JOIN public.ff_orders o ON o.id=a.order_id
                   JOIN public.ff38_delivery_tasks t ON t.order_id=o.id
                         WHERE c.addition_id=p_addition FOR UPDATE OF c,t;
 IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION 'جلسة غير صالحة' USING ERRCODE='42501';END IF;

                                IF NOT FOUND OR v_state<>'driver_accepted' OR v_phase NOT IN ('on_way','arrived')
                                        OR NOT public.ff49_can_work_branch(v_branch,ARRAY['manager','cashier'])
                                                 OR length(btrim(coalesce(p_invoice_ref,''))) > 80 THEN
                                                            RAISE EXCEPTION 'موافقة الموصل والكاشير لازمة؛ مرجع الفاتورة اختياري وبحد 80 حرفًا'; END IF;
                                                                        IF NOT public.ff_is_manager() AND NOT ff_private.a05_can_read_order((SELECT a.order_id FROM public.ff38_order_additions a WHERE a.id=p_addition)) THEN RAISE EXCEPTION 'الطلب غير متاح لهذه الوجهة' USING ERRCODE='42501'; END IF;
 INSERT INTO public.ff52_addition_pos(addition_id,invoice_ref,recorded_by)
                                                                                     VALUES(p_addition,nullif(btrim(p_invoice_ref),''),auth.uid());
                                                                                                   UPDATE public.ff38_order_additions SET status='invoiced',invoiced_by=auth.uid(),invoiced_at=now()
                                                                                                                  WHERE id=p_addition AND status='pending';
                                                                                                                                  IF NOT FOUND THEN RAISE EXCEPTION 'الإضافة لم تعد معلقة'; END IF;
                                                                                                                                                   UPDATE public.ff52_late_addition_consent SET state='invoiced' WHERE addition_id=p_addition;
                                                                                                                                                                     RETURN jsonb_build_object('invoiced',true);
                                                                                                                                                                                       END; $function$
;
CREATE OR REPLACE FUNCTION public.ff_is_manager()
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$ SELECT EXISTS(
 SELECT 1 FROM public.ff_profiles p
 WHERE p.user_id=auth.uid() AND p.role='manager' AND p.active=true
); $function$
;
CREATE OR REPLACE FUNCTION public.ff38_verify_addition_amount()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_calculated numeric;
    BEGIN
        IF TG_OP = 'UPDATE' THEN

                IF OLD.status = 'invoiced' THEN
                            RAISE EXCEPTION
                                          'لا يمكن تعديل إضافة بعد إصدار فاتورتها';
                                                  END IF;

                                                          IF NEW.status = 'invoiced'
                                                                     AND OLD.status = 'pending' THEN

                                                                                 SELECT COALESCE(SUM(line_total), 0)
                                                                                             INTO v_calculated
                                                                                                         FROM public.ff38_order_addition_items
                                                                                                                     WHERE addition_id = NEW.id;

                                                                                                                                 IF v_calculated <= 0 THEN
                                                                                                                                                 RAISE EXCEPTION
                                                                                                                                                                   'لا يمكن إصدار فاتورة لإضافة بدون مبلغ';
                                                                                                                                                                               END IF;

                                                                                                                                                                                           IF NEW.amount IS DISTINCT FROM v_calculated THEN
                                                                                                                                                                                                           RAISE EXCEPTION
                                                                                                                                                                                                                             'مبلغ الإضافة لا يطابق مجموع الأصناف';
                                                                                                                                                                                                                                         END IF;

                                                                                                                                                                                                                                                 END IF;
                                                                                                                                                                                                                                                     END IF;

                                                                                                                                                                                                                                                         RETURN NEW;
                                                                                                                                                                                                                                                         END;
                                                                                                                                                                                                                                                         $function$
;
CREATE OR REPLACE FUNCTION public.ff38_guard_addition_state()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN

    IF TG_OP = 'INSERT' THEN
            IF NEW.status <> 'pending'
                       OR NEW.amount <> 0
                                  OR NEW.invoiced_by IS NOT NULL
                                             OR NEW.invoiced_at IS NOT NULL
                                                     THEN
                                                                 RAISE EXCEPTION
                                                                               'يجب إنشاء الإضافة بحالة معلقة ومبلغ ابتدائي صفر';
                                                                                       END IF;

                                                                                               RETURN NEW;
                                                                                                   END IF;

                                                                                                       IF OLD.status IN ('invoiced', 'cancelled') THEN
                                                                                                               RAISE EXCEPTION
                                                                                                                         'لا يمكن تعديل إضافة مفوترة أو ملغاة';
                                                                                                                             END IF;

                                                                                                                                 IF NEW.status NOT IN ('pending', 'invoiced', 'cancelled') THEN
                                                                                                                                         RAISE EXCEPTION 'انتقال حالة غير مسموح';
                                                                                                                                             END IF;

                                                                                                                                                 IF NEW.order_id IS DISTINCT FROM OLD.order_id
                                                                                                                                                        OR NEW.requested_by IS DISTINCT FROM OLD.requested_by
                                                                                                                                                               OR NEW.created_at IS DISTINCT FROM OLD.created_at
                                                                                                                                                                   THEN
                                                                                                                                                                           RAISE EXCEPTION
                                                                                                                                                                                     'لا يمكن تغيير بيانات إنشاء الإضافة';
                                                                                                                                                                                         END IF;

                                                                                                                                                                                             IF OLD.amount <> 0
                                                                                                                                                                                                    AND NEW.amount IS DISTINCT FROM OLD.amount
                                                                                                                                                                                                        THEN
                                                                                                                                                                                                                RAISE EXCEPTION
                                                                                                                                                                                                                          'لا يمكن تغيير مبلغ إضافة محفوظة';
                                                                                                                                                                                                                              END IF;

                                                                                                                                                                                                                                  IF NEW.status = 'pending'
                                                                                                                                                                                                                                         AND (
                                                                                                                                                                                                                                                    NEW.invoiced_by IS NOT NULL
                                                                                                                                                                                                                                                               OR NEW.invoiced_at IS NOT NULL
                                                                                                                                                                                                                                                                      )
                                                                                                                                                                                                                                                                          THEN
                                                                                                                                                                                                                                                                                  RAISE EXCEPTION
                                                                                                                                                                                                                                                                                            'الإضافة المعلقة لا يمكن أن تحمل بيانات فاتورة';
                                                                                                                                                                                                                                                                                                END IF;

                                                                                                                                                                                                                                                                                                    IF NEW.status = 'cancelled'
                                                                                                                                                                                                                                                                                                           AND (
                                                                                                                                                                                                                                                                                                                      NEW.invoiced_by IS NOT NULL
                                                                                                                                                                                                                                                                                                                                 OR NEW.invoiced_at IS NOT NULL
                                                                                                                                                                                                                                                                                                                                        )
                                                                                                                                                                                                                                                                                                                                            THEN
                                                                                                                                                                                                                                                                                                                                                    RAISE EXCEPTION
                                                                                                                                                                                                                                                                                                                                                              'الإضافة الملغاة لا يمكن أن تحمل بيانات فاتورة';
                                                                                                                                                                                                                                                                                                                                                                  END IF;

                                                                                                                                                                                                                                                                                                                                                                      RETURN NEW;
                                                                                                                                                                                                                                                                                                                                                                      END;
                                                                                                                                                                                                                                                                                                                                                                      $function$
;
CREATE OR REPLACE FUNCTION public.ff52_guard_addition_pos()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
                                  BEGIN
                                   IF OLD.status='pending' AND NEW.status='invoiced' AND NOT EXISTS(
                                     SELECT 1 FROM public.ff52_addition_pos WHERE addition_id=NEW.id) THEN
                                       RAISE EXCEPTION 'يجب تسجيل مرجع فاتورة الإضافة في MicroPOS قبل تأكيدها'; END IF;
                                        RETURN NEW;
                                        END $function$
;
CREATE OR REPLACE FUNCTION public.ff38_guard_addition()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
                                         DECLARE v_phase text;
                                         BEGIN
                                          IF TG_OP='UPDATE' AND NEW.order_id IS DISTINCT FROM OLD.order_id THEN
                                            RAISE EXCEPTION 'لا يمكن نقل الإضافة إلى طلب آخر'; END IF;
                                             SELECT phase INTO v_phase FROM public.ff38_delivery_tasks WHERE order_id=NEW.order_id FOR UPDATE;
                                              IF NOT FOUND THEN RAISE EXCEPTION 'الطلب غير مسند لموصل'; END IF;
                                               IF v_phase='assigned' THEN RETURN NEW; END IF;
                                                IF v_phase IN ('on_way','arrived') THEN
                                                  IF TG_OP='INSERT' AND NEW.status='pending' AND NEW.amount=0 THEN RETURN NEW; END IF;
                                                    IF EXISTS(SELECT 1 FROM public.ff52_late_addition_consent lc WHERE lc.addition_id=NEW.id
                                                        AND (NEW.status='cancelled' OR lc.state IN ('awaiting_driver','driver_accepted','invoiced','picked_up'))) THEN
                                                           RETURN NEW;
                                                             END IF;
                                                              END IF;
                                                               RAISE EXCEPTION 'لا يمكن إنشاء/تحديث إضافة بعد التسليم أو دون موافقة الموصل';
                                                               END $function$
;
CREATE OR REPLACE FUNCTION public.ff52_late_driver_decide(p_addition uuid, p_accept boolean, p_reason text DEFAULT ''::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
                                                                    DECLARE v_driver uuid;v public.ff52_late_addition_consent%ROWTYPE;v_phase text;
                                                                    BEGIN
 IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION 'جلسة غير صالحة' USING ERRCODE='42501';END IF;
                                                                     SELECT driver_id INTO v_driver FROM public.ff38_driver_links l
                                                                      JOIN public.ff_profiles p ON p.user_id=l.user_id AND p.role='driver' AND p.active
                                                                       WHERE l.user_id=auth.uid();
                                                                        SELECT * INTO v FROM public.ff52_late_addition_consent WHERE addition_id=p_addition FOR UPDATE;
 IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION 'جلسة غير صالحة' USING ERRCODE='42501';END IF;

                                                                         IF NOT FOUND OR v.driver_id IS DISTINCT FROM v_driver OR v.state<>'awaiting_driver' THEN
                                                                           RAISE EXCEPTION 'هذه الإضافة غير متاحة لك' USING ERRCODE='42501'; END IF;
                                                                            IF p_accept IS NULL THEN RAISE EXCEPTION 'حدد قبول الإضافة أو رفضها' USING ERRCODE='22023'; END IF;
 SELECT phase INTO v_phase FROM public.ff38_delivery_tasks t JOIN public.ff38_order_additions a
                                                                             ON a.order_id=t.order_id WHERE a.id=p_addition FOR UPDATE OF t;
 IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION 'جلسة غير صالحة' USING ERRCODE='42501';END IF;

                                                                              IF v_phase NOT IN ('on_way','arrived') THEN RAISE EXCEPTION 'تغيرت حالة رحلة التوصيل'; END IF;
                                                                               UPDATE public.ff52_late_addition_consent SET
                                                                                state=CASE WHEN p_accept THEN 'driver_accepted' ELSE 'driver_rejected' END,
                                                                                 driver_decided_at=now(),rejection_reason=CASE WHEN p_accept THEN NULL ELSE left(coalesce(p_reason,''),500) END
                                                                                  WHERE addition_id=p_addition;
                                                                                   IF NOT p_accept THEN
                                                                                     UPDATE public.ff38_order_additions SET status='cancelled' WHERE id=p_addition;
                                                                                      END IF;
                                                                                       RETURN jsonb_build_object('accepted',p_accept);
                                                                                       END $function$
;
CREATE OR REPLACE FUNCTION ff_private.a05_can_read_order(p_order uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
 SELECT EXISTS(SELECT 1 FROM public.ff_profiles p JOIN public.ff_orders o ON o.id=p_order
 WHERE p.user_id=auth.uid() AND p.active AND (
 p.role IN ('manager','customer_service')
 OR (p.role='cashier' AND EXISTS(SELECT 1 FROM public.ff_user_branches ub WHERE ub.user_id=p.user_id AND ub.branch_id=o.branch_id)
 AND EXISTS(SELECT 1 FROM public.ff38_delivery_tasks t WHERE t.order_id=o.id)
 AND (NOT EXISTS(SELECT 1 FROM public.ff_luxe_cashier_staff_desks sd WHERE sd.user_id=p.user_id)
 OR NOT EXISTS(SELECT 1 FROM public.ff_luxe_cashier_order_desks od WHERE od.order_id=o.id)
 OR EXISTS(SELECT 1 FROM public.ff_luxe_cashier_staff_desks sd JOIN public.ff_luxe_cashier_order_desks od ON od.desk_code=sd.desk_code WHERE sd.user_id=p.user_id AND od.order_id=o.id)))
 OR (p.role='driver' AND EXISTS(SELECT 1 FROM public.ff38_driver_links l JOIN public.ff38_delivery_tasks t ON t.driver_id=l.driver_id JOIN public.ff_drivers d ON d.id=l.driver_id AND d.active WHERE l.user_id=p.user_id AND t.order_id=o.id AND d.branch_id=o.branch_id))
 ));
$function$
;
CREATE OR REPLACE FUNCTION ff_private.a02_record_addition_event()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE a public.ff38_order_additions%ROWTYPE; v_action text; v_from text; v_to text; v_branch uuid; v_items jsonb;
BEGIN
 IF TG_TABLE_NAME='ff38_order_additions' THEN
  a:=NEW;
  IF OLD.amount=0 AND NEW.amount>0 AND OLD.status='pending' AND NEW.status='pending' THEN
   v_action:='addition_created';v_from:=NULL;v_to:=NEW.status;
  ELSIF NEW.status IS DISTINCT FROM OLD.status THEN
   v_action:=CASE NEW.status WHEN 'invoiced' THEN 'addition_invoiced' WHEN 'cancelled' THEN 'addition_cancelled' END;
   v_from:=OLD.status;v_to:=NEW.status;
  END IF;
 ELSE
  IF NEW.state IS NOT DISTINCT FROM OLD.state THEN RETURN NEW;END IF;
  SELECT * INTO STRICT a FROM public.ff38_order_additions WHERE id=NEW.addition_id;
  v_action:='addition_late_state';v_from:=OLD.state;v_to:=NEW.state;
 END IF;
 IF v_action IS NULL THEN RETURN NEW;END IF;
 SELECT branch_id INTO STRICT v_branch FROM public.ff_orders WHERE id=a.order_id;
 SELECT coalesce(jsonb_agg(jsonb_build_object('item_name',i.item_name,'quantity',i.quantity,'unit_price',i.unit_price,'line_total',i.line_total,'item_notes',i.item_notes) ORDER BY i.id),'[]'::jsonb)
 INTO v_items FROM public.ff38_order_addition_items i WHERE i.addition_id=a.id;
 INSERT INTO public.ff_audit_log(actor_id,action,entity_type,entity_id,branch_id,details)
 VALUES(auth.uid(),v_action,'order_addition_event',a.id::text,v_branch,jsonb_build_object('order_id',a.order_id,'from_state',v_from,'to_state',v_to,'amount',a.amount,'addition_notes',a.addition_notes,'items',v_items,
 'invoice_ref',(SELECT invoice_ref FROM public.ff52_addition_pos WHERE addition_id=a.id)));
 RETURN NEW;
END $function$
;

CREATE TRIGGER ff38_guard_addition_state_trg BEFORE INSERT OR UPDATE ON public.ff38_order_additions FOR EACH ROW EXECUTE FUNCTION public.ff38_guard_addition_state();
CREATE TRIGGER ff38_guard_addition_trg BEFORE INSERT OR UPDATE ON public.ff38_order_additions FOR EACH ROW EXECUTE FUNCTION public.ff38_guard_addition();
CREATE TRIGGER ff38_verify_addition_amount_trg BEFORE UPDATE ON public.ff38_order_additions FOR EACH ROW EXECUTE FUNCTION public.ff38_verify_addition_amount();
CREATE TRIGGER ff52_guard_addition_pos_tg BEFORE UPDATE OF status ON public.ff38_order_additions FOR EACH ROW EXECUTE FUNCTION public.ff52_guard_addition_pos();
CREATE TRIGGER ff_a02_addition_event AFTER UPDATE OF amount,status ON public.ff38_order_additions FOR EACH ROW EXECUTE FUNCTION ff_private.a02_record_addition_event();
CREATE TRIGGER ff_a02_late_addition_event AFTER UPDATE OF state ON public.ff52_late_addition_consent FOR EACH ROW EXECUTE FUNCTION ff_private.a02_record_addition_event();
REVOKE ALL ON FUNCTION public.ff52_late_driver_decide(uuid,boolean,text) FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION public.ff52_late_driver_decide(uuid,boolean,text) TO authenticated,service_role;
REVOKE ALL ON FUNCTION public.ff52_late_driver_pickup(uuid) FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION public.ff52_late_driver_pickup(uuid) TO authenticated,service_role;
REVOKE ALL ON FUNCTION public.ff52_late_cancel(uuid,text) FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION public.ff52_late_cancel(uuid,text) TO authenticated,service_role;
REVOKE ALL ON FUNCTION public.ff52_late_invoice(uuid,text) FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION public.ff52_late_invoice(uuid,text) TO authenticated,service_role;
