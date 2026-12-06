-- F5: explicit registration of reference drafts, never activation or commercial publication.
-- No changes to the public menu contract, existing grants or real offer rows.
BEGIN;
SET LOCAL lock_timeout='5s';
DO $guard$
BEGIN
 IF md5(pg_get_functiondef('ff_private.ff360_offer_activation_guard()'::regprocedure))<>'5ee2dd35461f236210f8b0db87fd30a8'
 OR to_regprocedure('ff_private.ff360_register_offer_reference_draft(text,timestamptz,text)') IS NOT NULL
 OR EXISTS(SELECT 1 FROM public.ff_offers WHERE active OR details ? 'ff360_reference')
 THEN RAISE EXCEPTION 'Reference draft baseline changed';END IF;
END $guard$;
CREATE FUNCTION ff_private.ff360_offer_reference_admin()
RETURNS boolean LANGUAGE sql STABLE SECURITY INVOKER SET search_path TO ''
AS $fn$
 SELECT session_user='postgres' AND current_user='postgres' AND current_setting('role') IN ('none','postgres') AND auth.uid() IS NULL
$fn$;
REVOKE ALL ON FUNCTION ff_private.ff360_offer_reference_admin() FROM PUBLIC,anon,authenticated,service_role;
CREATE OR REPLACE FUNCTION ff_private.ff360_offer_activation_guard()
RETURNS trigger LANGUAGE plpgsql SECURITY INVOKER SET search_path TO ''
AS $fn$
BEGIN
 IF TG_OP='DELETE' THEN
  IF OLD.details ? 'ff360_reference' THEN RAISE EXCEPTION 'لا يمكن حذف مرجع العرض المركزي؛ تحفظ هويته للأرشفة' USING ERRCODE='23514';END IF;
  RETURN OLD;
 END IF;
 IF NEW.active IS DISTINCT FROM false THEN
  RAISE EXCEPTION 'تفعيل العرض متوقف لحين اكتمال الربط المعتمد والتحقق من صلاحيته؛ يمكن حفظه كمسودة غير نشطة' USING ERRCODE='23514';
 END IF;
 IF TG_OP='UPDATE' AND OLD.details ? 'ff360_reference' THEN
  IF NEW.details->'ff360_reference' IS DISTINCT FROM OLD.details->'ff360_reference' OR NEW.name IS DISTINCT FROM OLD.name OR NEW.price IS DISTINCT FROM OLD.price OR NEW.id IS DISTINCT FROM OLD.id OR NEW.details->'image_path' IS DISTINCT FROM OLD.details->'image_path' OR NEW.details->'image_version' IS DISTINCT FROM OLD.details->'image_version' THEN
   RAISE EXCEPTION 'بيانات العرض المرجعي محفوظة من المصدر المركزي' USING ERRCODE='23514';
  END IF;
 ELSIF NEW.details ? 'ff360_reference' THEN
  IF TG_OP<>'INSERT' OR session_user<>'postgres' OR current_user<>'postgres' OR current_setting('role') NOT IN ('none','postgres') OR auth.uid() IS NOT NULL THEN
   RAISE EXCEPTION 'تسجيل مرجع العرض عبر المسار الإداري الخاص فقط' USING ERRCODE='42501';
  END IF;
  IF jsonb_typeof(NEW.details->'ff360_reference') IS DISTINCT FROM 'object' OR coalesce(NEW.details#>>'{ff360_reference,sku}','') !~ '^FF-OFR-[0-9]{3,} OR NEW.details#>'{ff360_reference,activation_authorized}' IS DISTINCT FROM 'false'::jsonb THEN
   RAISE EXCEPTION 'Invalid reference metadata' USING ERRCODE='23514';
  END IF;
 END IF;
 RETURN NEW;
END $fn$;
CREATE TRIGGER ff360_offer_reference_archive_guard BEFORE DELETE ON public.ff_offers FOR EACH ROW EXECUTE FUNCTION ff_private.ff360_offer_activation_guard();
CREATE UNIQUE INDEX ff360_offer_reference_sku_unique ON public.ff_offers ((details#>>'{ff360_reference,sku}')) WHERE details ? 'ff360_reference';
-- Source timestamp and content hash are optimistic concurrency tokens, not an approval.
CREATE FUNCTION ff_private.ff360_register_offer_reference_draft(p_sku text,p_expected_source_at timestamptz,p_expected_hash text)
RETURNS jsonb LANGUAGE plpgsql SECURITY INVOKER SET search_path TO ''
AS $fn$
DECLARE st ff_private.ff360_menu_sync_state%ROWTYPE; c jsonb; h text; meta jsonb; existing public.ff_offers%ROWTYPE; v_id uuid;
BEGIN
 IF NOT ff_private.ff360_offer_reference_admin() THEN RAISE EXCEPTION 'Administrative registration only' USING ERRCODE='42501';END IF;
 IF p_sku IS NULL OR p_sku !~ '^FF-OFR-[0-9]{3,}$' OR length(p_sku)>40 OR p_expected_source_at IS NULL OR p_expected_hash IS NULL OR p_expected_hash !~ '^[0-9a-f]{64}$' THEN RAISE EXCEPTION 'Invalid reference identity' USING ERRCODE='22023';END IF;
 SELECT * INTO STRICT st FROM ff_private.ff360_menu_sync_state WHERE singleton FOR UPDATE;
 IF st.source_at IS DISTINCT FROM p_expected_source_at OR st.checked_at IS NULL OR st.source_at>clock_timestamp()+interval '1 minute' OR st.source_at<clock_timestamp()-interval '15 minutes' OR st.checked_at<clock_timestamp()-interval '15 minutes' OR st.last_status IS DISTINCT FROM 'known_products_synced_offers_need_mapping' OR ff_private.ff360_menu_consistency()->>'consistent' IS DISTINCT FROM 'true' THEN RAISE EXCEPTION 'Source stale or changed' USING ERRCODE='22023';END IF;
 IF st.offer_review#>'{mapping_preview,activation_authorized}' IS DISTINCT FROM 'false'::jsonb OR st.offer_review#>>'{mapping_preview,mode}' IS DISTINCT FROM 'reference_mapping_only' THEN RAISE EXCEPTION 'Invalid preview contract' USING ERRCODE='22023';END IF;
 SELECT value INTO c FROM jsonb_array_elements(st.offer_review#>'{mapping_preview,rows}') WHERE value->>'sku'=p_sku;
 IF NOT FOUND OR (SELECT count(*) FROM jsonb_array_elements(st.offer_review#>'{mapping_preview,rows}') WHERE value->>'sku'=p_sku)<>1 THEN RAISE EXCEPTION 'Reference missing or ambiguous' USING ERRCODE='22023';END IF;
 h:=encode(extensions.digest(c::text,'sha256'),'hex');
 IF h<>p_expected_hash OR c->>'status'<>'requires_review' OR c->'activation_authorized' IS DISTINCT FROM 'false'::jsonb OR c->>'id'<>'ofr_'||p_sku OR (c->>'starts_at')::timestamptz>clock_timestamp() OR (c->>'ends_at')::timestamptz<=clock_timestamp() THEN RAISE EXCEPTION 'Reference changed or outside validity window' USING ERRCODE='22023';END IF;
 IF length(btrim(c->>'name')) NOT BETWEEN 2 AND 120 OR (c->>'price')::numeric NOT BETWEEN 1 AND 1000000 THEN RAISE EXCEPTION 'Reference exceeds existing offer form contract' USING ERRCODE='22023';END IF;
 meta:=jsonb_build_object('schema_version',1,'id',c->>'id','sku',p_sku,'hash',h,'source_at',st.source_at,'starts_at',c->>'starts_at','ends_at',c->>'ends_at','branch_codes',c->'branch_codes','image_path',c->>'image_path','activation_authorized',false);
 SELECT * INTO existing FROM public.ff_offers WHERE details#>>'{ff360_reference,sku}'=p_sku FOR UPDATE;
 IF FOUND THEN
  IF existing.active OR existing.details#>>'{ff360_reference,hash}' IS DISTINCT FROM h OR existing.name IS DISTINCT FROM c->>'name' OR existing.price IS DISTINCT FROM (c->>'price')::numeric THEN RAISE EXCEPTION 'Existing reference differs; explicit reconciliation required' USING ERRCODE='23514';END IF;
  RETURN jsonb_build_object('id',existing.id,'status','already_registered','activation_authorized',false);
 END IF;
 IF EXISTS(SELECT 1 FROM public.ff_offers WHERE name=c->>'name') THEN RAISE EXCEPTION 'Existing manual draft conflicts; explicit reconciliation required' USING ERRCODE='23514';END IF;
 INSERT INTO public.ff_offers(name,price,active,details) VALUES(c->>'name',(c->>'price')::numeric,false,jsonb_build_object('ff360_reference',meta)) RETURNING id INTO v_id;
 RETURN jsonb_build_object('id',v_id,'status','registered_inactive','activation_authorized',false);
END $fn$;
REVOKE ALL ON FUNCTION ff_private.ff360_register_offer_reference_draft(text,timestamptz,text) FROM PUBLIC,anon,authenticated,service_role;
CREATE FUNCTION ff_private.ff360_offer_reference_status(p_id uuid,p_branch uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY INVOKER SET search_path TO ''
AS $fn$
DECLARE o public.ff_offers%ROWTYPE; m jsonb; st ff_private.ff360_menu_sync_state%ROWTYPE; c jsonb; code text; result text;
BEGIN
 IF NOT ff_private.ff360_offer_reference_admin() THEN RAISE EXCEPTION 'Administrative reference review only' USING ERRCODE='42501';END IF;
 SELECT * INTO o FROM public.ff_offers WHERE id=p_id;
 IF NOT FOUND THEN result:='not_found';
 ELSIF NOT (o.details ? 'ff360_reference') THEN result:='manual_draft';
 ELSE
  m:=o.details->'ff360_reference';
  SELECT b.code INTO code FROM public.ff_branches b WHERE b.id=p_branch AND b.active;
  IF code IS NULL OR NOT (m->'branch_codes' ? code) THEN result:='outside_branch';
  ELSIF (m->>'ends_at')::timestamptz<=statement_timestamp() THEN result:='expired';
  ELSIF (m->>'starts_at')::timestamptz>statement_timestamp() THEN result:='not_started';
  ELSE
   SELECT * INTO STRICT st FROM ff_private.ff360_menu_sync_state WHERE singleton;
   IF st.source_at IS NULL OR st.checked_at IS NULL OR st.source_at<statement_timestamp()-interval '15 minutes' OR st.checked_at<statement_timestamp()-interval '15 minutes' OR st.source_at>statement_timestamp()+interval '1 minute' OR st.last_status IS NULL OR st.last_status NOT IN ('known_products_synced','known_products_synced_offers_need_mapping') OR ff_private.ff360_menu_consistency()->>'consistent' IS DISTINCT FROM 'true' THEN result:='source_unavailable';
   ELSE
    SELECT value INTO c FROM jsonb_array_elements(st.offer_review#>'{mapping_preview,rows}') WHERE value->>'sku'=m->>'sku';
    IF NOT FOUND THEN result:='not_current_source';
    ELSIF encode(extensions.digest(c::text,'sha256'),'hex') IS DISTINCT FROM m->>'hash' THEN result:='reference_changed';
    ELSE result:='registered_requires_review';END IF;
   END IF;
  END IF;
 END IF;
 RETURN jsonb_build_object('status',result,'activation_authorized',false,'sellable',false);
END $fn$;
REVOKE ALL ON FUNCTION ff_private.ff360_offer_reference_status(uuid,uuid) FROM PUBLIC,anon,authenticated,service_role;
DO $verify$
BEGIN
 IF (SELECT proacl::text FROM pg_proc WHERE oid='ff_private.ff360_offer_activation_guard()'::regprocedure)<>'{postgres=X/postgres}' OR NOT (SELECT relrowsecurity FROM pg_class WHERE oid='public.ff_offers'::regclass) THEN RAISE EXCEPTION 'ACL or RLS changed';END IF;
END $verify$;
COMMIT;
 OR coalesce(NEW.details#>>'{ff360_reference,hash}','') !~ '^[0-9a-f]{64} OR NEW.details#>'{ff360_reference,activation_authorized}' IS DISTINCT FROM 'false'::jsonb THEN
   RAISE EXCEPTION 'Invalid reference metadata' USING ERRCODE='23514';
  END IF;
 END IF;
 RETURN NEW;
END $fn$;
CREATE TRIGGER ff360_offer_reference_archive_guard BEFORE DELETE ON public.ff_offers FOR EACH ROW EXECUTE FUNCTION ff_private.ff360_offer_activation_guard();
CREATE UNIQUE INDEX ff360_offer_reference_sku_unique ON public.ff_offers ((details#>>'{ff360_reference,sku}')) WHERE details ? 'ff360_reference';
-- Source timestamp and content hash are optimistic concurrency tokens, not an approval.
CREATE FUNCTION ff_private.ff360_register_offer_reference_draft(p_sku text,p_expected_source_at timestamptz,p_expected_hash text)
RETURNS jsonb LANGUAGE plpgsql SECURITY INVOKER SET search_path TO ''
AS $fn$
DECLARE st ff_private.ff360_menu_sync_state%ROWTYPE; c jsonb; h text; meta jsonb; existing public.ff_offers%ROWTYPE; v_id uuid;
BEGIN
 IF NOT ff_private.ff360_offer_reference_admin() THEN RAISE EXCEPTION 'Administrative registration only' USING ERRCODE='42501';END IF;
 IF p_sku IS NULL OR p_sku !~ '^FF-OFR-[0-9]{3,}$' OR length(p_sku)>40 OR p_expected_source_at IS NULL OR p_expected_hash IS NULL OR p_expected_hash !~ '^[0-9a-f]{64}$' THEN RAISE EXCEPTION 'Invalid reference identity' USING ERRCODE='22023';END IF;
 SELECT * INTO STRICT st FROM ff_private.ff360_menu_sync_state WHERE singleton FOR UPDATE;
 IF st.source_at IS DISTINCT FROM p_expected_source_at OR st.source_at>clock_timestamp()+interval '1 minute' OR st.source_at<clock_timestamp()-interval '15 minutes' OR st.checked_at<clock_timestamp()-interval '15 minutes' OR st.last_status<>'known_products_synced_offers_need_mapping' OR ff_private.ff360_menu_consistency()->>'consistent' IS DISTINCT FROM 'true' THEN RAISE EXCEPTION 'Source stale or changed' USING ERRCODE='22023';END IF;
 IF st.offer_review#>'{mapping_preview,activation_authorized}' IS DISTINCT FROM 'false'::jsonb OR st.offer_review#>>'{mapping_preview,mode}' IS DISTINCT FROM 'reference_mapping_only' THEN RAISE EXCEPTION 'Invalid preview contract' USING ERRCODE='22023';END IF;
 SELECT value INTO c FROM jsonb_array_elements(st.offer_review#>'{mapping_preview,rows}') WHERE value->>'sku'=p_sku;
 IF NOT FOUND OR (SELECT count(*) FROM jsonb_array_elements(st.offer_review#>'{mapping_preview,rows}') WHERE value->>'sku'=p_sku)<>1 THEN RAISE EXCEPTION 'Reference missing or ambiguous' USING ERRCODE='22023';END IF;
 h:=encode(extensions.digest(c::text,'sha256'),'hex');
 IF h<>p_expected_hash OR c->>'status'<>'requires_review' OR c->'activation_authorized' IS DISTINCT FROM 'false'::jsonb OR c->>'id'<>'ofr_'||p_sku OR (c->>'starts_at')::timestamptz>clock_timestamp() OR (c->>'ends_at')::timestamptz<=clock_timestamp() THEN RAISE EXCEPTION 'Reference changed or outside validity window' USING ERRCODE='22023';END IF;
 IF length(btrim(c->>'name')) NOT BETWEEN 2 AND 120 OR (c->>'price')::numeric NOT BETWEEN 1 AND 1000000 THEN RAISE EXCEPTION 'Reference exceeds existing offer form contract' USING ERRCODE='22023';END IF;
 meta:=jsonb_build_object('schema_version',1,'id',c->>'id','sku',p_sku,'hash',h,'source_at',st.source_at,'starts_at',c->>'starts_at','ends_at',c->>'ends_at','branch_codes',c->'branch_codes','image_path',c->>'image_path','activation_authorized',false);
 SELECT * INTO existing FROM public.ff_offers WHERE details#>>'{ff360_reference,sku}'=p_sku FOR UPDATE;
 IF FOUND THEN
  IF existing.active OR existing.details#>>'{ff360_reference,hash}' IS DISTINCT FROM h OR existing.name IS DISTINCT FROM c->>'name' OR existing.price IS DISTINCT FROM (c->>'price')::numeric THEN RAISE EXCEPTION 'Existing reference differs; explicit reconciliation required' USING ERRCODE='23514';END IF;
  RETURN jsonb_build_object('id',existing.id,'status','already_registered','activation_authorized',false);
 END IF;
 IF EXISTS(SELECT 1 FROM public.ff_offers WHERE name=c->>'name') THEN RAISE EXCEPTION 'Existing manual draft conflicts; explicit reconciliation required' USING ERRCODE='23514';END IF;
 INSERT INTO public.ff_offers(name,price,active,details) VALUES(c->>'name',(c->>'price')::numeric,false,jsonb_build_object('ff360_reference',meta)) RETURNING id INTO v_id;
 RETURN jsonb_build_object('id',v_id,'status','registered_inactive','activation_authorized',false);
END $fn$;
REVOKE ALL ON FUNCTION ff_private.ff360_register_offer_reference_draft(text,timestamptz,text) FROM PUBLIC,anon,authenticated,service_role;
CREATE FUNCTION ff_private.ff360_offer_reference_status(p_id uuid,p_branch uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY INVOKER SET search_path TO ''
AS $fn$
DECLARE o public.ff_offers%ROWTYPE; m jsonb; st ff_private.ff360_menu_sync_state%ROWTYPE; c jsonb; code text; result text;
BEGIN
 IF NOT ff_private.ff360_offer_reference_admin() THEN RAISE EXCEPTION 'Administrative reference review only' USING ERRCODE='42501';END IF;
 SELECT * INTO o FROM public.ff_offers WHERE id=p_id;
 IF NOT FOUND THEN result:='not_found';
 ELSIF NOT (o.details ? 'ff360_reference') THEN result:='manual_draft';
 ELSE
  m:=o.details->'ff360_reference';
  SELECT b.code INTO code FROM public.ff_branches b WHERE b.id=p_branch AND b.active;
  IF code IS NULL OR NOT (m->'branch_codes' ? code) THEN result:='outside_branch';
  ELSIF (m->>'ends_at')::timestamptz<=statement_timestamp() THEN result:='expired';
  ELSIF (m->>'starts_at')::timestamptz>statement_timestamp() THEN result:='not_started';
  ELSE
   SELECT * INTO STRICT st FROM ff_private.ff360_menu_sync_state WHERE singleton;
   IF st.source_at<statement_timestamp()-interval '15 minutes' OR st.checked_at<statement_timestamp()-interval '15 minutes' OR st.source_at>statement_timestamp()+interval '1 minute' OR st.last_status NOT IN ('known_products_synced','known_products_synced_offers_need_mapping') OR ff_private.ff360_menu_consistency()->>'consistent' IS DISTINCT FROM 'true' THEN result:='source_unavailable';
   ELSE
    SELECT value INTO c FROM jsonb_array_elements(st.offer_review#>'{mapping_preview,rows}') WHERE value->>'sku'=m->>'sku';
    IF NOT FOUND THEN result:='not_current_source';
    ELSIF encode(extensions.digest(c::text,'sha256'),'hex') IS DISTINCT FROM m->>'hash' THEN result:='reference_changed';
    ELSE result:='registered_requires_review';END IF;
   END IF;
  END IF;
 END IF;
 RETURN jsonb_build_object('status',result,'activation_authorized',false,'sellable',false);
END $fn$;
REVOKE ALL ON FUNCTION ff_private.ff360_offer_reference_status(uuid,uuid) FROM PUBLIC,anon,authenticated,service_role;
DO $verify$
BEGIN
 IF (SELECT proacl::text FROM pg_proc WHERE oid='ff_private.ff360_offer_activation_guard()'::regprocedure)<>'{postgres=X/postgres}' OR NOT (SELECT relrowsecurity FROM pg_class WHERE oid='public.ff_offers'::regclass) THEN RAISE EXCEPTION 'ACL or RLS changed';END IF;
END $verify$;
COMMIT;
 OR NEW.details#>'{ff360_reference,activation_authorized}' IS DISTINCT FROM 'false'::jsonb THEN
   RAISE EXCEPTION 'Invalid reference metadata' USING ERRCODE='23514';
  END IF;
 END IF;
 RETURN NEW;
END $fn$;
CREATE TRIGGER ff360_offer_reference_archive_guard BEFORE DELETE ON public.ff_offers FOR EACH ROW EXECUTE FUNCTION ff_private.ff360_offer_activation_guard();
CREATE UNIQUE INDEX ff360_offer_reference_sku_unique ON public.ff_offers ((details#>>'{ff360_reference,sku}')) WHERE details ? 'ff360_reference';
-- Source timestamp and content hash are optimistic concurrency tokens, not an approval.
CREATE FUNCTION ff_private.ff360_register_offer_reference_draft(p_sku text,p_expected_source_at timestamptz,p_expected_hash text)
RETURNS jsonb LANGUAGE plpgsql SECURITY INVOKER SET search_path TO ''
AS $fn$
DECLARE st ff_private.ff360_menu_sync_state%ROWTYPE; c jsonb; h text; meta jsonb; existing public.ff_offers%ROWTYPE; v_id uuid;
BEGIN
 IF NOT ff_private.ff360_offer_reference_admin() THEN RAISE EXCEPTION 'Administrative registration only' USING ERRCODE='42501';END IF;
 IF p_sku IS NULL OR p_sku !~ '^FF-OFR-[0-9]{3,}$' OR length(p_sku)>40 OR p_expected_source_at IS NULL OR p_expected_hash IS NULL OR p_expected_hash !~ '^[0-9a-f]{64}$' THEN RAISE EXCEPTION 'Invalid reference identity' USING ERRCODE='22023';END IF;
 SELECT * INTO STRICT st FROM ff_private.ff360_menu_sync_state WHERE singleton FOR UPDATE;
 IF st.source_at IS DISTINCT FROM p_expected_source_at OR st.source_at>clock_timestamp()+interval '1 minute' OR st.source_at<clock_timestamp()-interval '15 minutes' OR st.checked_at<clock_timestamp()-interval '15 minutes' OR st.last_status<>'known_products_synced_offers_need_mapping' OR ff_private.ff360_menu_consistency()->>'consistent' IS DISTINCT FROM 'true' THEN RAISE EXCEPTION 'Source stale or changed' USING ERRCODE='22023';END IF;
 IF st.offer_review#>'{mapping_preview,activation_authorized}' IS DISTINCT FROM 'false'::jsonb OR st.offer_review#>>'{mapping_preview,mode}' IS DISTINCT FROM 'reference_mapping_only' THEN RAISE EXCEPTION 'Invalid preview contract' USING ERRCODE='22023';END IF;
 SELECT value INTO c FROM jsonb_array_elements(st.offer_review#>'{mapping_preview,rows}') WHERE value->>'sku'=p_sku;
 IF NOT FOUND OR (SELECT count(*) FROM jsonb_array_elements(st.offer_review#>'{mapping_preview,rows}') WHERE value->>'sku'=p_sku)<>1 THEN RAISE EXCEPTION 'Reference missing or ambiguous' USING ERRCODE='22023';END IF;
 h:=encode(extensions.digest(c::text,'sha256'),'hex');
 IF h<>p_expected_hash OR c->>'status'<>'requires_review' OR c->'activation_authorized' IS DISTINCT FROM 'false'::jsonb OR c->>'id'<>'ofr_'||p_sku OR (c->>'starts_at')::timestamptz>clock_timestamp() OR (c->>'ends_at')::timestamptz<=clock_timestamp() THEN RAISE EXCEPTION 'Reference changed or outside validity window' USING ERRCODE='22023';END IF;
 IF length(btrim(c->>'name')) NOT BETWEEN 2 AND 120 OR (c->>'price')::numeric NOT BETWEEN 1 AND 1000000 THEN RAISE EXCEPTION 'Reference exceeds existing offer form contract' USING ERRCODE='22023';END IF;
 meta:=jsonb_build_object('schema_version',1,'id',c->>'id','sku',p_sku,'hash',h,'source_at',st.source_at,'starts_at',c->>'starts_at','ends_at',c->>'ends_at','branch_codes',c->'branch_codes','image_path',c->>'image_path','activation_authorized',false);
 SELECT * INTO existing FROM public.ff_offers WHERE details#>>'{ff360_reference,sku}'=p_sku FOR UPDATE;
 IF FOUND THEN
  IF existing.active OR existing.details#>>'{ff360_reference,hash}' IS DISTINCT FROM h OR existing.name IS DISTINCT FROM c->>'name' OR existing.price IS DISTINCT FROM (c->>'price')::numeric THEN RAISE EXCEPTION 'Existing reference differs; explicit reconciliation required' USING ERRCODE='23514';END IF;
  RETURN jsonb_build_object('id',existing.id,'status','already_registered','activation_authorized',false);
 END IF;
 IF EXISTS(SELECT 1 FROM public.ff_offers WHERE name=c->>'name') THEN RAISE EXCEPTION 'Existing manual draft conflicts; explicit reconciliation required' USING ERRCODE='23514';END IF;
 INSERT INTO public.ff_offers(name,price,active,details) VALUES(c->>'name',(c->>'price')::numeric,false,jsonb_build_object('ff360_reference',meta)) RETURNING id INTO v_id;
 RETURN jsonb_build_object('id',v_id,'status','registered_inactive','activation_authorized',false);
END $fn$;
REVOKE ALL ON FUNCTION ff_private.ff360_register_offer_reference_draft(text,timestamptz,text) FROM PUBLIC,anon,authenticated,service_role;
CREATE FUNCTION ff_private.ff360_offer_reference_status(p_id uuid,p_branch uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY INVOKER SET search_path TO ''
AS $fn$
DECLARE o public.ff_offers%ROWTYPE; m jsonb; st ff_private.ff360_menu_sync_state%ROWTYPE; c jsonb; code text; result text;
BEGIN
 IF NOT ff_private.ff360_offer_reference_admin() THEN RAISE EXCEPTION 'Administrative reference review only' USING ERRCODE='42501';END IF;
 SELECT * INTO o FROM public.ff_offers WHERE id=p_id;
 IF NOT FOUND THEN result:='not_found';
 ELSIF NOT (o.details ? 'ff360_reference') THEN result:='manual_draft';
 ELSE
  m:=o.details->'ff360_reference';
  SELECT b.code INTO code FROM public.ff_branches b WHERE b.id=p_branch AND b.active;
  IF code IS NULL OR NOT (m->'branch_codes' ? code) THEN result:='outside_branch';
  ELSIF (m->>'ends_at')::timestamptz<=statement_timestamp() THEN result:='expired';
  ELSIF (m->>'starts_at')::timestamptz>statement_timestamp() THEN result:='not_started';
  ELSE
   SELECT * INTO STRICT st FROM ff_private.ff360_menu_sync_state WHERE singleton;
   IF st.source_at<statement_timestamp()-interval '15 minutes' OR st.checked_at<statement_timestamp()-interval '15 minutes' OR st.source_at>statement_timestamp()+interval '1 minute' OR st.last_status NOT IN ('known_products_synced','known_products_synced_offers_need_mapping') OR ff_private.ff360_menu_consistency()->>'consistent' IS DISTINCT FROM 'true' THEN result:='source_unavailable';
   ELSE
    SELECT value INTO c FROM jsonb_array_elements(st.offer_review#>'{mapping_preview,rows}') WHERE value->>'sku'=m->>'sku';
    IF NOT FOUND THEN result:='not_current_source';
    ELSIF encode(extensions.digest(c::text,'sha256'),'hex') IS DISTINCT FROM m->>'hash' THEN result:='reference_changed';
    ELSE result:='registered_requires_review';END IF;
   END IF;
  END IF;
 END IF;
 RETURN jsonb_build_object('status',result,'activation_authorized',false,'sellable',false);
END $fn$;
REVOKE ALL ON FUNCTION ff_private.ff360_offer_reference_status(uuid,uuid) FROM PUBLIC,anon,authenticated,service_role;
DO $verify$
BEGIN
 IF (SELECT proacl::text FROM pg_proc WHERE oid='ff_private.ff360_offer_activation_guard()'::regprocedure)<>'{postgres=X/postgres}' OR NOT (SELECT relrowsecurity FROM pg_class WHERE oid='public.ff_offers'::regclass) THEN RAISE EXCEPTION 'ACL or RLS changed';END IF;
END $verify$;
COMMIT;
