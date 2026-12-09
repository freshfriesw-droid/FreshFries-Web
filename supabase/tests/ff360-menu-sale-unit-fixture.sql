-- Disposable PostgreSQL only; source option identities/units, synthetic prices/names and stubbed offer previews.
DO $$ BEGIN IF current_database()<>'ff360_qa' THEN RAISE EXCEPTION 'disposable QA database required';END IF;END $$;
CREATE SCHEMA ff_private; CREATE SCHEMA extensions; CREATE EXTENSION pgcrypto WITH SCHEMA extensions;
CREATE ROLE anon NOLOGIN; CREATE ROLE authenticated NOLOGIN; CREATE ROLE service_role NOLOGIN;
CREATE TABLE ff_private.ff360_financial_dev_gate(enabled boolean); INSERT INTO ff_private.ff360_financial_dev_gate VALUES(false);
CREATE TABLE ff_private.ff360_gl_dev_gate(enabled boolean); INSERT INTO ff_private.ff360_gl_dev_gate VALUES(false);
CREATE TABLE ff_private.ff360_inventory_dev_gate(enabled boolean); INSERT INTO ff_private.ff360_inventory_dev_gate VALUES(false);
CREATE TABLE ff_private.ff360_menu_sync_state(singleton boolean PRIMARY KEY, snapshot jsonb,snapshot_hash text,source_at timestamptz,checked_at timestamptz,last_status text,updated_items integer,unmapped_offers integer,offer_review jsonb);
INSERT INTO ff_private.ff360_menu_sync_state(singleton) VALUES(true);
CREATE TABLE public.ff_menu_categories(id uuid PRIMARY KEY,name text,active boolean);
CREATE TABLE public.ff_menu_items(id uuid PRIMARY KEY,category_id uuid REFERENCES public.ff_menu_categories,price numeric,active boolean,updated_at timestamptz);
CREATE TABLE ff_private.ff360_menu_sync_map(option_id text PRIMARY KEY,sku text,luxe_item_id uuid REFERENCES public.ff_menu_items,requires_meal boolean,linked_addons jsonb);
CREATE TABLE ff_private.qa_units(payload jsonb);
INSERT INTO ff_private.qa_units SELECT x FROM jsonb_array_elements('[{"sku":"FF-ADD-001","unit":null,"option_id":"a1","linkAddonIds":["extra_chicken"],"requiresMeal":true},{"sku":"FF-ADD-005","unit":null,"option_id":"a10","linkAddonIds":[],"requiresMeal":false},{"sku":"FF-ADD-006","unit":null,"option_id":"a11","linkAddonIds":[],"requiresMeal":false},{"sku":"FF-ADD-007","unit":null,"option_id":"a12","linkAddonIds":[],"requiresMeal":false},{"sku":"FF-ADD-008","unit":null,"option_id":"a13","linkAddonIds":[],"requiresMeal":false},{"sku":"FF-ADD-009","unit":null,"option_id":"a14","linkAddonIds":[],"requiresMeal":false},{"sku":"FF-ADD-002","unit":null,"option_id":"a2","linkAddonIds":["extra_fries"],"requiresMeal":true},{"sku":"FF-ADD-003","unit":null,"option_id":"a3","linkAddonIds":["extra_smash"],"requiresMeal":true},{"sku":"FF-ADD-005","unit":null,"option_id":"a4","linkAddonIds":["extra_cheese"],"requiresMeal":true},{"sku":"FF-ADD-004","unit":null,"option_id":"a5","linkAddonIds":["extra_sauce_cheese"],"requiresMeal":true},{"sku":"FF-ADD-010","unit":null,"option_id":"a6","linkAddonIds":["cheddar_slice","cheddar_slice_double"],"requiresMeal":true},{"sku":"FF-ADD-006","unit":null,"option_id":"a7","linkAddonIds":["ketchup"],"requiresMeal":true},{"sku":"FF-ADD-007","unit":null,"option_id":"a8","linkAddonIds":["hot_sauce"],"requiresMeal":true},{"sku":"FF-ADD-004","unit":null,"option_id":"a9","linkAddonIds":[],"requiresMeal":false},{"sku":"FF-BG-001","unit":"وجبة","option_id":"b1","linkAddonIds":[],"requiresMeal":false},{"sku":"FF-BG-002","unit":"وجبة","option_id":"b2","linkAddonIds":[],"requiresMeal":false},{"sku":"FF-BG-003","unit":"وجبة","option_id":"b3","linkAddonIds":[],"requiresMeal":false},{"sku":"FF-BG-004","unit":"وجبة","option_id":"b4","linkAddonIds":[],"requiresMeal":false},{"sku":"FF-DR-001","unit":null,"option_id":"d1","linkAddonIds":[],"requiresMeal":false},{"sku":"FF-DR-002","unit":null,"option_id":"d2","linkAddonIds":[],"requiresMeal":false},{"sku":"FF-MN-001","unit":"وجبة","option_id":"m1","linkAddonIds":[],"requiresMeal":false},{"sku":"FF-MN-002","unit":"وجبة","option_id":"m2","linkAddonIds":[],"requiresMeal":false},{"sku":"FF-MN-003","unit":"وجبة","option_id":"m3","linkAddonIds":[],"requiresMeal":false},{"sku":"FF-MN-004","unit":"وجبة","option_id":"m4","linkAddonIds":[],"requiresMeal":false},{"sku":"FF-MN-005","unit":"وجبة","option_id":"m5","linkAddonIds":[],"requiresMeal":false},{"sku":"FF-MN-006","unit":"وجبة","option_id":"m6","linkAddonIds":[],"requiresMeal":false},{"sku":"FF-MN-007","unit":"وجبة","option_id":"m7","linkAddonIds":[],"requiresMeal":false},{"sku":"FF-SM-001","unit":"حبة","option_id":"s1","linkAddonIds":[],"requiresMeal":false},{"sku":"FF-SM-002","unit":"حبة","option_id":"s2","linkAddonIds":[],"requiresMeal":false},{"sku":"FF-SM-003","unit":"حبة","option_id":"s3","linkAddonIds":[],"requiresMeal":false}]'::jsonb) x;
INSERT INTO public.ff_menu_categories SELECT md5(k)::uuid,n,true FROM (VALUES ('MN','الوجبات الرئيسية'),('BG','البرجر'),('SM','السمبوسة'),('DR','المشروبات'),('ADD','الإضافات')) v(k,n);
INSERT INTO public.ff_menu_items SELECT DISTINCT md5(payload->>'sku')::uuid,md5(split_part(payload->>'sku','-',2))::uuid,100,true,NULL::timestamptz FROM ff_private.qa_units;
INSERT INTO ff_private.ff360_menu_sync_map SELECT payload->>'option_id',payload->>'sku',md5(payload->>'sku')::uuid,(payload->>'requiresMeal')::boolean,payload->'linkAddonIds' FROM ff_private.qa_units;
CREATE FUNCTION ff_private.ff360_offer_review(jsonb,timestamptz) RETURNS jsonb LANGUAGE sql AS $$ SELECT '[]'::jsonb $$;
CREATE FUNCTION ff_private.ff360_offer_mapping_preview(jsonb,jsonb,timestamptz) RETURNS jsonb LANGUAGE sql AS $$ SELECT '[]'::jsonb $$;
CREATE OR REPLACE FUNCTION ff_private.ff360_menu_accept(p jsonb)
 RETURNS integer
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare s jsonb; opt jsonb; a record; stamp timestamptz; changed integer; h text;
begin
 if current_user <> 'postgres' then raise exception 'administrative sync only' using errcode='42501';end if;
 if jsonb_typeof(p) is distinct from 'object' or octet_length(p::text)>200000
 or p->>'version' is distinct from 'V14' or jsonb_typeof(p->'options') is distinct from 'object'
 or jsonb_typeof(p->'rules') is distinct from 'object' or jsonb_typeof(p->'addonSkus') is distinct from 'object'
 or jsonb_typeof(p->'offers') is distinct from 'array'
 or p->>'allergyStatus' is distinct from 'hidden' then raise exception 'catalog schema or privacy mismatch' using errcode='22023';end if;
 stamp:=(p->>'serverNow')::timestamptz;
 if stamp is null or stamp < clock_timestamp()-interval '15 minutes' or stamp>clock_timestamp()+interval '1 minute' then raise exception 'source time invalid' using errcode='22023';end if;
 perform 1 from ff_private.ff360_menu_sync_state where singleton for update;
 if exists(select 1 from ff_private.ff360_menu_sync_state where singleton and source_at>stamp) then raise exception 'stale source' using errcode='22023';end if;
 -- Retain the approved minimum baseline; permit reviewed expansions only when the source
 -- and operational crosswalk have exactly the same option set.
 if (select count(*) from ff_private.ff360_menu_sync_map) not between 30 and 500
 or (select count(distinct sku) from ff_private.ff360_menu_sync_map)<26
 or (select count(*) from jsonb_object_keys(p->'options'))<>(select count(*) from ff_private.ff360_menu_sync_map)
 or exists(select 1 from ff_private.ff360_menu_sync_map m where not (p->'options' ? m.option_id))
 or exists(select 1 from ff_private.ff360_menu_sync_map m group by m.sku having count(distinct m.luxe_item_id)<>1)
 then raise exception 'mapping coverage mismatch' using errcode='22023';end if;
 for a in select * from ff_private.ff360_menu_sync_map loop
  opt:=p->'options'->a.option_id;
  if jsonb_typeof(opt) is distinct from 'object' or opt->>'sku' is distinct from a.sku
  or jsonb_typeof(opt->'price') is distinct from 'number' or (opt->>'price')::numeric not between 0 and 100000000
  or (opt->>'price')::numeric<>round((opt->>'price')::numeric,2)
  or jsonb_typeof(opt->'available') is distinct from 'boolean'
  or jsonb_typeof(opt->'requiresMeal') is distinct from 'boolean' or (opt->>'requiresMeal')::boolean is distinct from a.requires_meal
  or opt->'linkAddonIds' is distinct from a.linked_addons
  or jsonb_typeof(opt->'name') is distinct from 'string' or length(opt->>'name') not between 1 and 200
  or coalesce(opt->>'allergy','')<>'' or coalesce(opt->>'components','')<>'' then
   raise exception 'unmapped or invalid option' using errcode='22023';
  end if;
 end loop;
 if exists(select 1 from ff_private.ff360_menu_sync_map m group by m.luxe_item_id having count(distinct m.sku)<>1 or count(distinct p->'options'->m.option_id->'price')<>1)
 or exists(select 1 from ff_private.ff360_menu_sync_map m left join public.ff_menu_items i on i.id=m.luxe_item_id left join public.ff_menu_categories c on c.id=i.category_id where c.active is distinct from true or split_part(m.sku,'-',2) not in ('MN','BG','SM','DR','ADD') or c.name is distinct from (CASE split_part(m.sku,'-',2) WHEN 'MN' THEN 'الوجبات الرئيسية' WHEN 'BG' THEN 'البرجر' WHEN 'SM' THEN 'السمبوسة' WHEN 'DR' THEN 'المشروبات' WHEN 'ADD' THEN 'الإضافات' END))
 or exists(select 1 from jsonb_each_text(p->'addonSkus') ax where not exists(select 1 from ff_private.ff360_menu_sync_map m where m.sku=ax.value))
 or exists(select 1 from jsonb_each(p->'rules') r where not exists(select 1 from ff_private.ff360_menu_sync_map m where m.option_id=r.key and not m.requires_meal) or jsonb_typeof(r.value)<>'array')
 then raise exception 'mapping, category or rule mismatch' using errcode='22023';end if;
 if exists(select 1 from jsonb_each(p->'rules') r cross join lateral jsonb_array_elements(r.value) v where jsonb_typeof(v) is distinct from 'object' or not (p->'addonSkus' ? coalesce(v->>'addonId','')) or jsonb_typeof(v->'maxPerUnit') is distinct from 'number' or (v->>'maxPerUnit')::numeric not between 0 and 99 or (v->>'maxPerUnit')::numeric<>trunc((v->>'maxPerUnit')::numeric))
 then raise exception 'invalid rule' using errcode='22023';end if;
 -- Every add-on identity must resolve to exactly one reviewed linked option and its SKU.
 if exists(
  select 1 from ff_private.ff360_menu_sync_map m cross join lateral jsonb_array_elements_text(m.linked_addons) la(id)
  where not m.requires_meal or p->'addonSkus'->>la.id is distinct from m.sku
 ) or exists(
  select 1 from jsonb_each_text(p->'addonSkus') AS ak
  where (select count(*) from ff_private.ff360_menu_sync_map m where m.sku=ak.value and
   ((m.requires_meal and m.linked_addons ? ak.key)
    or (not m.requires_meal and (ak.key,ak.value,m.option_id) in
       (('white_bread','FF-ADD-008','a13'),('brown_bread','FF-ADD-009','a14')))))<>1
 ) or exists(
  select 1 from ff_private.ff360_menu_sync_map m
  where m.requires_meal and jsonb_array_length(m.linked_addons)=0
 ) or exists(
  select 1 from jsonb_each(p->'rules') r cross join lateral jsonb_array_elements(r.value) AS ra
  group by r.key,ra->>'addonId' having count(*)>1
 ) then raise exception 'addon identity or duplicate rule mismatch' using errcode='22023';end if;
 if p->'onionOptions' is distinct from '["بصل عادي","بصل مكرمل"]'::jsonb then raise exception 'onion rules require review' using errcode='22023';end if;
 select jsonb_build_object('version','V14','options',jsonb_object_agg(m.option_id,jsonb_build_object('sku',m.sku,'price',p->'options'->m.option_id->'price','available',p->'options'->m.option_id->'available','name',p->'options'->m.option_id->'name','desc',p->'options'->m.option_id->'desc','badge',p->'options'->m.option_id->'badge','requiresMeal',m.requires_meal,'linkAddonIds',m.linked_addons)),'rules',p->'rules','addonSkus',p->'addonSkus','onionOptions',p->'onionOptions','unmapped_offer_count',jsonb_array_length(p->'offers')) into s from ff_private.ff360_menu_sync_map m;
 h:=encode(extensions.digest(s::text,'sha256'),'hex');
 with desired as (select m.luxe_item_id,min((p->'options'->m.option_id->>'price')::numeric) price,bool_or((p->'options'->m.option_id->>'available')::boolean) active from ff_private.ff360_menu_sync_map m group by m.luxe_item_id)
 update public.ff_menu_items i set price=d.price,active=d.active,updated_at=clock_timestamp() from desired d where i.id=d.luxe_item_id and (i.price is distinct from d.price or i.active is distinct from d.active);
 get diagnostics changed=row_count;
 update ff_private.ff360_menu_sync_state set snapshot=s,snapshot_hash=h,source_at=stamp,checked_at=clock_timestamp(),last_status=case when jsonb_array_length(p->'offers')>0 then 'known_products_synced_offers_need_mapping' else 'known_products_synced' end,updated_items=changed,unmapped_offers=jsonb_array_length(p->'offers'),offer_review=ff_private.ff360_offer_mapping_preview(p->'offers',ff_private.ff360_offer_review(p->'offers',stamp),stamp) where singleton;
 return changed;
end $function$;
REVOKE ALL ON FUNCTION ff_private.ff360_menu_accept(jsonb) FROM PUBLIC,anon,authenticated,service_role;
