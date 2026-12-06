-- F5/F12: existing catalog RPCs require live sessions; inactive offers stay manager-only.
BEGIN;
SET LOCAL lock_timeout='5s';
DO $guard$
BEGIN
 IF md5(pg_get_functiondef('ff49_catalog()'::regprocedure))<>'43ffb2e2ff3f08bdfc8ea8f61564c968' THEN RAISE EXCEPTION 'Baseline changed: ff49_catalog';END IF;
 IF md5(pg_get_functiondef('ff51_manager_catalog()'::regprocedure))<>'0489718105e8346e0accbafb1d6c6f8f' THEN RAISE EXCEPTION 'Baseline changed: ff51_manager_catalog';END IF;
 IF md5(pg_get_functiondef('ff51_offer_save(uuid,text,numeric,boolean)'::regprocedure))<>'019a2f334fded0571c2542988da5168d' THEN RAISE EXCEPTION 'Baseline changed: ff51_offer_save';END IF;
 IF md5(pg_get_functiondef('ff53_save_menu_image(uuid,text,text)'::regprocedure))<>'c95e542622e5f9563adf7121e0cfe332' THEN RAISE EXCEPTION 'Baseline changed: ff53_save_menu_image';END IF;
 IF md5(pg_get_functiondef('ff_a02_catalog_presentation(text,uuid,integer,text)'::regprocedure))<>'b2dfad78434abe2e5abe43058548d8e4' THEN RAISE EXCEPTION 'Baseline changed: ff_a02_catalog_presentation';END IF;
 IF md5(pg_get_functiondef('ff_save_catalog_parser_aliases(text,uuid,text[],text[])'::regprocedure))<>'48b677919b51222d323fb3141e4c290a' THEN RAISE EXCEPTION 'Baseline changed: ff_save_catalog_parser_aliases';END IF;
 IF (SELECT qual FROM pg_policies WHERE schemaname='public' AND tablename='ff_offers' AND policyname='ff_central_offers_read') IS DISTINCT FROM 'true' THEN RAISE EXCEPTION 'Offer read policy changed';END IF;
END $guard$;
ALTER POLICY ff_central_offers_read ON public.ff_offers USING (active);
CREATE OR REPLACE FUNCTION public.ff49_catalog()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
 IF NOT public.ff_step12_session_valid() OR NOT EXISTS(SELECT 1 FROM public.ff_profiles WHERE user_id=auth.uid() AND active=true)
 THEN RAISE EXCEPTION 'غير مصرح' USING ERRCODE='42501'; END IF;
 RETURN
 COALESCE((SELECT jsonb_agg(jsonb_build_object(
 'id',m.id,'name',m.name,'price',m.price,'category',c.name,'ff360_sku',(select min(mp.sku) from ff_private.ff360_menu_sync_map mp where mp.luxe_item_id=m.id),'ff360_options',(select coalesce(jsonb_agg(mp.option_id order by mp.option_id),'[]'::jsonb) from ff_private.ff360_menu_sync_map mp where mp.luxe_item_id=m.id),'kind','item','type','item',
 'parser_aliases',m.parser_aliases,'image_path',m.extra->>'image_path','image_version',m.extra->>'image_version',
 'card_style',coalesce(m.extra->>'card_style','standard'),'sort_order',m.sort_order)
 ORDER BY c.sort_order,m.sort_order,m.name)
 FROM public.ff_menu_items m JOIN public.ff_menu_categories c ON c.id=m.category_id WHERE m.active AND c.active),'[]'::jsonb)
 ||
 COALESCE((SELECT jsonb_agg(jsonb_build_object(
 'id',o.id,'name',o.name,'price',o.price,'category','العروض','kind','offer','type','offer',
 'parser_aliases',o.parser_aliases,'image_path',o.details->>'image_path','image_version',o.details->>'image_version',
 'card_style',coalesce(o.details->>'card_style','standard'),
 'sort_order',CASE WHEN o.details->>'sort_order' ~ '^[0-9]{1,5}$' THEN (o.details->>'sort_order')::integer ELSE 0 END)
 ORDER BY CASE WHEN o.details->>'sort_order' ~ '^[0-9]{1,5}$' THEN (o.details->>'sort_order')::integer ELSE 0 END,o.name)
 FROM public.ff_offers o WHERE o.active),'[]'::jsonb);
END $function$;
CREATE OR REPLACE FUNCTION public.ff51_manager_catalog()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
                         BEGIN
                          IF NOT public.ff_step12_session_valid() OR NOT EXISTS(SELECT 1 FROM public.ff_profiles WHERE user_id=auth.uid() AND role='manager' AND active) THEN
                            RAISE EXCEPTION 'المنيو والعروض للمدير العام فقط' USING ERRCODE='42501'; END IF;
                             RETURN jsonb_build_object(
                               'categories',(SELECT coalesce(jsonb_agg(to_jsonb(x) ORDER BY x.sort_order,x.name),'[]'::jsonb)
                                   FROM (SELECT id,name,active,sort_order FROM public.ff_menu_categories) x),
                                     'items',(SELECT coalesce(jsonb_agg(to_jsonb(x) ORDER BY x.sort_order,x.name),'[]'::jsonb)
                                         FROM (SELECT id,category_id,name,price,active,sort_order,parser_aliases,extra FROM public.ff_menu_items) x),
                                           'offers',(SELECT coalesce(jsonb_agg(to_jsonb(x) ORDER BY x.name),'[]'::jsonb)
                                               FROM (SELECT id,name,price,active,details,parser_aliases FROM public.ff_offers) x)
                                                );
                                                END $function$;
