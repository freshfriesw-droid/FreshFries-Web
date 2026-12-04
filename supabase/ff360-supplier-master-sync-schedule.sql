-- Schedule the existing private worker; no credentials or supplier fields in pg_net.
BEGIN;
DO $x$ BEGIN
 IF NOT EXISTS(SELECT 1 FROM cron.job WHERE jobname='ff360_supplier_master_sync_v1') THEN
  PERFORM cron.schedule('ff360_supplier_master_sync_v1','*/5 * * * *','SELECT ff_private.ff360_supplier_sync_enqueue();');
 END IF;
END $x$;
COMMIT;