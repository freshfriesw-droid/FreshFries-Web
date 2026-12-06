-- Rollback-only: no real staff impersonation or catalog writes.
BEGIN;
SET LOCAL lock_timeout='5s';
SET LOCAL ROLE authenticated;
DO $qa$
DECLARE denied integer:=0; j integer;
BEGIN
 IF current_user<>'authenticated' OR auth.uid() IS NOT NULL THEN RAISE EXCEPTION 'Unexpected QA context';END IF;
 FOR j IN 1..2 LOOP
  IF j=2 THEN
   PERFORM set_config('request.jwt.claims','{"sub":"00000000-0000-4000-8000-00000000f516","role":"authenticated","session_id":"00000000-0000-4000-8000-00000000f517"}',true);
   IF public.ff_step12_session_valid() THEN RAISE EXCEPTION 'Unexpected valid session';END IF;
  END IF;
  BEGIN PERFORM public.ff51_catalog_save_item(NULL,'FF360 QA category','FF360 QA item',1);RAISE EXCEPTION 'Unauthorized catalog mutation';EXCEPTION WHEN insufficient_privilege THEN denied:=denied+1;END;
  BEGIN PERFORM public.ff51_catalog_toggle('00000000-0000-4000-8000-00000000f518',false);RAISE EXCEPTION 'Unauthorized catalog toggle';EXCEPTION WHEN insufficient_privilege THEN denied:=denied+1;END;
 END LOOP;
 IF denied<>4 THEN RAISE EXCEPTION 'Expected four denials';END IF;
END $qa$;
RESET ROLE;
SELECT set_config('request.jwt.claims','',true);
DO $qa$
BEGIN
 IF EXISTS(SELECT 1 FROM public.ff_menu_items WHERE name='FF360 QA item') OR EXISTS(SELECT 1 FROM public.ff_menu_categories WHERE name='FF360 QA category') THEN RAISE EXCEPTION 'Unexpected QA mutation';END IF;
END $qa$;
ROLLBACK;
