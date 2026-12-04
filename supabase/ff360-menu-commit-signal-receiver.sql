-- Accept signed menu update notifications; fetch the current approved public catalog independently.
BEGIN;
CREATE TABLE ff_private.ff360_menu_event_state(
 singleton boolean PRIMARY KEY DEFAULT true CHECK(singleton),requested_revision bigint NOT NULL DEFAULT 0,applied_revision bigint NOT NULL DEFAULT 0,signal_at timestamptz,applied_at timestamptz,
 CHECK(requested_revision>=applied_revision AND applied_revision>=0));
INSERT INTO ff_private.ff360_menu_event_state(singleton) VALUES(true);
ALTER TABLE ff_private.ff360_menu_event_state ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON ff_private.ff360_menu_event_state FROM PUBLIC,anon,authenticated,service_role;
CREATE FUNCTION ff_private.ff360_menu_event_claim(p_revision bigint,p_epoch bigint,p_signature text) RETURNS boolean LANGUAGE plpgsql SET search_path TO '' AS $fn$
DECLARE fingerprint text;expected text;
BEGIN
 IF p_revision IS NULL OR p_revision<1 OR p_epoch IS NULL OR abs(extract(epoch from clock_timestamp())-p_epoch)>180 OR p_signature IS NULL OR p_signature !~ '^[a-f0-9]{64}$' THEN RAISE EXCEPTION 'invalid menu signal' USING ERRCODE='42501';END IF;
 SELECT encode(extensions.digest(decrypted_secret,'sha256'),'hex') INTO STRICT fingerprint FROM vault.decrypted_secrets WHERE name='ff360_supplier_sync_read_token';
 expected:=encode(extensions.hmac('menu-v1:'||p_revision::text||':'||p_epoch::text,fingerprint,'sha256'),'hex');
 IF expected IS DISTINCT FROM p_signature THEN RAISE EXCEPTION 'invalid menu signal' USING ERRCODE='42501';END IF;
 UPDATE ff_private.ff360_menu_event_state SET requested_revision=greatest(requested_revision,p_revision),signal_at=clock_timestamp() WHERE singleton AND p_revision>applied_revision;
 RETURN FOUND;
END $fn$;
CREATE FUNCTION ff_private.ff360_menu_event_apply(p_revision bigint,p_payload jsonb) RETURNS jsonb LANGUAGE plpgsql SET search_path TO '' AS $fn$
DECLARE st ff_private.ff360_menu_event_state%ROWTYPE;n int;
BEGIN
 SELECT * INTO STRICT st FROM ff_private.ff360_menu_event_state WHERE singleton FOR UPDATE;
 IF p_revision IS NULL OR p_revision>st.requested_revision THEN RAISE EXCEPTION 'menu event not claimed' USING ERRCODE='42501';END IF;
 IF p_revision<=st.applied_revision THEN RETURN jsonb_build_object('status','unchanged','revision',st.applied_revision);END IF;
 n:=ff_private.ff360_menu_accept(p_payload);
 UPDATE ff_private.ff360_menu_event_state SET applied_revision=p_revision,applied_at=clock_timestamp() WHERE singleton;
 RETURN jsonb_build_object('status','applied','revision',p_revision,'updated_items',n);
END $fn$;
REVOKE ALL ON FUNCTION ff_private.ff360_menu_event_claim(bigint,bigint,text),ff_private.ff360_menu_event_apply(bigint,jsonb) FROM PUBLIC,anon,authenticated,service_role;
DO $qa$ BEGIN
 BEGIN PERFORM ff_private.ff360_menu_event_claim(999,extract(epoch from now())::bigint,repeat('0',64));RAISE EXCEPTION 'forged menu event accepted';EXCEPTION WHEN insufficient_privilege THEN NULL;END;
END $qa$;
COMMIT;