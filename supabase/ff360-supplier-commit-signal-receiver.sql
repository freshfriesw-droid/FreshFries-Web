-- Instant wake-up after Knowledge Hub commit, existing worker and five-minute fallback retained.
BEGIN;
ALTER TABLE ff_private.ff360_supplier_sync_state ADD COLUMN requested_revision bigint NOT NULL DEFAULT 0 CHECK(requested_revision>=0);
CREATE FUNCTION ff_private.ff360_supplier_sync_signal(p_revision bigint,p_epoch bigint,p_signature text)
RETURNS text LANGUAGE plpgsql SET search_path TO '' AS $fn$
DECLARE token_hash text;expected text;st ff_private.ff360_supplier_sync_state%ROWTYPE;k uuid;
BEGIN
 IF p_revision IS NULL OR p_revision<1 OR p_epoch IS NULL OR abs(extract(epoch from clock_timestamp())-p_epoch)>180 OR p_signature IS NULL OR p_signature !~ '^[a-f0-9]{64}$' THEN RAISE EXCEPTION 'invalid signal' USING ERRCODE='42501';END IF;
 SELECT encode(extensions.digest(decrypted_secret,'sha256'),'hex') INTO STRICT token_hash FROM vault.decrypted_secrets WHERE name='ff360_supplier_sync_read_token';
 expected:=encode(extensions.hmac('supplier-v1:'||p_revision::text||':'||p_epoch::text,token_hash,'sha256'),'hex');
 IF expected IS DISTINCT FROM p_signature THEN RAISE EXCEPTION 'invalid signal' USING ERRCODE='42501';END IF;
 -- Keep lock order aligned with enqueue; coalesce repeated or concurrent signals.
 PERFORM pg_advisory_xact_lock(hashtextextended('ff360-supplier-sync',0));
 SELECT * INTO STRICT st FROM ff_private.ff360_supplier_sync_state WHERE singleton FOR UPDATE;
 IF p_revision<=greatest(st.revision,st.requested_revision) THEN RETURN 'already_requested';END IF;
 UPDATE ff_private.ff360_supplier_sync_state SET requested_revision=p_revision WHERE singleton;
 k:=ff_private.ff360_supplier_sync_enqueue();
 RETURN CASE WHEN k IS NULL THEN 'coalesced' ELSE 'queued' END;
END $fn$;
REVOKE ALL ON FUNCTION ff_private.ff360_supplier_sync_signal(bigint,bigint,text) FROM PUBLIC,anon,authenticated,service_role;
CREATE FUNCTION ff_private.ff360_supplier_followup() RETURNS trigger LANGUAGE plpgsql SET search_path TO '' AS $fn$
BEGIN
 IF NEW.status='success' AND OLD.status IS DISTINCT FROM NEW.status AND EXISTS(SELECT 1 FROM ff_private.ff360_supplier_sync_state WHERE singleton AND requested_revision>revision) THEN
 -- Avoid lock inversion against signal by nonblocking transaction advisory lock.
 IF pg_try_advisory_xact_lock(hashtextextended('ff360-supplier-sync',0)) THEN PERFORM ff_private.ff360_supplier_sync_enqueue();END IF;
 END IF;
 RETURN NULL;
END $fn$;
CREATE TRIGGER ff360_supplier_followup AFTER UPDATE OF status ON ff_private.ff360_supplier_sync_requests FOR EACH ROW EXECUTE FUNCTION ff_private.ff360_supplier_followup();
REVOKE ALL ON FUNCTION ff_private.ff360_supplier_followup() FROM PUBLIC,anon,authenticated,service_role;
DO $qa$ BEGIN
 BEGIN PERFORM ff_private.ff360_supplier_sync_signal(99,extract(epoch from now())::bigint,repeat('0',64));RAISE EXCEPTION 'forged signal accepted';EXCEPTION WHEN insufficient_privilege THEN NULL;END;
END $qa$;
COMMIT;