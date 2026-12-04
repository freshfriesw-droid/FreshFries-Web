-- F6 / Decision 71: fail closed on corrupt snapshots or incorrect active categories in tagged transaction rows.
-- Preserve existing untagged/manual workflow, permissions and historical data.
BEGIN;
CREATE OR REPLACE FUNCTION ff_private.ff360_validate_menu_rows(p_items jsonb, p_kind text)
 RETURNS integer
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare s jsonb; snapshot_digest text; at_source timestamptz; st text; e jsonb; o jsonb; mp record; n numeric; pr numeric; nm text; opt_id text; ref text; aid text; parent_count int; parent_opt text; parent_qty numeric; max_qty numeric; total_qty numeric; checked int:=0;
begin
 if p_kind is null or p_kind not in ('priced','addition','burger') then raise exception 'invalid menu scope' using errcode='22023';end if;
 if jsonb_typeof(p_items) is distinct from 'array' then raise exception 'invalid menu rows' using errcode='22023';end if;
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
   if mp.requires_meal then
    if ref is null or ref !~ '^FF360-[0-9a-f]{8}-[1-9][0-9]{0,2}$' or aid is null or not (mp.linked_addons ? aid) or s->'addonSkus'->>aid is distinct from mp.sku or coalesce(e->>'item_notes','') is distinct from 'إضافة مرتبطة '||ref then raise exception 'الإضافة غير مرتبطة بالوجبة الرسمية' using errcode='22023';end if;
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
DO $qa$
DECLARE row_data jsonb; addition_data jsonb; burger_data jsonb; id_m uuid; wrong uuid; original_category uuid; original_hash text; n int; v text;
BEGIN
 PERFORM 1 FROM ff_private.ff360_menu_sync_state WHERE singleton FOR UPDATE;
 SELECT snapshot_hash INTO STRICT original_hash FROM ff_private.ff360_menu_sync_state WHERE singleton;
 SELECT i.id,i.category_id,jsonb_build_array(jsonb_build_object('name',i.name,'qty',1,'price',i.price,'ff360_option_id',m.option_id,'ff360_sku',m.sku)),jsonb_build_array(jsonb_build_object('item_name',i.name,'quantity',1,'unit_price',i.price,'ff360_option_id',m.option_id,'ff360_sku',m.sku)) INTO STRICT id_m,original_category,row_data,addition_data FROM ff_private.ff360_menu_sync_map m JOIN public.ff_menu_items i ON i.id=m.luxe_item_id WHERE m.option_id='m1';
 SELECT jsonb_build_array(jsonb_build_object('id',i.id::text,'qty',1,'ff360_option_id',m.option_id,'ff360_sku',m.sku)) INTO STRICT burger_data FROM ff_private.ff360_menu_sync_map m JOIN public.ff_menu_items i ON i.id=m.luxe_item_id WHERE m.option_id='b1';
 SELECT id INTO STRICT wrong FROM public.ff_menu_categories WHERE name='المشروبات' AND active;
 IF ff_private.ff360_validate_menu_rows(row_data,'priced')<>1 OR ff_private.ff360_validate_menu_rows(addition_data,'addition')<>1 OR ff_private.ff360_validate_menu_rows(burger_data,'burger')<>1 OR ff_private.ff360_validate_menu_rows('[{"name":"manual","qty":1,"price":100}]'::jsonb,'priced')<>0 THEN RAISE EXCEPTION 'baseline validation failed'; END IF;
 BEGIN
 UPDATE public.ff_menu_items SET category_id=wrong WHERE id=id_m;
 BEGIN PERFORM ff_private.ff360_validate_menu_rows(row_data,'priced'); RAISE EXCEPTION 'wrong category accepted'; EXCEPTION WHEN SQLSTATE '22023' THEN GET STACKED DIAGNOSTICS v=MESSAGE_TEXT; IF v IS DISTINCT FROM 'الصنف غير متاح أو غير متزامن' THEN RAISE EXCEPTION 'unexpected message %',v;END IF; END;
 BEGIN PERFORM ff_private.ff360_validate_menu_rows(addition_data,'addition'); RAISE EXCEPTION 'wrong addition category accepted'; EXCEPTION WHEN SQLSTATE '22023' THEN GET STACKED DIAGNOSTICS v=MESSAGE_TEXT; IF v IS DISTINCT FROM 'الصنف غير متاح أو غير متزامن' THEN RAISE EXCEPTION 'unexpected message %',v;END IF; END;
 RAISE EXCEPTION USING ERRCODE='ZX001',MESSAGE='rollback fixture';
 EXCEPTION WHEN SQLSTATE 'ZX001' THEN NULL; END;
 BEGIN
 UPDATE ff_private.ff360_menu_sync_state SET snapshot_hash=repeat('0',64) WHERE singleton;
 BEGIN PERFORM ff_private.ff360_validate_menu_rows(row_data,'priced'); RAISE EXCEPTION 'bad hash accepted'; EXCEPTION WHEN SQLSTATE '22023' THEN GET STACKED DIAGNOSTICS v=MESSAGE_TEXT; IF v IS DISTINCT FROM 'المنيو المركزي غير متحقق؛ أعد المزامنة' THEN RAISE EXCEPTION 'unexpected message %',v;END IF;END;
 BEGIN PERFORM ff_private.ff360_validate_menu_rows(burger_data,'burger'); RAISE EXCEPTION 'bad hash accepted by burger'; EXCEPTION WHEN SQLSTATE '22023' THEN GET STACKED DIAGNOSTICS v=MESSAGE_TEXT; IF v IS DISTINCT FROM 'المنيو المركزي غير متحقق؛ أعد المزامنة' THEN RAISE EXCEPTION 'unexpected message %',v;END IF;END;
 RAISE EXCEPTION USING ERRCODE='ZX001',MESSAGE='rollback fixture';
 EXCEPTION WHEN SQLSTATE 'ZX001' THEN NULL; END;
 IF (SELECT category_id FROM public.ff_menu_items WHERE id=id_m) IS DISTINCT FROM original_category OR (SELECT snapshot_hash FROM ff_private.ff360_menu_sync_state WHERE singleton) IS DISTINCT FROM original_hash OR ff_private.ff360_menu_consistency()->>'consistent' IS DISTINCT FROM 'true' OR ff_private.ff360_validate_menu_rows(row_data,'priced')<>1 THEN RAISE EXCEPTION 'fixture rollback failed';END IF;
END $qa$;
COMMIT;
