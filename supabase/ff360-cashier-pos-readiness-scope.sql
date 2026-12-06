-- D46/D65: existing cashier snapshot exposes only own assigned-desk POS readiness.
BEGIN;
SET LOCAL lock_timeout='5s';
DO $guard$
BEGIN
 IF md5(pg_get_functiondef('public.ff49_snapshot()'::regprocedure))<>'e10906b66f7d38e611c3cf257a7d56fd' OR to_regprocedure('ff_private.ff360_cashier_pos_readiness()') IS NOT NULL THEN RAISE EXCEPTION 'Cashier snapshot baseline changed';END IF;
END $guard$;
CREATE FUNCTION ff_private.ff360_cashier_pos_readiness()
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY INVOKER SET search_path TO ''
AS $fn$
DECLARE desk record; n bigint; g boolean; day date:=public.ff_business_date(statement_timestamp());
BEGIN
 IF current_user<>'postgres' OR auth.uid() IS NULL OR NOT public.ff_step12_session_valid() THEN RETURN NULL;END IF;
 SELECT d.code,d.branch_id INTO desk
 FROM public.ff_luxe_cashier_staff_desks sd
 JOIN public.ff_luxe_cashier_desks d ON d.code=sd.desk_code AND d.active
 JOIN public.ff_profiles p ON p.user_id=sd.user_id AND p.active AND p.role='cashier'
 WHERE sd.user_id=auth.uid() AND ff_private.ff360_is_operating_branch(d.branch_id) AND public.ff_has_branch(d.branch_id);
 IF NOT FOUND THEN RETURN NULL;END IF;
 SELECT count(*) INTO n FROM ff_private.ff360_cashbox_shifts s WHERE s.branch_id=desk.branch_id AND s.desk_code=desk.code AND s.cashier_id=auth.uid() AND s.business_date=day AND s.state='open' AND s.environment='development';
 SELECT EXISTS(SELECT 1 FROM ff_private.ff360_financial_dev_gate x WHERE x.singleton AND x.enabled AND x.acceptance_ref IS NOT NULL) INTO g;
 RETURN jsonb_build_object('schema_version',1,'scope','assigned_cashier_desk_only','mode','development_readiness_only','branch_id',desk.branch_id,'desk_code',desk.code,'business_day',day,'as_of',statement_timestamp(),'shift_status',CASE WHEN n=0 THEN 'not_open' WHEN n=1 THEN 'open' ELSE 'review_required' END,'financial_gate_enabled',g,'can_issue_invoice',false,'commercial_activation',false);
END $fn$;
REVOKE ALL ON FUNCTION ff_private.ff360_cashier_pos_readiness() FROM PUBLIC,anon,authenticated,service_role;
CREATE OR REPLACE FUNCTION public.ff49_snapshot()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare v_data jsonb;v_orders jsonb;v_role text;
begin
 v_data:=public.ff38_snapshot();
 v_role:=v_data->>'role';
 select coalesce(jsonb_agg(e.obj || jsonb_build_object(
   'customer_name',coalesce(m.customer_name,''),
   'channel',coalesce(m.channel,'phone'),
   'full_address',coalesce(m.full_address,e.obj->>'area'),
   'cashier_received_at',r.received_at,
   'external_invoice_ref',r.invoice_ref,
   'cashier_desk',coalesce(desk.code,''),
   'cashier_desk_name',coalesce(desk.label,''),
   'customer_service_name',coalesce(nullif(created_staff.display_name,''),'غير محدد'),
   'cashier_employee_name',coalesce(nullif(receiving_cashier.display_name,''),'بانتظار استلام الكاشير'),
   'customer_update',(SELECT jsonb_build_object('at',u.created_at,'fields',to_jsonb(u.changed_fields))
    FROM public.ff_order_customer_edits u WHERE u.order_id=o.id ORDER BY u.created_at DESC LIMIT 1)
 ) order by e.ord),'[]'::jsonb)
 into v_orders
 from jsonb_array_elements(coalesce(v_data->'orders','[]'::jsonb)) with ordinality e(obj,ord)
 left join public.ff49_order_details m on m.order_id=(e.obj->>'id')::uuid
 left join public.ff49_cashier_receipts r on r.order_id=(e.obj->>'id')::uuid
 left join public.ff_orders o on o.id=(e.obj->>'id')::uuid
 left join public.ff_profiles created_staff on created_staff.user_id=o.created_by
 left join public.ff_profiles receiving_cashier on receiving_cashier.user_id=coalesce(r.received_by,r.invoiced_by)
 left join public.ff_luxe_cashier_order_desks od on od.order_id=(e.obj->>'id')::uuid
 left join public.ff_luxe_cashier_desks desk on desk.code=od.desk_code
 where v_role<>'cashier'
   or not exists (select 1 from public.ff_luxe_cashier_staff_desks sd where sd.user_id=auth.uid())
   or od.order_id is null -- historical orders without routing remain available at their physical branch
   or exists (
    select 1 from public.ff_luxe_cashier_staff_desks sd
    where sd.user_id=auth.uid() and sd.desk_code=od.desk_code
   );
 v_data:=jsonb_set(v_data,'{orders}',v_orders,true);
 if v_role='cashier' then
  v_data:=jsonb_set(v_data,'{cashier_desk}',coalesce((
   select to_jsonb(d) from (
    select d.code,d.label,d.branch_id from public.ff_luxe_cashier_staff_desks sd
    join public.ff_luxe_cashier_desks d on d.code=sd.desk_code
    where sd.user_id=auth.uid()
   ) d
  ),'null'::jsonb),true);
 end if;

 -- Read-only readiness does not grant any financial or invoice operation.
 v_data:=v_data-'native_pos_readiness';
 if v_role='cashier' then
  v_data:=jsonb_set(v_data,'{native_pos_readiness}',coalesce(ff_private.ff360_cashier_pos_readiness(),'null'::jsonb),true);
 end if;
 if v_role in ('manager','customer_service') then
  v_data:=jsonb_set(v_data,'{offers}',coalesce((
   select jsonb_agg(e.obj||jsonb_build_object('driver_phone',nullif(btrim(d.phone),'')) order by e.ord)
   from jsonb_array_elements(coalesce(v_data->'offers','[]'::jsonb)) with ordinality e(obj,ord)
   left join public.ff_drivers d on d.id=(e.obj->>'driver_id')::uuid
    and d.branch_id=(e.obj->>'branch_id')::uuid and d.active
  ),'[]'::jsonb),true);
 end if;
 return v_data;
end;
$function$;
DO $verify$
BEGIN
 IF (SELECT proacl::text FROM pg_proc WHERE oid='public.ff49_snapshot()'::regprocedure)<>'{postgres=X/postgres,service_role=X/postgres,authenticated=X/postgres}' OR (SELECT proacl::text FROM pg_proc WHERE oid='ff_private.ff360_cashier_pos_readiness()'::regprocedure)<>'{postgres=X/postgres}' THEN RAISE EXCEPTION 'Unexpected ACL change';END IF;
END $verify$;
COMMIT;
