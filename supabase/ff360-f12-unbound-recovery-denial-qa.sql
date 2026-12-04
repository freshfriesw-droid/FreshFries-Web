-- F12 regression after role predicate hardening: no session claims, no data writes.
DO $qa$
DECLARE denied boolean;hits integer:=0;
BEGIN
 IF auth.uid() IS NOT NULL THEN RAISE EXCEPTION 'unexpected bound session';END IF;
 EXECUTE 'SET LOCAL ROLE authenticated';
 denied:=false;BEGIN PERFORM public.ff_a12_reset_preview(gen_random_uuid(),'delivery',current_date,current_date);EXCEPTION WHEN insufficient_privilege THEN denied:=true;END;
 IF NOT denied THEN RAISE EXCEPTION 'unbound reset preview accepted';END IF;hits:=hits+1;
 denied:=false;BEGIN PERFORM public.ff_a12_reset_execute(gen_random_uuid(),'delivery',current_date,current_date,'invalid-qa-token','invalid-qa-confirmation');EXCEPTION WHEN insufficient_privilege THEN denied:=true;END;
 IF NOT denied THEN RAISE EXCEPTION 'unbound reset execution accepted';END IF;hits:=hits+1;
 denied:=false;BEGIN PERFORM public.ff_a12_restore(gen_random_uuid(),'invalid-qa-confirmation');EXCEPTION WHEN insufficient_privilege THEN denied:=true;END;
 IF NOT denied THEN RAISE EXCEPTION 'unbound restore accepted';END IF;hits:=hits+1;
 denied:=false;BEGIN PERFORM public.ff_a12_create_fixture(gen_random_uuid(),'delivery',current_date,'invalid-qa-confirmation');EXCEPTION WHEN insufficient_privilege THEN denied:=true;END;
 IF NOT denied THEN RAISE EXCEPTION 'unbound fixture creation accepted';END IF;hits:=hits+1;
 EXECUTE 'RESET ROLE';
 IF hits<>4 THEN RAISE EXCEPTION 'QA count mismatch';END IF;
END $qa$;
SELECT 'PASS' AS result,4 AS denied_operations;
