-- F7 internal, read-only audit of recorded POS reference links.
-- A reference is not a sale, cash movement, or confirmed external invoice.
-- Preserve raw numbering semantics except surrounding whitespace. No uniqueness rule or new access grant.
BEGIN;
CREATE VIEW ff_private.ff360_invoice_reference_events WITH (security_invoker=true,security_barrier=true) AS
SELECT 'original_receipt'::text source_kind,r.order_id source_id,r.order_id,o.branch_id,o.business_date,
 r.invoiced_at event_at,nullif(btrim(r.invoice_ref),'') reference,'receipt_recorded'::text source_status
FROM public.ff49_cashier_receipts r JOIN public.ff_orders o ON o.id=r.order_id
WHERE r.invoiced_at IS NOT NULL OR nullif(btrim(r.invoice_ref),'') IS NOT NULL
UNION ALL
SELECT 'late_original_reference',r.order_id,r.order_id,o.branch_id,o.business_date,r.entered_at,nullif(btrim(r.invoice_ref),''),'reference_recorded'
FROM public.ff_luxe_late_invoice_refs r JOIN public.ff_orders o ON o.id=r.order_id
UNION ALL
SELECT 'addition',a.id,a.order_id,o.branch_id,o.business_date,coalesce(p.recorded_at,a.invoiced_at),nullif(btrim(p.invoice_ref),''),a.status
FROM public.ff38_order_additions a JOIN public.ff_orders o ON o.id=a.order_id LEFT JOIN public.ff52_addition_pos p ON p.addition_id=a.id
WHERE a.status='invoiced' OR p.addition_id IS NOT NULL
UNION ALL
SELECT 'order_change',c.id,c.order_id,o.branch_id,o.business_date,c.pos_confirmed_at,nullif(btrim(c.external_invoice_ref),''),c.status
FROM public.ff50_order_changes c JOIN public.ff_orders o ON o.id=c.order_id
WHERE c.pos_confirmed_at IS NOT NULL OR nullif(btrim(c.external_invoice_ref),'') IS NOT NULL
UNION ALL
SELECT 'driver_transfer',t.id,t.order_id,o.branch_id,o.business_date,t.confirmed_at,nullif(btrim(t.invoice_ref_after),''),t.status
FROM public.ff49_driver_transfers t JOIN public.ff_orders o ON o.id=t.order_id
WHERE t.confirmed_at IS NOT NULL OR nullif(btrim(t.invoice_ref_after),'') IS NOT NULL
UNION ALL
SELECT 'burger_ticket',b.id,b.delivery_order_id,b.branch_id,o.business_date,b.sent_at,nullif(btrim(b.invoice_ref),''),b.status
FROM public.ff_burger_tickets b LEFT JOIN public.ff_orders o ON o.id=b.delivery_order_id;
CREATE VIEW ff_private.ff360_invoice_reference_review WITH (security_invoker=true,security_barrier=true) AS
WITH refs AS (
 SELECT reference, count(*)::integer AS events,
 count(DISTINCT order_id)::integer AS linked_orders,
 count(DISTINCT branch_id)::integer AS branches,
 count(*) FILTER (WHERE order_id IS NULL)::integer AS unlinked_tickets,
 count(DISTINCT source_kind)::integer AS source_kinds
 FROM ff_private.ff360_invoice_reference_events WHERE reference IS NOT NULL GROUP BY reference
), same_scope AS (
 SELECT reference,count(*)::integer AS same_branch_day_groups FROM (
 SELECT reference,branch_id,business_date FROM ff_private.ff360_invoice_reference_events
 WHERE reference IS NOT NULL AND order_id IS NOT NULL AND branch_id IS NOT NULL AND business_date IS NOT NULL
 GROUP BY reference,branch_id,business_date HAVING count(DISTINCT order_id)>1
 ) s GROUP BY reference
)
SELECT r.reference,r.events,r.linked_orders,r.branches,r.unlinked_tickets,r.source_kinds,
 coalesce(s.same_branch_day_groups,0) same_branch_day_groups,
 CASE WHEN r.linked_orders>1 THEN 'cross_order_reference_review'
 WHEN r.unlinked_tickets>0 AND r.events>1 THEN 'unlinked_ticket_reference_review'
 WHEN r.events>1 THEN 'same_order_reference_reuse'
 ELSE 'single_reference' END AS review_class
