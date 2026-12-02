-- =====================================================================
--  041 - four database permission holes a staff session could still use.
--
--  DO NOT RUN THIS UNTIL THE WEB CHANGES IN THE SAME CHANGE SET ARE
--  DEPLOYED. Step 1 takes products.supplier away from `authenticated`,
--  which the owner's own session is too - exactly like 034 and the cost
--  columns. From that deployment on, the Stock-In screen and the
--  per-product ledger read supplier through owner_product_catalog()
--  instead; run this against the previous code and the Supplier column on
--  Stock In and the Supplier detail on the ledger go blank.
--
--  Rollback: sql/migrations/041_rollback.sql restores every definition and
--  grant this file changes, exactly as it was.
--
--  WHAT THIS CLOSES
--
--   1. products.supplier was readable by any staff session. 034's final
--      grant re-granted it by name, and 039 filled the column with the real
--      supplier names, so "staff never see supplier" was true in the UI and
--      false in the database. Closed the way 034 closed cost: revoke the
--      column from `authenticated` and serve it to the owner through the
--      owner_* path, which is security definer and so not subject to column
--      privileges at all.
--
--   2. monthly_demand() and monthly_demand_all() were granted to
--      `authenticated` with no check inside (032). Staff have no analytics
--      screen at all, but either call handed a per-SKU monthly demand series
--      to any staff session holding the anon key. They are now
--      owner-or-service_role. There is no money in them; the point is that
--      staff have no business reading the sales history in bulk.
--
--   3. A deactivated staff member kept working. profiles.is_active was
--      enforced only in web/src/proxy.js and the login route, so a session
--      that already existed when the owner deactivated the account could
--      still reach PostgREST directly - confirm_sale, record_service, every
--      read - because current_user_role() never looked at is_active. Step 3
--      makes the database itself refuse. The app half (banning the auth user
--      so refresh tokens stop working) is in api/settings/toggle-user.
--
--   4. Adding a second staff member whose email local part was already taken
--      failed the whole sign-up: handle_new_user() fell back to
--      split_part(email, '@', 1) for profiles.username, which is unique, so
--      juan@b.com could not be added after juan@a.com. Step 4 makes the
--      fallback unique. No existing username changes - the trigger only ever
--      runs on insert.
--
--  WHAT IS DELIBERATELY NOT TOUCHED
--
--    * stock_movements.supplier keeps its grant. That table is already
--      owner-only at the row level (034 step 4), and the ledger's movement
--      rows show the supplier each stock-in came from.
--    * UPDATE and INSERT on products.supplier. Only SELECT is revoked, so
--      api/products/save and set_product_supplier() still write it.
--    * The grants on monthly_demand/monthly_demand_all, and both function
--      bodies. The check is a statement in front of the query, not a changed
--      query and not a changed grant - see step 2.
--    * The five write RPCs (confirm_sale, record_service, undo_sale,
--      undo_service, edit_sale). Every one of them already opens with
--      `v_role := current_user_role(); if v_role is null then raise`, so
--      step 3 makes all five refuse a deactivated caller without touching a
--      single body. The message they raise is "No profile found for this
--      account."
--    * profiles_select, which stays `auth.uid() = id or ... 'owner'`: the
--      login route reads the caller's own profile row to tell them the
--      account is deactivated, and that read has to keep working.
--    * service_role, throughout. The forecast service, the seed and stats
--      scripts and the CSV export routes bypass RLS and hold their
--      privileges separately.
--
--  One transaction: a half-applied permission change is the one state
--  nobody can reason about. ADDITIVE to data - no row is written anywhere in
--  this file. Run in a NEW query tab. Mirrored into sql/supabase_schema.sql
--  once it is applied.
-- =====================================================================

