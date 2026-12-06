-- F5/F12: complete session validation for the remaining catalog mutation RPCs.
BEGIN;
SET LOCAL lock_timeout='5s';
DO $guard$
BEGIN
 IF md5(pg_get_functiondef('public.ff51_catalog_save_item(uuid, text, text, numeric)'::regprocedure))<>'87e4618f6b98fa69b4eed29ecd0fc458' THEN RAISE EXCEPTION 'Catalog baseline changed';END IF;
 IF md5(pg_get_functiondef('public.ff51_catalog_toggle(uuid, boolean)'::regprocedure))<>'b44d19df5d7c46a2fc25da7e943892a2' THEN RAISE EXCEPTION 'Catalog baseline changed';END IF;
END $guard$;
CREATE OR REPLACE FUNCTION public.ff51_catalog_save_item(p_id uuid, p_category text, p_name text, p_price numeric)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
                                                 DECLARE v_cat uuid;v_item uuid;
                                                 BEGIN
                                                  IF NOT public.ff_step12_session_valid() OR NOT EXISTS(SELECT 1 FROM public.ff_profiles WHERE user_id=auth.uid() AND role='manager' AND active) THEN
                                                    RAISE EXCEPTION 'للمدير فقط' USING ERRCODE='42501'; END IF;
                                                     IF length(btrim(coalesce(p_category,''))) NOT BETWEEN 2 AND 80
                                                      OR length(btrim(coalesce(p_name,''))) NOT BETWEEN 2 AND 120
                                                       OR p_price IS NULL OR p_price<0 OR p_price>1000000 OR p_price::text IN ('NaN','Infinity','-Infinity') OR round(p_price,2)<>p_price THEN
                                                         RAISE EXCEPTION 'اسم القسم والصنف والسعر غير صالحين'; END IF;
                                                          INSERT INTO public.ff_menu_categories(name,active)
                                                           VALUES(btrim(p_category),true)
                                                            ON CONFLICT(name) DO UPDATE SET active=true RETURNING id INTO v_cat;
                                                             IF p_id IS NULL THEN
                                                               INSERT INTO public.ff_menu_items(category_id,name,price,active)
                                                                 VALUES(v_cat,btrim(p_name),p_price,true) RETURNING id INTO v_item;
                                                                  ELSE
                                                                    UPDATE public.ff_menu_items SET category_id=v_cat,name=btrim(p_name),price=p_price,
                                                                       updated_at=now() WHERE id=p_id RETURNING id INTO v_item;
                                                                         IF v_item IS NULL THEN RAISE EXCEPTION 'الصنف المطلوب غير موجود'; END IF;
                                                                          END IF;
                                                                           RETURN jsonb_build_object('saved',true,'id',v_item);
                                                                           END $function$;
CREATE OR REPLACE FUNCTION public.ff51_catalog_toggle(p_id uuid, p_active boolean)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
                                                                           BEGIN
                                                                            IF NOT public.ff_step12_session_valid() OR NOT EXISTS(SELECT 1 FROM public.ff_profiles WHERE user_id=auth.uid() AND role='manager' AND active) THEN
                                                                              RAISE EXCEPTION 'للمدير فقط' USING ERRCODE='42501'; END IF;
                                                                               UPDATE public.ff_menu_items SET active=p_active,updated_at=now() WHERE id=p_id;
                                                                                IF NOT FOUND THEN RAISE EXCEPTION 'الصنف غير موجود'; END IF;
                                                                                 RETURN jsonb_build_object('saved',true);
                                                                                 END $function$;
DO $verify$
BEGIN
 IF (SELECT proacl::text FROM pg_proc WHERE oid='public.ff51_catalog_save_item(uuid, text, text, numeric)'::regprocedure)<>'{postgres=X/postgres,authenticated=X/postgres,service_role=X/postgres}' THEN RAISE EXCEPTION 'Grant changed';END IF;
 IF (SELECT proacl::text FROM pg_proc WHERE oid='public.ff51_catalog_toggle(uuid, boolean)'::regprocedure)<>'{postgres=X/postgres,authenticated=X/postgres,service_role=X/postgres}' THEN RAISE EXCEPTION 'Grant changed';END IF;
END $verify$;
COMMIT;
