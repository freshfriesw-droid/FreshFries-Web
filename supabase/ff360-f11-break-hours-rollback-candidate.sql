-- Rollback for ff360-f11-break-hours-candidate.sql: restores the exact previous routines. NOT APPLIED.
-- Recorded breaks and shifts are left as they are.
BEGIN;
SET LOCAL lock_timeout='3s';
DO $guard$
DECLARE
 report constant regprocedure:=to_regprocedure('ff_private.a10_report_core(date,date,uuid,uuid,uuid,text,text,text)');
 breaks constant regprocedure:=to_regprocedure('public.ff51_driver_set_break(boolean)');
 before pg_proc;job record;d text;
BEGIN
 FOR job IN SELECT * FROM (VALUES
  (breaks,'c49e76e1abd4c89b5026f1737ba5b1be','b7a7d7c19bde90b301a4c0184498ee8c',
$old$  UPDATE public.ff51_driver_breaks SET ended_at=v_presence.checked_in_at
  WHERE driver_id=v_driver AND ended_at IS NULL AND started_at<v_presence.checked_in_at;
  INSERT INTO public.ff51_driver_breaks(driver_id,started_at) VALUES(v_driver,v_now);
$old$,
$new$  INSERT INTO public.ff51_driver_breaks(driver_id,started_at) VALUES(v_driver,v_now);
$new$),
  (report,'ea0987e0f60cdc4ecde0d41888d3cce3','c069ef79134306dc1779f341ef4ef55c',
$old$'handover_minutes',round(avg(extract(epoch from(delivery_at-arrived_at))/60) FILTER(WHERE status='delivered' AND delivery_at>=arrived_at),1)$old$,
$new$'handover_minutes',round(avg(extract(epoch from(delivery_at-arrived_at))/60) FILTER(WHERE delivery_at>=arrived_at),1)$new$),
  (report,'c069ef79134306dc1779f341ef4ef55c','94bc0365324be2c257429ab73744d812',
$old$        WHERE br.driver_id=p.driver_id AND br.started_at>=p.actual_in AND br.started_at<p.end_at
$old$,
$new$        WHERE br.driver_id=p.driver_id AND br.started_at<p.end_at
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
