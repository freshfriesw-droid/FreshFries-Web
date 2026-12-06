-- F5 safety boundary pending approved central activation lifecycle (D47/D52/D71).
-- Preserve legacy inactive draft administration (D12); no row data change or new grants.
BEGIN;
SET LOCAL lock_timeout='5s';
DO $guard$
BEGIN
 IF EXISTS(SELECT 1 FROM public.ff_offers WHERE active)
 OR (SELECT column_default FROM information_schema.columns WHERE table_schema='public' AND table_name='ff_offers' AND column_name='active') IS DISTINCT FROM 'true'
 OR to_regprocedure('ff_private.ff360_offer_activation_guard()') IS NOT NULL
 OR md5(pg_get_functiondef('public.ff51_offer_save(uuid,text,numeric,boolean)'::regprocedure))<>'019a2f334fded0571c2542988da5168d'
 OR to_regprocedure('ff_private.ff360_offer_mapping_preview(jsonb,jsonb,timestamptz)') IS NULL
 THEN RAISE EXCEPTION 'Offer activation baseline changed; reconcile before migration';END IF;
END $guard$;
ALTER TABLE public.ff_offers ALTER COLUMN active SET DEFAULT false;
CREATE FUNCTION ff_private.ff360_offer_activation_guard()
RETURNS trigger LANGUAGE plpgsql SECURITY INVOKER SET search_path TO ''
AS $guard$
BEGIN
 -- This is an explicit temporary development gate, not a replacement for offer approval.
 -- No row metadata, manager role, service role or direct INSERT may bypass it.
 -- Replace only when central registration, branch/window, add-on/image and sale validation are accepted.
 IF NEW.active IS DISTINCT FROM false THEN
  RAISE EXCEPTION 'تفعيل العرض متوقف لحين اكتمال الربط المعتمد والتحقق من صلاحيته؛ يمكن حفظه كمسودة غير نشطة'
   USING ERRCODE='23514';
 END IF;
 RETURN NEW;
END $guard$;
REVOKE ALL ON FUNCTION ff_private.ff360_offer_activation_guard() FROM PUBLIC,anon,authenticated,service_role;
CREATE TRIGGER ff360_offer_activation_guard
 BEFORE INSERT OR UPDATE ON public.ff_offers
 FOR EACH ROW EXECUTE FUNCTION ff_private.ff360_offer_activation_guard();
DO $verify$
BEGIN
 IF (SELECT proacl::text FROM pg_proc WHERE oid='ff_private.ff360_offer_activation_guard()'::regprocedure)<>'{postgres=X/postgres}'
 OR NOT (SELECT relrowsecurity FROM pg_class WHERE oid='public.ff_offers'::regclass)
 THEN RAISE EXCEPTION 'Offer ACL or RLS mismatch';END IF;
END $verify$;
COMMIT;