FROM refs r LEFT JOIN same_scope s USING(reference);
REVOKE ALL ON ff_private.ff360_invoice_reference_events,ff_private.ff360_invoice_reference_review FROM PUBLIC,anon,authenticated,service_role;
DO $guard$ BEGIN
 IF EXISTS(SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
 WHERE n.nspname='ff_private' AND c.relname IN ('ff360_invoice_reference_events','ff360_invoice_reference_review') AND
 (NOT c.reloptions @> ARRAY['security_invoker=true','security_barrier=true'] OR has_table_privilege('anon',c.oid,'SELECT') OR has_table_privilege('authenticated',c.oid,'SELECT') OR has_table_privilege('service_role',c.oid,'SELECT'))) THEN RAISE EXCEPTION 'unexpected invoice audit access';END IF;
END $guard$;
-- Logic QA with synthetic fixtures only. No source tables or transaction records written.
CREATE TEMP TABLE ff360_invoice_fixture ON COMMIT DROP AS SELECT * FROM ff_private.ff360_invoice_reference_events WITH NO DATA;
INSERT INTO pg_temp.ff360_invoice_fixture(source_kind,source_id,order_id,branch_id,business_date,event_at,reference,source_status)
SELECT kind,gen_random_uuid(),ord::uuid,branch::uuid,day::date,now(),ref,'fixture'
FROM (VALUES
 ('original_receipt','00000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-000000000010','2026-12-04','TEST-SAME'),
 ('addition','00000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-000000000010','2026-12-04','TEST-SAME'),
 ('original_receipt','00000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-000000000010','2026-12-04','TEST-CROSS'),
 ('original_receipt','00000000-0000-0000-0000-000000000002','00000000-0000-0000-0000-000000000010','2026-12-04','TEST-CROSS'),
 ('original_receipt','00000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-000000000010','2026-12-04','TEST-UNLINKED'),
 ('burger_ticket',NULL,'00000000-0000-0000-0000-000000000010',NULL,'TEST-UNLINKED'),
 ('burger_ticket',NULL,'00000000-0000-0000-0000-000000000010',NULL,'TEST-SINGLE'),
 ('addition','00000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-000000000010','2026-12-04',NULL)
) x(kind,ord,branch,day,ref);
CREATE TEMP TABLE ff360_invoice_fixture_review ON COMMIT DROP AS
WITH refs AS (
 SELECT reference, count(*)::integer AS events,
 count(DISTINCT order_id)::integer AS linked_orders,
 count(DISTINCT branch_id)::integer AS branches,
 count(*) FILTER (WHERE order_id IS NULL)::integer AS unlinked_tickets,
 count(DISTINCT source_kind)::integer AS source_kinds
 FROM pg_temp.ff360_invoice_fixture WHERE reference IS NOT NULL GROUP BY reference
), same_scope AS (
 SELECT reference,count(*)::integer AS same_branch_day_groups FROM (
 SELECT reference,branch_id,business_date FROM pg_temp.ff360_invoice_fixture
 WHERE reference IS NOT NULL AND order_id IS NOT NULL AND branch_id IS NOT NULL AND business_date IS NOT NULL
 GROUP BY reference,branch_id,business_date HAVING count(DISTINCT order_id)>1
 ) s GROUP BY reference
)
SELECT r.reference,r.events,r.linked_orders,r.branches,r.unlinked_tickets,r.source_kinds,
 coalesce(s.same_branch_day_groups,0) same_branch_day_groups,
 CASE WHEN r.linked_orders>1 THEN 'cross_order_reference_review'
 WHEN r.unlinked_tickets>0 AND r.events>1 THEN 'unlinked_ticket_reference_review'
 WHEN r.events>1 THEN 'same_order_reference_reuse'
 ELSE 'single_reference' END AS review_class
FROM refs r LEFT JOIN same_scope s USING(reference);
DO $qa$ BEGIN
 IF (SELECT count(*) FROM pg_temp.ff360_invoice_fixture_review)<>4
 OR NOT EXISTS(SELECT 1 FROM pg_temp.ff360_invoice_fixture_review WHERE reference='TEST-SAME' AND review_class='same_order_reference_reuse' AND linked_orders=1 AND events=2 AND same_branch_day_groups=0)
 OR NOT EXISTS(SELECT 1 FROM pg_temp.ff360_invoice_fixture_review WHERE reference='TEST-CROSS' AND review_class='cross_order_reference_review' AND linked_orders=2 AND same_branch_day_groups=1)
 OR NOT EXISTS(SELECT 1 FROM pg_temp.ff360_invoice_fixture_review WHERE reference='TEST-UNLINKED' AND review_class='unlinked_ticket_reference_review' AND linked_orders=1 AND unlinked_tickets=1)
 OR NOT EXISTS(SELECT 1 FROM pg_temp.ff360_invoice_fixture_review WHERE reference='TEST-SINGLE' AND review_class='single_reference' AND events=1)
 THEN RAISE EXCEPTION 'invoice reference review fixture failed';END IF;
END $qa$;
COMMIT;