CREATE OR REPLACE FUNCTION public.ff51_offer_save(p_id uuid, p_name text, p_price numeric, p_active boolean)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
                                                                                 DECLARE v_id uuid;
                                                                                 BEGIN
                                                                                  IF NOT public.ff_step12_session_valid() OR NOT EXISTS(SELECT 1 FROM public.ff_profiles WHERE user_id=auth.uid() AND role='manager' AND active) THEN
                                                                                    RAISE EXCEPTION 'للمدير فقط' USING ERRCODE='42501'; END IF;
                                                                                     IF p_active IS NULL OR length(btrim(coalesce(p_name,''))) NOT BETWEEN 2 AND 120
                                                                                      OR p_price IS NULL OR p_price<0 OR p_price>1000000 OR p_price::text IN ('NaN','Infinity','-Infinity') OR round(p_price,2)<>p_price THEN RAISE EXCEPTION 'اسم العرض والسعر غير صالحين'; END IF;
                                                                                       IF p_id IS NULL THEN
                                                                                         INSERT INTO public.ff_offers(name,price,active) VALUES(btrim(p_name),p_price,p_active)
                                                                                           RETURNING id INTO v_id;
                                                                                            ELSE
                                                                                              UPDATE public.ff_offers SET name=btrim(p_name),price=p_price,active=p_active
                                                                                                WHERE id=p_id RETURNING id INTO v_id;
                                                                                                  IF v_id IS NULL THEN RAISE EXCEPTION 'العرض غير موجود'; END IF;
                                                                                                   END IF;
                                                                                                    RETURN jsonb_build_object('saved',true,'id',v_id);
                                                                                                    END $function$;
