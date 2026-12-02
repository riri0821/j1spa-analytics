-- =====================================================================
--  Rollback for 041_tighten_staff_permissions.sql.
--
--  Puts every grant, policy and function body that file changed back
--  exactly as it was - the 034 column grant on products, 032's two
--  `language sql` demand functions, the current_user_role() in
--  sql/supabase_schema.sql, the four `auth.role()` select policies, and
--  030's handle_new_user(). For the case where something breaks after 041
--  is applied and the fix has to wait.
--
--  It reopens all four holes: staff can read products.supplier and call
--  monthly_demand/monthly_demand_all again, a deactivated session works
--  against the API again, and a username collision fails a sign-up again.
--  Treat it as a way to buy an hour, not as a resting state.
--
--  It does NOT drop require_demand_access(). Nothing calls it once the two
--  bodies below are back, it is additive, and leaving it means 041 can be
--  re-applied without re-running this file in reverse. Drop it by hand if
--  you want the schema clean:
--    drop function if exists require_demand_access();
--
--  Safe to run whether or not 041 was applied: every statement is a grant,
--  a create-or-replace, or a drop-and-recreate of a policy.
--
--  One transaction, like 041. Run in a NEW query tab.
-- =====================================================================

begin;


-- ---------------------------------------------------------------------
--  1. products.supplier readable again: 034's step 1 grant, verbatim.
--
--  The revoke comes first for the same reason it does in 034 and 041 - a
--  table-level grant would otherwise swallow the column list and this file
--  would restore MORE than 034 left behind (unit_cost included).
-- ---------------------------------------------------------------------

revoke select on products from authenticated;
grant select (
  product_id, sku, name, category, brand, vehicle_compat, supplier,
  unit_price, reorder_point, stock_on_hand, is_active, source_type,
  created_at, updated_at
) on products to authenticated;


-- ---------------------------------------------------------------------
--  2. monthly_demand / monthly_demand_all: 032's bodies, with no guard
--  statement in front of the query. Single-statement `language sql`,
--  security invoker, stable, same signatures, same grants.
-- ---------------------------------------------------------------------

create or replace function monthly_demand(p_sku text)
returns table(year int, month int, units numeric)
language sql
stable
as $$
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

revoke execute on function monthly_demand(text) from public;
revoke execute on function monthly_demand(text) from anon;
grant execute on function monthly_demand(text) to authenticated, service_role;

create or replace function monthly_demand_all()
returns table(sku text, year int, month int, units numeric)
language sql
stable
as $$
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

revoke execute on function monthly_demand_all() from public;
revoke execute on function monthly_demand_all() from anon;
grant execute on function monthly_demand_all() to authenticated, service_role;


-- ---------------------------------------------------------------------
--  3. current_user_role() without the is_active test, and the four select
--  policies back to `auth.role() = 'authenticated'` - the scalar-subquery
--  form 037 left them in.
-- ---------------------------------------------------------------------

create or replace function current_user_role()
returns user_role
language sql
security definer
set search_path = public
stable
as $$
  select role from profiles where id = auth.uid();
$$;

drop policy if exists "products_select" on products;
create policy "products_select" on products for select
  using ((select auth.role()) = 'authenticated');

drop policy if exists "sales_select" on sales;
create policy "sales_select" on sales for select
  using ((select auth.role()) = 'authenticated');

drop policy if exists "sale_items_select" on sale_items;
create policy "sale_items_select" on sale_items for select
  using ((select auth.role()) = 'authenticated');

drop policy if exists "services_select" on services;
create policy "services_select" on services for select
  using ((select auth.role()) = 'authenticated');


-- ---------------------------------------------------------------------
--  4. handle_new_user() as 030 left it: the username is the metadata value
--  or the email's local part, with no collision handling.
--
--  Any username 041's fallback already wrote (base-<8 hex>) stays as it is.
--  It is a real, unique username on a real account; rewriting it would
--  change an account the owner may already have handed out.
-- ---------------------------------------------------------------------

create or replace function public.handle_new_user()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  insert into public.profiles (id, username, full_name, role)
  values (
    new.id,
    coalesce(new.raw_user_meta_data ->> 'username', split_part(new.email, '@', 1)),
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

-- a. supplier is selectable by `authenticated` again, and unit_cost is
--    still not. Expect exactly one row: products / supplier.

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

-- b. Neither demand function carries the guard any more. has_guard must be
--    false for both rows.

/*
select p.proname,
       pg_get_functiondef(p.oid) like '%require_demand_access()%' as has_guard
from pg_proc p
join pg_namespace n on n.oid = p.pronamespace
where n.nspname = 'public' and p.proname in ('monthly_demand', 'monthly_demand_all')
order by p.proname;
*/

-- c. current_user_role() sees a deactivated profile again: role_seen is
--    non-null for every account, is_active or not.

/*
select p.username, p.role, p.is_active,
       (select role from profiles where id = p.id) as role_seen
from profiles p
order by p.is_active, p.username;
*/

-- d. ...and the proof script agrees, with the holes open again:
--      cd web && node scripts/check-staff-access.mjs --expect=before
--
--    NOTE: the app half of item 3 is in web/src/app/api/settings/toggle-user,
--    not in this file. Any staff account deactivated while 041 was applied
--    is still BANNED in Supabase Auth and cannot sign in until it is
--    reactivated from Settings (or unbanned by hand). That is the flag and
--    the ban agreeing, which is the point - this file does not undo it.
