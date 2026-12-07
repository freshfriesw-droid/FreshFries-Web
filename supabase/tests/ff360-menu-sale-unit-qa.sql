-- Execute only after the disposable fixture and exact candidate migration.
DO $qa$ DECLARE p jsonb; base jsonb; h text; bad jsonb; n integer; u text; BEGIN
 IF current_database()<>'ff360_qa' THEN RAISE EXCEPTION 'disposable QA database required';END IF;
 SELECT jsonb_build_object('version','V14','allergyStatus','hidden','serverNow',clock_timestamp(),'options',jsonb_object_agg(payload->>'option_id',jsonb_build_object('sku',payload->>'sku','unit',payload->'unit','requiresMeal',payload->'requiresMeal','linkAddonIds',payload->'linkAddonIds','price',100,'available',true,'name','QA '||(payload->>'sku'),'desc','QA','badge',null)),'rules','{}'::jsonb,'offers','[]'::jsonb,'onionOptions','["بصل عادي","بصل مكرمل"]'::jsonb,'addonSkus',(select jsonb_object_agg(id,sku) from (select payload->>'sku' sku,id from ff_private.qa_units cross join lateral jsonb_array_elements_text(payload->'linkAddonIds') id union all select 'FF-ADD-008','white_bread' union all select 'FF-ADD-009','brown_bread') x)) INTO p FROM ff_private.qa_units;
 n:=ff_private.ff360_menu_accept(p);IF n<>0 THEN RAISE EXCEPTION 'unit metadata changed synthetic prices or availability';END IF;
 SELECT snapshot,snapshot_hash INTO STRICT base,h FROM ff_private.ff360_menu_sync_state WHERE singleton;
 IF (SELECT count(*) FROM jsonb_each(base->'options') x WHERE x.value?'unit')<>30 OR (SELECT count(*) FROM jsonb_each(base->'options') x WHERE x.value->>'unit' IS NOT NULL)<>14 OR EXISTS(SELECT FROM ff_private.qa_units x WHERE base->'options'->(x.payload->>'option_id')->'unit' IS DISTINCT FROM x.payload->'unit') OR h IS DISTINCT FROM encode(extensions.digest(base::text,'sha256'),'hex') THEN RAISE EXCEPTION 'projection/digest mismatch';END IF;
 RAISE NOTICE 'PASS exact 30 source option identities, 14 explicit units, 16 nulls, private hash, no price/availability change';
 n:=ff_private.ff360_menu_accept(p||jsonb_build_object('serverNow',clock_timestamp()));
 IF n<>0 OR (SELECT snapshot_hash FROM ff_private.ff360_menu_sync_state WHERE singleton) IS DISTINCT FROM h THEN RAISE EXCEPTION 'idempotency failure';END IF;
 RAISE NOTICE 'PASS idempotent replay and unchanged existing catalog';
 FOREACH bad IN ARRAY ARRAY[p #- '{options,m1,unit}',jsonb_set(p,'{options,m1,unit}','42'),jsonb_set(p,'{options,m1,unit}','{}'),jsonb_set(p,'{options,m1,unit}','""'),jsonb_set(p,'{options,m1,unit}','" وجبة"'),jsonb_set(p,'{options,m1,unit}',to_jsonb(repeat('x',61))),jsonb_set(p,'{options,m1,unit}',to_jsonb(E'x\n'::text))] LOOP
  BEGIN PERFORM ff_private.ff360_menu_accept(bad||jsonb_build_object('serverNow',clock_timestamp()));RAISE EXCEPTION 'malformed unit accepted';EXCEPTION WHEN SQLSTATE '22023' THEN NULL;END;
 END LOOP;
 IF (SELECT snapshot_hash FROM ff_private.ff360_menu_sync_state WHERE singleton) IS DISTINCT FROM h OR EXISTS(SELECT FROM public.ff_menu_items WHERE updated_at IS NOT NULL) THEN RAISE EXCEPTION 'denial mutated existing state';END IF;
 RAISE NOTICE 'PASS 7 missing/malformed unit denials, atomic unchanged source projection';
 bad:=jsonb_set(p,'{options,m1,unit}','null');n:=ff_private.ff360_menu_accept(bad||jsonb_build_object('serverNow',clock_timestamp()));
 IF n<>0 OR EXISTS(SELECT FROM ff_private.ff360_menu_sync_state WHERE singleton AND (snapshot_hash=h OR snapshot#>'{options,m1,unit}' IS DISTINCT FROM 'null'::jsonb OR snapshot_hash IS DISTINCT FROM encode(extensions.digest(snapshot::text,'sha256'),'hex'))) THEN RAISE EXCEPTION 'explicit reference change did not invalidate old digest';END IF;
 RAISE NOTICE 'PASS explicit null reference change creates new hash; no inferred unit';
 IF EXISTS(SELECT FROM pg_proc p WHERE p.oid='ff_private.ff360_menu_accept(jsonb)'::regprocedure AND (p.prosecdef OR has_function_privilege('anon',p.oid,'EXECUTE') OR has_function_privilege('authenticated',p.oid,'EXECUTE') OR has_function_privilege('service_role',p.oid,'EXECUTE'))) THEN RAISE EXCEPTION 'ACL changed';END IF;
 RAISE NOTICE 'PASS private invoker ACL';
END $qa$;
