-- FF360 opening and development acceptance preflight; aggregate only, no writes.
-- PASS is bounded evidence, not permission to open balances or launch.
with gates as (
 select 'financial' as gate, enabled from ff_private.ff360_financial_dev_gate
 union all select 'gl', enabled from ff_private.ff360_gl_dev_gate
 union all select 'inventory', enabled from ff_private.ff360_inventory_dev_gate
), private_tables as (
 select c.oid,c.relname,c.relrowsecurity from pg_class c join pg_namespace n on n.oid=c.relnamespace
 where n.nspname='ff_private' and c.relkind in ('r','p')
), acl as (
 select t.relname,r.role from private_tables t cross join (values ('anon'),('authenticated')) r(role)
 where has_table_privilege(r.role,t.oid,'SELECT,INSERT,UPDATE,DELETE,TRUNCATE,REFERENCES,TRIGGER')
), journals as (
 select e.id,e.sealed,count(l.id) as lines,coalesce(sum(l.debit),0) as debit,coalesce(sum(l.credit),0) as credit
 from ff_private.ff360_gl_entries e left join ff_private.ff360_gl_lines l on l.entry_id=e.id group by e.id,e.sealed
), checks as (
 select 'GATE-01' id,case when count(*)=3 and count(*) filter(where enabled is false)=3 then 'PASS' else 'REVIEW' end status, count(*)::bigint observed,'three development gates closed' criterion from gates
 union all select 'ACL-01',case when count(*)>0 and bool_and(relrowsecurity) then 'PASS' else 'REVIEW' end,count(*),'all private tables RLS enabled' from private_tables
 union all select 'ACL-02',case when count(*)=0 then 'PASS' else 'REVIEW' end,count(*),'no direct anon/authenticated table privileges' from acl
 union all select 'BR-01',case when count(*)=3 then 'PASS' else 'REVIEW' end,count(*),'three active branches' from public.ff_branches where active
 union all select 'GL-01',case when count(*)=0 then 'NOT_EXERCISED' when count(*) filter(where sealed is not true or lines<2 or debit<>credit or debit<=0)=0 then 'PASS' else 'REVIEW' end,count(*),'existing journals sealed and balanced; empty is not proof' from journals
 union all select 'OPEN-01',case when count(*)=0 then 'BLOCKED_SOURCE' else 'REVIEW' end,count(*),'approved chart reference and accounts must be verified before openings' from ff_private.ff360_gl_accounts where active
 union all select 'OPEN-02',case when count(*)=0 then 'BLOCKED_SOURCE' else 'REVIEW' end,count(*),'cashbox opening evidence requires individual approval' from ff_private.ff360_cashbox_opening_drafts
 union all select 'OPEN-03',case when count(*)=0 then 'BLOCKED_SOURCE' else 'REVIEW' end,count(*),'warehouse references require verified approval' from ff_private.ff360_inventory_warehouses where active
 union all select 'OPEN-04',case when count(*)=0 then 'BLOCKED_SOURCE' else 'REVIEW' end,count(*),'inventory materials require verified registration' from ff_private.ff360_inventory_materials
 union all select 'OPEN-05',case when count(*)=0 then 'BLOCKED_SOURCE' else 'REVIEW' end,count(*),'inventory opening balances require physical count and valuation approval' from ff_private.ff360_inventory_balances
 union all select 'OPEN-06','REVIEW',count(*),'shift records; no financial opening approval inferred' from ff_private.ff360_cashbox_shifts
) select id,status,observed,criterion from checks order by id;
