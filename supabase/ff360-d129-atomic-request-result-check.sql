BEGIN;
-- D129: read the existing idempotency receipt before retry; no new RPC grant or write path.
DO $guard$
DECLARE d text; patched text; old_acl aclitem[]; old_owner oid; old_vol "char"; old_def boolean; old_config text[];
BEGIN
 IF md5(pg_get_functiondef('public.ff_step12_session_valid()'::regprocedure))<>'ea261f02b342e146cb03a623fdb38f79' THEN RAISE EXCEPTION 'session predicate baseline changed';END IF;
 SELECT pg_get_functiondef(p.oid),p.proacl,p.proowner,p.provolatile,p.prosecdef,p.proconfig INTO d,old_acl,old_owner,old_vol,old_def,old_config FROM pg_proc p WHERE p.oid='public.ff27_submit(uuid,text,jsonb)'::regprocedure;
 IF md5(d)<>'186bc254f3fa6e250f9f1fc6f2d1ead7' THEN RAISE EXCEPTION 'atomic submit baseline changed';END IF;
 patched:=replace(d,'  expected_items_total numeric;','  expected_items_total numeric;'||chr(10)||'  status_kind text; prior_kind text; prior_branch uuid;');
 patched:=replace(patched,'if actor is null then raise exception ''تسجيل الدخول مطلوب'' using errcode=''42501''; end if;','if actor is null or public.ff_step12_session_valid() is distinct from true then raise exception ''جلسة غير صالحة'' using errcode=''42501''; end if;');
 patched:=replace(patched,'p_kind not in (''delivery'',''reservation'')','p_kind not in (''delivery'',''reservation'',''delivery_status'',''reservation_status'')');
 patched:=replace(patched,'  payload_hash := md5(p_kind||'':''||p_input::text);','  status_kind := case p_kind when ''delivery_status'' then ''delivery'' when ''reservation_status'' then ''reservation'' else p_kind end;'||chr(10)||'  payload_hash := md5(status_kind||'':''||p_input::text);');
 patched:=replace(patched,'  select * into prior from public.ff70_atomic_requests where actor_id=actor and request_id=p_request;',$insert$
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
  end if;$insert$);
 IF patched=d OR position('status_kind := case' in patched)=0 OR position('read is serialized with submission' in patched)=0 OR position('prior_branch uuid' in patched)=0 OR (length(patched)-length(replace(patched,'ff_step12_session_valid()','')))/length('ff_step12_session_valid()')<>2 THEN RAISE EXCEPTION 'atomic status patch incomplete';END IF;
 EXECUTE patched;
 IF NOT EXISTS(SELECT 1 FROM pg_proc p WHERE p.oid='public.ff27_submit(uuid,text,jsonb)'::regprocedure AND ROW(p.proacl,p.proowner,p.provolatile,p.prosecdef,p.proconfig) IS NOT DISTINCT FROM ROW(old_acl,old_owner,old_vol,old_def,old_config)) THEN RAISE EXCEPTION 'routine attributes changed';END IF;
END $guard$;
COMMIT;
