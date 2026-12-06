-- F7: actual accepted catalog, no invoice/draft writes or impersonation.
BEGIN;
SET LOCAL lock_timeout='5s';
DO $qa$
DECLARE rows jsonb;v jsonb;bad jsonb;denied int:=0; baseline bigint; r record;stamp text;
BEGIN
 IF current_user<>'postgres' OR auth.uid() IS NOT NULL THEN RAISE EXCEPTION 'QA only';END IF;
 SELECT count(*) INTO baseline FROM ff_private.ff360_pos_drafts;
 SELECT snapshot_hash INTO stamp FROM ff_private.ff360_menu_sync_state WHERE singleton;
 SELECT m.option_id,m.sku,i.name,i.price INTO STRICT r FROM ff_private.ff360_menu_sync_map m JOIN public.ff_menu_items i ON i.id=m.luxe_item_id WHERE m.option_id='m1' AND i.active;
 rows:=jsonb_build_array(jsonb_build_object('name',r.name,'qty',2,'price',r.price,'ff360_option_id',r.option_id,'ff360_sku',r.sku,'item_notes','QA'));
 v:=ff_private.ff360_pos_prepare_local_rows(rows);
 IF v->>'catalog_hash' IS DISTINCT FROM stamp OR v->>'item_count' IS DISTINCT FROM '1' OR (v->>'items_subtotal')::numeric<>2*r.price OR v->'lines'->0->>'sku' IS DISTINCT FROM r.sku OR v->'lines'->0->>'notes' IS DISTINCT FROM 'QA' OR v->'financial_posting' IS DISTINCT FROM 'false'::jsonb THEN RAISE EXCEPTION 'Canonical preview mismatch';END IF;
 FOR bad IN SELECT value FROM jsonb_array_elements(jsonb_build_array('[]'::jsonb,'{}'::jsonb,jsonb_build_array((rows->0)-'ff360_sku'),jsonb_set(rows,'{0,price}',to_jsonb(r.price+1)),jsonb_set(rows,'{0,qty}','0'),jsonb_set(rows,'{0,qty}','1.5'),jsonb_set(rows,'{0,item_notes}','{"invalid":true}'),jsonb_set(rows,'{0,item_notes}',to_jsonb(repeat('x',501))),jsonb_set(rows,'{0,ff360_sku}','"FF-OFR-999"'),jsonb_set(rows,'{0,price}',to_jsonb(r.price::text)))) LOOP
  BEGIN PERFORM ff_private.ff360_pos_prepare_local_rows(bad);RAISE EXCEPTION 'Malformed preparation accepted';EXCEPTION WHEN invalid_parameter_value THEN denied:=denied+1;END;
 END LOOP;
 IF denied<>10 OR (SELECT count(*) FROM ff_private.ff360_pos_drafts)<>baseline THEN RAISE EXCEPTION 'Preparation denial or no-write mismatch';END IF;
 IF has_function_privilege('anon','ff_private.ff360_pos_prepare_local_rows(jsonb)','EXECUTE') OR has_function_privilege('authenticated','ff_private.ff360_pos_prepare_local_rows(jsonb)','EXECUTE') OR has_function_privilege('service_role','ff_private.ff360_pos_prepare_local_rows(jsonb)','EXECUTE') THEN RAISE EXCEPTION 'Private preparation grant leaked';END IF;
 BEGIN PERFORM ff_private.ff360_pos_create_local_draft(gen_random_uuid(),(SELECT id FROM public.ff_branches WHERE code='cairo'),rows);RAISE EXCEPTION 'Unbound draft creation accepted';EXCEPTION WHEN insufficient_privilege THEN NULL;END;
END $qa$;
ROLLBACK;
-- Existing manager authority and actual cashier workflow acceptance remain unchanged.
