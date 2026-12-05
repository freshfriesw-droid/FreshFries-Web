-- Extend the existing canonical guard. No new grants or public endpoints.
-- Deployment of retirement markers is restricted to independently approved source records.
-- No product IDs, prices, historical transactions or private data embedded here.
DO $migration$
DECLARE
 expected_definition text := $definition$CREATE OR REPLACE FUNCTION ff_private.ff360_guard_canonical_catalog()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE admin_context boolean := session_user='postgres' AND current_setting('role',true) IN ('none','postgres') AND auth.uid() IS NULL;
BEGIN
 IF admin_context THEN
  IF TG_OP='DELETE' THEN RETURN OLD; END IF;
  RETURN NEW;
 END IF;
 IF TG_RELID='public.ff_menu_items'::regclass THEN
  -- Historical identities are kept but cannot be edited or reactivated by application sessions.
  IF OLD.extra ? 'ff360_retired_reference' THEN
   RAISE EXCEPTION 'سجل تاريخي غير متاح؛ التعديل من المصدر المعتمد' USING ERRCODE='42501';
  END IF;
  IF TG_OP='UPDATE' THEN
   IF NEW.extra ? 'ff360_retired_reference' THEN
    RAISE EXCEPTION 'وسم الأرشفة خاص بالمصدر المعتمد' USING ERRCODE='42501';
   END IF;
  END IF;
  IF EXISTS(SELECT 1 FROM ff_private.ff360_menu_sync_map m WHERE m.luxe_item_id=OLD.id) THEN
   IF TG_OP='DELETE' THEN RAISE EXCEPTION 'الصنف مرتبط بالمنيو المركزي؛ التعديل من المصدر المعتمد' USING ERRCODE='42501'; END IF;
   IF ROW(NEW.id,NEW.category_id,NEW.name,NEW.price,NEW.active,NEW.sort_order,NEW.extra)
      IS DISTINCT FROM ROW(OLD.id,OLD.category_id,OLD.name,OLD.price,OLD.active,OLD.sort_order,OLD.extra) THEN
    RAISE EXCEPTION 'الصنف مرتبط بالمنيو المركزي؛ التعديل من المصدر المعتمد' USING ERRCODE='42501';
   END IF;
  END IF;
 ELSIF TG_RELID='public.ff_menu_categories'::regclass THEN
  IF EXISTS(SELECT 1 FROM public.ff_menu_items i JOIN ff_private.ff360_menu_sync_map m ON m.luxe_item_id=i.id WHERE i.category_id=OLD.id) THEN
   IF TG_OP='DELETE' THEN RAISE EXCEPTION 'القسم مرتبط بالمنيو المركزي' USING ERRCODE='42501'; END IF;
   IF ROW(NEW.id,NEW.name,NEW.active,NEW.sort_order) IS DISTINCT FROM ROW(OLD.id,OLD.name,OLD.active,OLD.sort_order) THEN
    RAISE EXCEPTION 'القسم مرتبط بالمنيو المركزي' USING ERRCODE='42501';
   END IF;
  END IF;
 ELSE RAISE EXCEPTION 'Invalid catalog guard target' USING ERRCODE='42501';
 END IF;
 IF TG_OP='DELETE' THEN RETURN OLD; END IF;
 RETURN NEW;
END $function$
$definition$;
 current_definition text;
BEGIN
 SELECT pg_get_functiondef('ff_private.ff360_guard_canonical_catalog()'::regprocedure) INTO current_definition;
 IF current_definition=expected_definition THEN RETURN; END IF;
 IF md5(current_definition)<>'6159902257163d08e3300152cf7e3d9c' THEN
  RAISE EXCEPTION 'Unexpected canonical catalog guard baseline; reconcile before applying';
 END IF;
 EXECUTE expected_definition;
 IF pg_get_functiondef('ff_private.ff360_guard_canonical_catalog()'::regprocedure)<>expected_definition THEN
  RAISE EXCEPTION 'Catalog guard definition mismatch';
 END IF;
END $migration$;
