-- Knowledge Hub: after-commit async event contains only revision, time, signature.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pg_net;
CREATE FUNCTION kh.ff360_supplier_commit_signal() RETURNS trigger LANGUAGE plpgsql SET search_path TO '' AS $fn$
DECLARE t bigint; sig text;
BEGIN
 IF NEW.revision<=OLD.revision THEN RETURN NULL;END IF;
 t:=floor(extract(epoch from clock_timestamp()))::bigint;
 sig:=encode(extensions.hmac('supplier-v1:'||NEW.revision::text||':'||t::text,NEW.reader_fingerprint,'sha256'),'hex');
 BEGIN
 PERFORM net.http_post(url:='https://dmduuidfvqpvmcwgoffi.supabase.co/functions/v1/ff360-supplier-sync-worker',headers:='{"Content-Type":"application/json"}'::jsonb,body:=jsonb_build_object('kind','supplier-v1','revision',NEW.revision,'epoch',t,'signature',sig),timeout_milliseconds:=10000);
 EXCEPTION WHEN OTHERS THEN
 -- Source editing must remain available; existing scheduled pull recovers any failed event.
 RAISE WARNING 'supplier change signal unavailable (%)',SQLSTATE;
 END;
 RETURN NULL;
END $fn$;
REVOKE ALL ON FUNCTION kh.ff360_supplier_commit_signal() FROM PUBLIC,anon,authenticated,service_role;
CREATE TRIGGER ff360_supplier_commit_signal AFTER UPDATE OF revision ON kh.ff360_supplier_sync_source FOR EACH ROW EXECUTE FUNCTION kh.ff360_supplier_commit_signal();
COMMIT;