-- ---------------------------------------------------------------------
--  PRE-CHECK (read-only). RUN THIS FIRST, BEFORE THE TRANSACTION BELOW.
--
--  Step 3 makes current_user_role() return NULL for a profile whose
--  is_active is false. If the OWNER's row were ever is_active = false, that
--  would take the whole system away from the owner the moment this file is
--  applied - every owner_* function, every owner-only policy, the dashboard,
--  Decision Support, Stock In, and Settings, which is the only screen that
--  could set the flag back. Nothing in the app can produce that state
--  (api/settings/toggle-user refuses any account whose role is not 'staff',
--  and refuses the caller's own id), but the flag is a plain column and this
--  takes one query to rule out.
--
--  The owner row MUST come back with is_active = true. If it does not, or if
--  it returns no row at all, DO NOT APPLY THIS FILE - fix the flag first:
--    update profiles set is_active = true where role = 'owner';
-- ---------------------------------------------------------------------

/*
select username, role, is_active from profiles where role = 'owner';
*/


begin;


-- ---------------------------------------------------------------------
--  STEP 1 - products: everything except unit_cost AND supplier.
--
--  034's step 1 with `supplier` removed from the grant list. The
--  table-level grant has to go first: a table-level SELECT is the union of
--  itself and every column grant, so revoking the column alone would change
--  nothing.
--
--  The owner's path to it already exists and already returns the column:
--  owner_product_catalog() (033), which the Products screen has read since
--  034. The two screens that read products.supplier through the user's own
--  session - Stock In's picker and quick-entry catalog, and the per-product
--  ledger's detail row - read it from that function from this deployment on.
-- ---------------------------------------------------------------------

revoke select on products from authenticated;
grant select (
  product_id, sku, name, category, brand, vehicle_compat,
  unit_price, reorder_point, stock_on_hand, is_active, source_type,
  created_at, updated_at
) on products to authenticated;


-- ---------------------------------------------------------------------
--  STEP 2 - monthly_demand(p_sku) and monthly_demand_all() become
--  owner-or-service_role.
--
--  WHY A GUARD STATEMENT AND NOT A REWRITTEN BODY
--
--  Both functions are `language sql`, security invoker, stable. A
--  `language sql` body may hold several statements: every one of them runs,
--  and the LAST one is the function's result. So the guard goes in front of
--  the existing query as its own statement, and the query itself is 032's,
--  character for character - same signature, same return type, same grants,
--  same plan, same numbers.
--
--  The alternative - converting both to plpgsql and prefixing the guard to a
--  `return query` - would have rewritten the query twice over, and both
--  rewrites are the kind that fail quietly:
--
--    * monthly_demand_all() declares `sku text` and selects p.sku, which is
--      varchar(40). A `language sql` function coerces that when it is
--      created; a plpgsql `return query` checks it per row at run time and
--      fails with "structure of query does not match function result type".
--      That is migration 036 again, and 036 was found in production.
--    * both queries read `group by year, month` / `order by year, month` -
--      the names of their own OUT columns. Inside plpgsql those names are
--      variables as well as output columns, which is the ambiguity
--      #variable_conflict exists for. Resolved the wrong way it does not
--      error: it groups by a null constant and returns one row per SKU
--      holding the all-time total, which is a wrong number on Decision
--      Support and in every forecast.
--
--  Neither risk is worth taking for a role check, so neither query is
--  retyped. require_demand_access() raises; the query under it is 032's.
-- ---------------------------------------------------------------------

-- Raises unless the caller may read demand history in bulk. A separate
-- function because the two callers below are `language sql` and cannot raise
-- on their own.
--
-- `is distinct from`, not `<>`: current_user_role() is NULL for a caller
-- with no profile row (and, from step 3 below, for a deactivated one), and
-- `NULL <> 'owner'` is NULL, which a plpgsql IF skips - the guard would fail
-- open on exactly the caller it exists to stop. Same rule as 033.
--
-- current_user, not auth.role(): PostgREST switches the Postgres role on
-- every request from the JWT's role claim, so the forecast service and the
-- seed/stats scripts arrive as `service_role` and both humans arrive as
-- `authenticated`. postgres and supabase_admin are the SQL editor and the
-- platform's own jobs, which can read these tables directly anyway.
create or replace function require_demand_access()
returns boolean
language plpgsql
stable
set search_path = public
as $$
begin
  if current_user not in ('service_role', 'postgres', 'supabase_admin')
     and current_user_role() is distinct from 'owner' then
    raise exception 'Owner access only.';
  end if;
  return true;
end;
$$;

revoke execute on function require_demand_access() from public;
revoke execute on function require_demand_access() from anon;
grant execute on function require_demand_access() to authenticated, service_role;

-- One SKU's units per month. Read by the forecast service with the
-- service-role key; no user session in the app calls it. Query unchanged.
create or replace function monthly_demand(p_sku text)
returns table(year int, month int, units numeric)
language sql
stable
as $$
  select require_demand_access();

  select
    extract(year from (s.sale_ts at time zone 'Asia/Manila'))::int as year,
    extract(month from (s.sale_ts at time zone 'Asia/Manila'))::int as month,
    sum(si.quantity)::numeric as units
  from sale_items si
  join sales s    on s.sale_id = si.sale_id
  join products p on p.product_id = si.product_id
  where p.sku = p_sku and s.status = 'confirmed'
  group by year, month
  order by year, month;
$$;

-- The same series for every SKU in one call, which is what Decision Support
-- uses, with the OWNER's session. Still ONE call: see the comment in
-- web/src/lib/decisionSupport.js about why it is not paged. Query unchanged.
create or replace function monthly_demand_all()
returns table(sku text, year int, month int, units numeric)
language sql
stable
as $$
  select require_demand_access();

  select
    p.sku,
    extract(year from (s.sale_ts at time zone 'Asia/Manila'))::int as year,
    extract(month from (s.sale_ts at time zone 'Asia/Manila'))::int as month,
    sum(si.quantity)::numeric as units
  from sale_items si
  join sales s    on s.sale_id = si.sale_id
  join products p on p.product_id = si.product_id
  where s.status = 'confirmed'
  group by p.sku, year, month
  order by p.sku, year, month;
$$;

-- Grants unchanged from 032, repeated so this file states the end state.
revoke execute on function monthly_demand(text) from public;
revoke execute on function monthly_demand(text) from anon;
grant execute on function monthly_demand(text) to authenticated, service_role;

revoke execute on function monthly_demand_all() from public;
revoke execute on function monthly_demand_all() from anon;
grant execute on function monthly_demand_all() to authenticated, service_role;


-- ---------------------------------------------------------------------
--  STEP 3 - a deactivated account loses its role, and the four select
--  policies that never asked for one start asking.
--
--  current_user_role() is what every write RPC and almost every policy
--  decides on. Adding `and is_active` to it is the whole of the database
--  half: a deactivated caller has no role, so
--
--    * confirm_sale, record_service, undo_sale, undo_service and edit_sale
--      all raise 'No profile found for this account.' at their existing
--      null-role guard;
--    * every policy that reads current_user_role() - stock_movements,
--      alerts, advisory_overrides, products_write, the owner write policies
--      - denies, because NULL is not 'owner';
--    * the owner_* functions refuse, for the same reason.
--
--  is_active is `boolean not null default true`, so there is no third state
--  to handle and no existing account changes meaning.
--
--  Unchanged: security definer (policies call it, and it reads profiles,
--  which has an RLS policy of its own - without definer it would recurse),
--  stable, `set search_path = public`, signature, return type.
--
--  Then the four select policies written `auth.role() = 'authenticated'`.
--  auth.role() reads the JWT's role claim, which a deactivated account's
--  unexpired access token still carries, so products, sales, sale_items and
--  services stayed readable to a session issued before the deactivation.
--  `current_user_role() is not null` is the same answer for every active
--  account (both roles have a role) and NULL - deny - for a deactivated one
--  and for a caller with no profile row.
--
--  Each wrapped in a scalar subquery, per 037: a bare call in a row filter
--  is re-evaluated for every row, and current_user_role() is itself a
--  profiles lookup.
-- ---------------------------------------------------------------------

create or replace function current_user_role()
returns user_role
language sql
security definer
set search_path = public
stable
as $$
  select role from profiles where id = auth.uid() and is_active;
$$;

drop policy if exists "products_select" on products;
create policy "products_select" on products for select
  using ((select current_user_role()) is not null);

drop policy if exists "sales_select" on sales;
create policy "sales_select" on sales for select
  using ((select current_user_role()) is not null);

drop policy if exists "sale_items_select" on sale_items;
create policy "sale_items_select" on sale_items for select
  using ((select current_user_role()) is not null);

drop policy if exists "services_select" on services;
create policy "services_select" on services for select
  using ((select current_user_role()) is not null);


-- ---------------------------------------------------------------------
--  STEP 4 - handle_new_user(): a unique username fallback.
--
--  api/settings/add-staff sends full_name and nothing else, so every account
--  the owner creates takes its username from the email's local part.
--  profiles.username is unique, so the second juan@... failed the INSERT,
--  which failed the trigger, which failed the whole auth.admin.createUser
--  call - the owner saw a database error and no account was created.
--
--  The suffix is the first 8 hex digits of the new auth user's own id, so it
--  is unique by construction, needs no loop and no retry, and cannot collide
--  with a second account created in the same moment. left(.., 55) keeps the
--  result inside username's varchar(64).
--
--  Only the username expression changes: role is still hard-coded 'staff'
--  (030), full_name still falls back the same way, and the trigger itself is
--  untouched. Existing rows are untouched - this runs on insert only.
-- ---------------------------------------------------------------------

create or replace function public.handle_new_user()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  v_base     text;
  v_username text;
begin
  v_base := coalesce(new.raw_user_meta_data ->> 'username', split_part(new.email, '@', 1));
  v_username := v_base;
  if exists (select 1 from public.profiles where username = v_username) then
    v_username := left(v_base, 55) || '-' || left(replace(new.id::text, '-', ''), 8);
  end if;

  insert into public.profiles (id, username, full_name, role)
  values (
    new.id,
    v_username,
    coalesce(new.raw_user_meta_data ->> 'full_name', split_part(new.email, '@', 1)),
    -- Hard-coded, NOT read from raw_user_meta_data: that metadata is
    -- supplied by whoever makes the sign-up request, so reading a role out
    -- of it let a /auth/v1/signup call create its own owner account. See
    -- sql/migrations/030_fix_profiles_role_escalation.sql.
    'staff'
  );
  return new;
end;
$$;

commit;


-- ---------------------------------------------------------------------
--  VERIFY (read-only). Uncomment and run after the above.
-- ---------------------------------------------------------------------

-- a. products: the columns `authenticated` may select. Neither supplier nor
--    unit_cost may appear in the list.

/*
select string_agg(column_name, ', ' order by ordinal_position) as selectable
from information_schema.column_privileges
where grantee = 'authenticated'
  and table_schema = 'public'
  and table_name = 'products'
  and privilege_type = 'SELECT';
*/

-- b. The same question the other way round. MUST return 0 rows.

/*
select table_name, column_name
from information_schema.column_privileges
where grantee = 'authenticated'
  and table_schema = 'public'
  and privilege_type = 'SELECT'
  and (table_name, column_name) in (
    ('products', 'supplier'),
    ('products', 'unit_cost')
  );
*/

-- c. The two demand functions kept their grants and their bodies, and now
--    have the guard in front of the query. authenticated, service_role,
--    has_guard and body_unchanged must all be true for both rows, and
--    security_definer must stay false.

/*
select p.proname,
       has_function_privilege('authenticated', p.oid, 'EXECUTE')        as authenticated,
       has_function_privilege('service_role',  p.oid, 'EXECUTE')        as service_role,
       p.prosecdef                                                      as security_definer,
       pg_get_functiondef(p.oid) like '%require_demand_access()%'        as has_guard,
       pg_get_functiondef(p.oid) like '%at time zone ''Asia/Manila''%'   as body_unchanged
from pg_proc p
join pg_namespace n on n.oid = p.pronamespace
where n.nspname = 'public' and p.proname in ('monthly_demand', 'monthly_demand_all')
order by p.proname;
*/

-- d. The series still comes back whole, in one call (5,000+ rows for the
--    real catalog). The SQL editor runs as postgres, which the guard lets
--    through, so this proves the BODY. The guard itself is proved from a
--    real staff session in (g).

/*
select count(*) as rows, count(distinct sku) as skus, min(year) as first_year
from monthly_demand_all();
*/

-- e. current_user_role() ignores a deactivated profile. One row per account;
--    role_seen must be null exactly where is_active is false.

/*
select p.username, p.role, p.is_active,
       (select role from profiles where id = p.id and is_active) as role_seen
from profiles p
order by p.is_active, p.username;
*/

-- f. The four select policies now ask for a role.

/*
select tablename, policyname, qual
from pg_policies
where schemaname = 'public'
  and cmd = 'SELECT'
  and tablename in ('products', 'sales', 'sale_items', 'services')
order by tablename;
*/

-- g. The whole thing end to end, as a real staff session - supplier,
--    monthly_demand_all and a deactivated session's confirm_sale included:
--      cd web && node scripts/check-staff-access.mjs --expect=after
