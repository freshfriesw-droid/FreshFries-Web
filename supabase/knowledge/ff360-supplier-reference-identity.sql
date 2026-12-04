-- F8 / decision 41: stable supplier identity on existing knowledge record, not approval.
BEGIN;
ALTER TABLE kh."الموردون" ADD COLUMN ff360_supplier_id uuid DEFAULT gen_random_uuid() NOT NULL UNIQUE;
CREATE FUNCTION kh.ff360_supplier_id_immutable() RETURNS trigger LANGUAGE plpgsql SET search_path TO '' AS $fn$
BEGIN
 IF NEW.ff360_supplier_id IS DISTINCT FROM OLD.ff360_supplier_id THEN RAISE EXCEPTION 'supplier identity is immutable' USING ERRCODE='55000';END IF;
 RETURN NEW;
END $fn$;
CREATE TRIGGER ff360_supplier_id_immutable BEFORE UPDATE ON kh."الموردون" FOR EACH ROW EXECUTE FUNCTION kh.ff360_supplier_id_immutable();
REVOKE ALL ON FUNCTION kh.ff360_supplier_id_immutable() FROM PUBLIC,anon,authenticated,service_role;
DO $qa$
DECLARE n bigint; uid uuid;
BEGIN
 SELECT count(*) INTO n FROM kh."الموردون";
 IF n<>12 OR (SELECT count(DISTINCT ff360_supplier_id) FROM kh."الموردون")<>n OR (SELECT count(*) FROM kh."الموردون" WHERE "رمز_المصدر"='V0.10-P009')<>n THEN RAISE EXCEPTION 'supplier coverage changed';END IF;
 SELECT ff360_supplier_id INTO uid FROM kh."الموردون" LIMIT 1;
 BEGIN UPDATE kh."الموردون" SET ff360_supplier_id=gen_random_uuid() WHERE ff360_supplier_id=uid;RAISE EXCEPTION 'supplier id changed';EXCEPTION WHEN SQLSTATE '55000' THEN NULL;END;
 IF EXISTS(SELECT 1 FROM unnest(ARRAY['anon','authenticated','service_role']) x WHERE has_table_privilege(x,'kh."الموردون"','SELECT')) THEN RAISE EXCEPTION 'supplier table exposed';END IF;
END $qa$;
COMMIT;