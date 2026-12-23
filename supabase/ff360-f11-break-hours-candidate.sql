-- F11 candidate (Issue #431): a driver break counts only in the shift it started in. NOT APPLIED.
-- 1. An unfinished break was subtracted from every later shift up to now, so those hours showed as 0.
--    Now only breaks that started inside the shift are subtracted, and never past the end of that shift.
-- 2. One unfinished break per driver is allowed (ff51_one_open_break), but starting a break looked only at the
--    current shift, so a leftover break made every new one fail. Starting a break now ends the leftover first,
--    at the start of the current shift. That time no longer affects any hours, because of point 1.
--    A manager stopping an account or changing its access during a break leaves such a break behind.
-- 3. The average time from arrival to handover included cancelled orders, because cancelling closes the
--    delivery task. Only delivered orders count now.
-- No existing row is changed by applying this. Exact baselines only; owner, ACL and attributes are preserved.
-- Rollback: *-rollback-candidate.sql.
BEGIN;
SET LOCAL lock_timeout='3s';
DO $guard$
DECLARE
 report constant regprocedure:=to_regprocedure('ff_private.a10_report_core(date,date,uuid,uuid,uuid,text,text,text)');
 breaks constant regprocedure:=to_regprocedure('public.ff51_driver_set_break(boolean)');
 before pg_proc;job record;d text;
BEGIN
 FOR job IN SELECT * FROM (VALUES
  (report,'94bc0365324be2c257429ab73744d812','c069ef79134306dc1779f341ef4ef55c',
$old$        WHERE br.driver_id=p.driver_id AND br.started_at<p.end_at
$old$,
$new$        WHERE br.driver_id=p.driver_id AND br.started_at>=p.actual_in AND br.started_at<p.end_at
$new$),
  (report,'c069ef79134306dc1779f341ef4ef55c','ea0987e0f60cdc4ecde0d41888d3cce3',
$old$'handover_minutes',round(avg(extract(epoch from(delivery_at-arrived_at))/60) FILTER(WHERE delivery_at>=arrived_at),1)$old$,
$new$'handover_minutes',round(avg(extract(epoch from(delivery_at-arrived_at))/60) FILTER(WHERE status='delivered' AND delivery_at>=arrived_at),1)$new$),
  (breaks,'b7a7d7c19bde90b301a4c0184498ee8c','c49e76e1abd4c89b5026f1737ba5b1be',
$old$  INSERT INTO public.ff51_driver_breaks(driver_id,started_at) VALUES(v_driver,v_now);
$old$,
$new$  UPDATE public.ff51_driver_breaks SET ended_at=v_presence.checked_in_at
  WHERE driver_id=v_driver AND ended_at IS NULL AND started_at<v_presence.checked_in_at;
  INSERT INTO public.ff51_driver_breaks(driver_id,started_at) VALUES(v_driver,v_now);
$new$)) x(sig,base,result,old_text,new_text)
 LOOP
  SELECT * INTO before FROM pg_proc WHERE oid=job.sig;
  IF before.oid IS NULL THEN RAISE EXCEPTION 'routine missing';END IF;
  d:=pg_get_functiondef(job.sig);
  IF md5(d)<>job.base THEN RAISE EXCEPTION 'baseline changed: %',job.sig;END IF;
  IF (length(d)-length(replace(d,job.old_text,'')))/length(job.old_text)<>1 THEN RAISE EXCEPTION 'anchor mismatch: %',job.sig;END IF;
  EXECUTE replace(d,job.old_text,job.new_text);
  IF md5(pg_get_functiondef(job.sig))<>job.result THEN RAISE EXCEPTION 'unexpected result: % %',job.sig,md5(pg_get_functiondef(job.sig));END IF;
  IF NOT EXISTS(SELECT 1 FROM pg_proc a WHERE a.oid=job.sig AND ROW(a.proacl,a.proowner,a.provolatile,a.prosecdef,a.proconfig)
    IS NOT DISTINCT FROM ROW(before.proacl,before.proowner,before.provolatile,before.prosecdef,before.proconfig)) THEN
   RAISE EXCEPTION 'attributes changed: %',job.sig;END IF;
 END LOOP;
END $guard$;
COMMIT;
