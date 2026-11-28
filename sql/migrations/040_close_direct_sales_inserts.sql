-- =====================================================================
--  040 - Close the direct INSERT path into sales, sale_items and services.
--
--  THE HOLE
--
--  037 left three policies that admit any logged-in session:
--
--    sales_insert       with check ((select auth.role()) = 'authenticated')
--    sale_items_insert  with check ((select auth.role()) = 'authenticated')
--    services_insert    with check ((select auth.role()) = 'authenticated')
--
--  auth.role() is 'authenticated' for the owner and for staff alike, so
--  these are not an owner/staff distinction - they say "anyone with a
--  login", and a login plus the publishable anon key is all the public
--  Supabase REST API asks for. Every rule a sale is supposed to obey -
--  enough stock on hand, the row's user_id being the caller, the timestamp
--  being now, the cost captured from the product at the time - lives inside
--  confirm_sale / record_service / edit_sale, not in the policy. A direct
--  insert skips all of it.
--
--  What that gives a staff account:
--
--   * Stock conjured out of nothing. Insert a sale_items row with
--     quantity 500 against one of their own sales from today, then call
--     undo_sale on that sale. undo_sale loops over sale_items and adds each
--     line's quantity back to products.stock_on_hand, writing a
--     void_increment movement for it - so 500 units arrive that were never
--     taken out, and the stock ledger shows an ordinary-looking void.
--   * Invented sales and services. total_amount, sale_ts/service_ts and
--     user_id are all caller-supplied on a direct insert, so rows can be
--     backdated, attributed to a colleague, or given any figure at all.
--     sales_kpi_summary, dashboard_gross_net_range and the Sales Tracker
--     read these tables, so the invented rows land in the owner's KPIs.
--
--  THE FIX, AND WHY IT BREAKS NOTHING
--
--  Nothing in the app inserts into these three tables directly. Every write
--  goes through a SECURITY DEFINER function:
--
--    confirm_sale    012  sales + sale_items
--    record_service  013  services
--    edit_sale       035  sale_items
--    undo_sale       033  (reads sale_items, writes stock_movements)
--    undo_service    033
--
--  A security-definer function runs as its owner, which is not subject to
--  the caller's RLS policies or table privileges, so none of them notices
--  this file. Checked against web/src and web/scripts before writing it:
--  the only client-side writes to sales/services are the five .rpc() calls
--  in src/app/sales/SalesScreen.js and src/app/sales/ServicesScreen.js, and
--  the only direct inserts anywhere are in the seed/simulation scripts
--  (simulate-recent-activity.mjs, backfill-ledger.mjs, cleanup-test-data.mjs),
--  which hold the service-role key. service_role keeps its own privileges
--  and bypasses RLS, so those scripts are untouched too.
--
--  Both halves are applied, and either one alone would be enough:
--    * dropping the policy leaves RLS on with no INSERT policy, which
--      denies;
--    * revoking the privilege denies before RLS is ever consulted.
--  Together the table is shut whichever way a future migration reopens one
--  of them by accident. Only the INSERT privilege is revoked: SELECT stays
--  exactly as 034/035 left it, so the Sales Tracker and the sale-detail
--  reads carry on.
--
--  NOT TOUCHED, deliberately: sales_select, sale_items_select,
--  services_select, sales_owner_write, services_owner_write, and every
--  policy on products, profiles, stock_movements, alerts and
--  advisory_overrides. stock_movements_insert is already owner-only (026)
--  and api/products/save still needs it for an opening-stock row.
--
--  Rollback: sql/migrations/040_rollback.sql puts the three policies back
--  exactly as 037 wrote them, and re-grants the privilege.
--
--  SAFE TO RUN against real data - no table data is touched, only policies
--  and privileges. Run in a NEW query tab, as ONE statement batch so the
--  begin/commit holds.
-- =====================================================================


-- ---------------------------------------------------------------------
--  BEFORE (read-only). Uncomment and run first if you want the baseline.
--
--  (a) should show the three *_insert policies with the
--  `(select auth.role()) = 'authenticated'` check; (b) should show INSERT
--  listed for anon and authenticated on all three tables.
-- ---------------------------------------------------------------------

/*
select tablename, policyname, cmd, with_check
from pg_policies
where schemaname = 'public'
  and tablename in ('sales', 'sale_items', 'services')
order by tablename, policyname;

select table_name, grantee, privilege_type
from information_schema.role_table_grants
where table_schema = 'public'
  and table_name in ('sales', 'sale_items', 'services')
  and grantee in ('anon', 'authenticated')
  and privilege_type = 'INSERT'
order by table_name, grantee;
*/


begin;

-- 1. The policies. Dropped, not rewritten: there is no correct caller to
--    write a check for, because the only legitimate writers are definer
--    functions that never consult a policy in the first place.
drop policy if exists "sales_insert" on sales;
drop policy if exists "sale_items_insert" on sale_items;
drop policy if exists "services_insert" on services;

-- 2. The privilege. Supabase grants it to both roles by default on every
--    table in `public`, which is why the policy was the only thing standing
--    in the way. anon is included for completeness - it could never satisfy
--    the old check - so that neither role can reach INSERT again if a
--    default grant is re-applied.
revoke insert on sales      from anon, authenticated;
revoke insert on sale_items from anon, authenticated;
revoke insert on services   from anon, authenticated;

commit;


-- ---------------------------------------------------------------------
--  VERIFY (read-only unless noted). Uncomment and run after the above.
-- ---------------------------------------------------------------------

-- a. The three policies are gone. MUST return 0 rows.

/*
select tablename, policyname, cmd, with_check
from pg_policies
where schemaname = 'public'
  and policyname in ('sales_insert', 'sale_items_insert', 'services_insert');
*/

-- b. Neither role holds INSERT on any of the three. MUST return 0 rows.

/*
select table_name, grantee, privilege_type
from information_schema.role_table_grants
where table_schema = 'public'
  and table_name in ('sales', 'sale_items', 'services')
  and grantee in ('anon', 'authenticated')
  and privilege_type = 'INSERT'
order by table_name, grantee;
*/

-- c. Everything else on these tables survived: sales_select,
--    sale_items_select, services_select, sales_owner_write and
--    services_owner_write - five rows, no *_insert among them.

/*
select tablename, policyname, cmd, qual, with_check
from pg_policies
where schemaname = 'public'
  and tablename in ('sales', 'sale_items', 'services')
order by tablename, policyname;
*/

-- d. The denial itself, from a staff session, without leaving the editor.
--    Put a real staff profiles.id in the two places marked STAFF_UUID.
--    Each insert MUST fail with "permission denied for table ..." - the
--    rollback at the end undoes the transaction either way, so nothing is
--    written even if one unexpectedly succeeds.
--
--    Run the whole block as one batch.

/*
begin;
set local role authenticated;
set local request.jwt.claims = '{"sub":"STAFF_UUID","role":"authenticated"}';

-- Expected: ERROR permission denied for table services
insert into services (user_id, user_role, service_type, total_amount)
values ('STAFF_UUID', 'staff', 'direct insert probe', 1);

rollback;
*/

-- e. And that the app's own path still works - this is the one that
--    matters. See the manual test in the handover notes: record a sale and
--    a service as staff, then undo both. The five RPCs are unchanged by
--    this file, so a failure here would mean something other than 040.
--
--    The staff-access sweep has no insert probes, but it confirms the reads
--    on these tables are still open:
--      cd web && node scripts/check-staff-access.mjs --expect=after
