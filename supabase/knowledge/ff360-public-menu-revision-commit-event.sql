-- Event-driven refresh signal for published catalog only.
BEGIN;
CREATE TABLE public.ff360_menu_revision(
 singleton boolean PRIMARY KEY DEFAULT true CHECK(singleton), revision bigint NOT NULL DEFAULT 1 CHECK(revision>0), changed_at timestamptz NOT NULL DEFAULT clock_timestamp());
INSERT INTO public.ff360_menu_revision(singleton) VALUES(true);
ALTER TABLE public.ff360_menu_revision ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.ff360_menu_revision FROM PUBLIC,anon,authenticated;
GRANT SELECT ON public.ff360_menu_revision TO anon,authenticated;
CREATE POLICY ff360_public_menu_revision_read ON public.ff360_menu_revision FOR SELECT TO anon,authenticated USING(singleton);
DO $x$ BEGIN IF NOT EXISTS(SELECT 1 FROM pg_publication_tables WHERE pubname='supabase_realtime' AND schemaname='public' AND tablename='ff360_menu_revision') THEN ALTER PUBLICATION supabase_realtime ADD TABLE public.ff360_menu_revision;END IF;END $x$;
CREATE FUNCTION kh.ff360_menu_revision_bump() RETURNS trigger LANGUAGE plpgsql SET search_path TO '' AS $fn$
BEGIN
 IF TG_TABLE_NAME='البنود_والمعلومات' THEN
  IF TG_OP='DELETE' THEN IF OLD."رمز_البند" NOT IN ('MENU-ACTIVE-V14','MENU-MARKETING-DESC-20261130') AND OLD."رمز_البند" NOT LIKE 'MENU-OFR-%' THEN RETURN NULL;END IF;
  ELSE IF NEW."رمز_البند" NOT IN ('MENU-ACTIVE-V14','MENU-MARKETING-DESC-20261130') AND NEW."رمز_البند" NOT LIKE 'MENU-OFR-%' THEN RETURN NULL;END IF;
  END IF;
 END IF;
 UPDATE public.ff360_menu_revision SET revision=revision+1,changed_at=clock_timestamp() WHERE singleton;
 RETURN NULL;
END $fn$;
CREATE TRIGGER ff360_menu_item_revision AFTER INSERT OR UPDATE OR DELETE ON kh."الأصناف" FOR EACH STATEMENT EXECUTE FUNCTION kh.ff360_menu_revision_bump();
CREATE TRIGGER ff360_menu_addon_revision AFTER INSERT OR UPDATE OR DELETE ON kh."الإضافات" FOR EACH STATEMENT EXECUTE FUNCTION kh.ff360_menu_revision_bump();
CREATE TRIGGER ff360_menu_rule_revision AFTER INSERT OR UPDATE OR DELETE ON kh."البنود_والمعلومات" FOR EACH ROW EXECUTE FUNCTION kh.ff360_menu_revision_bump();
CREATE FUNCTION kh.ff360_menu_commit_signal() RETURNS trigger LANGUAGE plpgsql SET search_path TO '' AS $fn$
DECLARE t bigint;fingerprint text;sig text;
BEGIN
 SELECT reader_fingerprint INTO STRICT fingerprint FROM kh.ff360_supplier_sync_source WHERE singleton;
 t:=floor(extract(epoch from clock_timestamp()))::bigint;
 sig:=encode(extensions.hmac('menu-v1:'||NEW.revision::text||':'||t::text,fingerprint,'sha256'),'hex');
 BEGIN
 PERFORM net.http_post(url:='https://dmduuidfvqpvmcwgoffi.supabase.co/functions/v1/ff360-supplier-sync-worker',headers:='{"Content-Type":"application/json"}'::jsonb,body:=jsonb_build_object('kind','menu-v1','revision',NEW.revision,'epoch',t,'signature',sig),timeout_milliseconds:=12000);
 EXCEPTION WHEN OTHERS THEN RAISE WARNING 'menu change signal unavailable (%)',SQLSTATE;END;
 RETURN NULL;
END $fn$;
CREATE TRIGGER ff360_menu_commit_signal AFTER UPDATE OF revision ON public.ff360_menu_revision FOR EACH ROW EXECUTE FUNCTION kh.ff360_menu_commit_signal();
REVOKE ALL ON FUNCTION kh.ff360_menu_revision_bump(),kh.ff360_menu_commit_signal() FROM PUBLIC,anon,authenticated,service_role;
DO $qa$ BEGIN IF has_table_privilege('anon','public.ff360_menu_revision','UPDATE') OR has_table_privilege('authenticated','public.ff360_menu_revision','INSERT') THEN RAISE EXCEPTION 'revision exposed for writing';END IF;END $qa$;
COMMIT;