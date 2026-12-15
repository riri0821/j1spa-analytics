-- =====================================================================
--  Rollback for 040_close_direct_sales_inserts.sql.
--
--  Puts the three INSERT policies back exactly as 037 wrote them - the
--  wrapped `(select auth.role()) = 'authenticated'` form, which is the
--  state 040 was applied on top of - and re-grants the INSERT privilege
--  040 revoked. Both halves are needed: the policy alone cannot admit an
--  insert while the privilege is revoked, and the privilege alone cannot
--  while RLS has no INSERT policy to satisfy.
--
--  THIS REOPENS THE HOLE. With these back, any logged-in session can write
--  sales, sale_items and services rows directly through the public API,
--  including the quantity-500 sale_items row that turns into free stock on
--  undo_sale. It is here for the case where something unexpected turns out
--  to have been inserting directly and the real fix has to wait - a way to
--  buy an hour, not a resting state. If you run this, the thing to find out
--  is WHICH caller needed it, because nothing in web/src or web/scripts
--  did when 040 was written.
--
--  Safe to run whether or not 040 was applied: every statement is either a
--  drop-and-recreate of a policy or an idempotent grant. Run in a NEW query
--  tab, as ONE statement batch so the begin/commit holds.
-- =====================================================================

begin;

-- The privilege first, so the window in which a policy exists without the
-- grant behind it is the fail-closed order rather than the other way round.
grant insert on sales      to anon, authenticated;
grant insert on sale_items to anon, authenticated;
grant insert on services   to anon, authenticated;

-- Byte-identical to 037_cache_rls_role_lookups.sql.
drop policy if exists "sales_insert" on sales;
create policy "sales_insert" on sales for insert
  with check ((select auth.role()) = 'authenticated');

drop policy if exists "sale_items_insert" on sale_items;
create policy "sale_items_insert" on sale_items for insert
  with check ((select auth.role()) = 'authenticated');

drop policy if exists "services_insert" on services;
create policy "services_insert" on services for insert
  with check ((select auth.role()) = 'authenticated');

commit;


-- ---------------------------------------------------------------------
--  VERIFY (read-only). Uncomment and run after the above.
--
--  Three policies back, with the wrapped check, and INSERT listed for both
--  roles on all three tables (six rows).
-- ---------------------------------------------------------------------

/*
select tablename, policyname, cmd, with_check
from pg_policies
where schemaname = 'public'
  and policyname in ('sales_insert', 'sale_items_insert', 'services_insert')
order by tablename;

select table_name, grantee, privilege_type
from information_schema.role_table_grants
where table_schema = 'public'
  and table_name in ('sales', 'sale_items', 'services')
  and grantee in ('anon', 'authenticated')
  and privilege_type = 'INSERT'
order by table_name, grantee;
*/