CREATE OR REPLACE FUNCTION public.ff53_save_menu_image(p_item uuid, p_path text, p_kind text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
                                                                              DECLARE v_rows integer;v_prefix text;
                                                                              BEGIN
                                                                               IF auth.uid() IS NULL OR NOT public.ff_step12_session_valid() OR NOT public.ff_is_manager()
                                                                                THEN RAISE EXCEPTION 'للمدير فقط' USING ERRCODE='42501'; END IF;
                                                                                 IF p_item IS NULL OR p_kind IS NULL OR p_kind NOT IN ('item','offer')
                                                                                  THEN RAISE EXCEPTION 'بيانات الصنف غير صحيحة'; END IF;
                                                                                   v_prefix:=CASE WHEN p_kind='offer' THEN 'offer/' ELSE 'menu/' END || p_item::text || '.';
                                                                                    IF p_path IS NULL OR left(p_path,length(v_prefix))<>v_prefix OR
                                                                                        substring(p_path from length(v_prefix)+1) !~* '^(png|jpg|jpeg|webp)$' OR length(p_path)>130
                                                                                         THEN RAISE EXCEPTION 'مسار الصورة غير صحيح'; END IF;
                                                                                          IF NOT EXISTS(SELECT 1 FROM storage.objects WHERE bucket_id='ff_menu_media' AND name=p_path)
                                                                                           THEN RAISE EXCEPTION 'ارفع الصورة إلى التخزين قبل اعتمادها'; END IF;
                                                                                            IF p_kind='offer' THEN
                                                                                              UPDATE public.ff_offers SET details=jsonb_set(jsonb_set(coalesce(details,'{}'::jsonb),
                                                                                                  '{image_path}',to_jsonb(p_path)), '{image_version}',to_jsonb(extract(epoch from now())::text)),
                                                                                                      updated_at=now() WHERE id=p_item;
                                                                                                       ELSE
                                                                                                         UPDATE public.ff_menu_items SET extra=jsonb_set(jsonb_set(coalesce(extra,'{}'::jsonb),
                                                                                                             '{image_path}',to_jsonb(p_path)), '{image_version}',to_jsonb(extract(epoch from now())::text)),
                                                                                                                 updated_at=now() WHERE id=p_item;
                                                                                                                  END IF;
                                                                                                                   GET DIAGNOSTICS v_rows=ROW_COUNT;
                                                                                                                    IF v_rows<>1 THEN RAISE EXCEPTION 'الصنف أو العرض غير موجود'; END IF;
                                                                                                                     RETURN jsonb_build_object('success',true,'path',p_path);
                                                                                                                     END $function$;
CREATE OR REPLACE FUNCTION public.ff_a02_catalog_presentation(p_kind text, p_id uuid, p_sort integer, p_card_style text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
 IF NOT public.ff_step12_session_valid() OR NOT EXISTS(SELECT 1 FROM public.ff_profiles WHERE user_id=auth.uid() AND active AND role='manager') THEN RAISE EXCEPTION 'للمدير فقط' USING ERRCODE='42501'; END IF;
 IF p_kind IS NULL OR p_kind NOT IN ('item','offer') OR p_sort IS NULL OR p_sort NOT BETWEEN 0 AND 99999
 OR p_card_style IS NULL OR p_card_style NOT IN ('standard','compact','large') THEN RAISE EXCEPTION 'إعدادات البطاقة غير صالحة' USING ERRCODE='22023';END IF;
 IF p_kind='item' THEN UPDATE public.ff_menu_items SET sort_order=p_sort,extra=coalesce(extra,'{}'::jsonb)||jsonb_build_object('card_style',p_card_style),updated_at=now() WHERE id=p_id;
 ELSE UPDATE public.ff_offers SET details=coalesce(details,'{}'::jsonb)||jsonb_build_object('sort_order',p_sort,'card_style',p_card_style),updated_at=now() WHERE id=p_id; END IF;
 IF NOT FOUND THEN RAISE EXCEPTION 'الصنف غير موجود' USING ERRCODE='22023';END IF;
 RETURN jsonb_build_object('saved',true,'id',p_id);
END $function$;
CREATE OR REPLACE FUNCTION public.ff_save_catalog_parser_aliases(p_kind text, p_id uuid, p_expected text[], p_aliases text[])
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
 if not public.ff_step12_session_valid() or not exists(select 1 from public.ff_profiles where user_id=auth.uid() and active and role='manager') then
  raise exception 'إدارة مرادفات المنيو للمدير العام' using errcode='42501'; end if;
 if p_aliases is not null and (cardinality(p_aliases)>100 or exists(
  select 1 from unnest(p_aliases) a where a is null or a<>trim(a) or length(a) not between 1 and 120 or a ~ '[[:cntrl:]|]'
 )) then raise exception 'راجع المرادفات: كل مرادف في سطر مستقل وبحد أقصى 120 حرفًا'; end if;
 if p_kind='item' then
  update public.ff_menu_items set parser_aliases=p_aliases where id=p_id and parser_aliases is not distinct from p_expected;
 elsif p_kind='offer' then
  update public.ff_offers set parser_aliases=p_aliases where id=p_id and parser_aliases is not distinct from p_expected;
 else raise exception 'نوع غير صحيح'; end if;
 if not found then raise exception 'تغيّرت المرادفات أو حُذف الصنف؛ حدّث المنيو وراجع التعديل'; end if;
 insert into public.ff_audit_log(actor_id,action,entity_type,entity_id,details)
 values(auth.uid(),'catalog_parser_aliases_changed',p_kind,p_id::text,jsonb_build_object('before',p_expected,'after',p_aliases));
end $function$;
DO $verify$
BEGIN
 IF (SELECT proacl::text FROM pg_proc WHERE oid='ff49_catalog()'::regprocedure)<>'{postgres=X/postgres,authenticated=X/postgres,service_role=X/postgres}' THEN RAISE EXCEPTION 'Grant changed: ff49_catalog';END IF;
 IF (SELECT proacl::text FROM pg_proc WHERE oid='ff51_manager_catalog()'::regprocedure)<>'{postgres=X/postgres,authenticated=X/postgres,service_role=X/postgres}' THEN RAISE EXCEPTION 'Grant changed: ff51_manager_catalog';END IF;
 IF (SELECT proacl::text FROM pg_proc WHERE oid='ff51_offer_save(uuid,text,numeric,boolean)'::regprocedure)<>'{postgres=X/postgres,authenticated=X/postgres,service_role=X/postgres}' THEN RAISE EXCEPTION 'Grant changed: ff51_offer_save';END IF;
 IF (SELECT proacl::text FROM pg_proc WHERE oid='ff53_save_menu_image(uuid,text,text)'::regprocedure)<>'{postgres=X/postgres,authenticated=X/postgres,service_role=X/postgres}' THEN RAISE EXCEPTION 'Grant changed: ff53_save_menu_image';END IF;
 IF (SELECT proacl::text FROM pg_proc WHERE oid='ff_a02_catalog_presentation(text,uuid,integer,text)'::regprocedure)<>'{postgres=X/postgres,authenticated=X/postgres,service_role=X/postgres}' THEN RAISE EXCEPTION 'Grant changed: ff_a02_catalog_presentation';END IF;
 IF (SELECT proacl::text FROM pg_proc WHERE oid='ff_save_catalog_parser_aliases(text,uuid,text[],text[])'::regprocedure)<>'{postgres=X/postgres,authenticated=X/postgres,service_role=X/postgres}' THEN RAISE EXCEPTION 'Grant changed: ff_save_catalog_parser_aliases';END IF;
 IF NOT (SELECT relrowsecurity FROM pg_class WHERE oid='public.ff_offers'::regclass) OR NOT EXISTS(SELECT 1 FROM pg_policies WHERE schemaname='public' AND tablename='ff_offers' AND policyname='ff_step12_current_session' AND permissive='RESTRICTIVE') THEN RAISE EXCEPTION 'RLS changed';END IF;
END $verify$;
COMMIT;
