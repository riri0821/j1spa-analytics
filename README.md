# J1SPA: Data-Driven Business Analytics & Decision Support System

Web application for **J1 Scooter Parts and Accessories**: direct sales entry, stock-in,
product management, manual service records, an owner analytics dashboard, five-model
demand forecasting, and a rule-based decision-support layer, all behind one
role-gated interface (owner / staff).

Hosted on the public internet (Vercel + Supabase), reachable from anywhere, not just
on-site.

---

## 1. Stack

| Layer | Technology |
|---|---|
| Web app | Next.js 16 (App Router, plain JavaScript, not TypeScript: a deliberate Phase 0 choice) |
| Database + Auth | Supabase (Postgres, Row Level Security, Supabase Auth) |
| Hosting | Vercel, deploying `web/` as the project root |
| Forecasting | FastAPI (Python) microservice, `forecast-service/`, deployed separately on Render |
| Email | Resend (password-reset links) |

There is **no ETL/warehouse layer**. The dashboard, forecasting, and decision-support
pages all read live from one operational Postgres schema (`sql/supabase_schema.sql`),
via SQL views (`vw_daily_sales`, `vw_monthly_sales`, `vw_product_velocity`) computed on
the fly rather than a separately-synced star schema.

---

## 2. Roles

* **owner** → full access: dashboard, forecasting, decision support, per-product
  stock ledgers, products, sales entry, stock-in, services, settings (staff
  account management).
* **staff** → sales entry + services only. No stock-in, cost, gross profit,
  analytics, forecasts, or advisories.

Enforced at the page level (role check + redirect) and at the database level, not
just hidden in the UI.

### What staff may change after recording it

| | owner | staff |
| --- | --- | --- |
| Record a sale or service | yes | yes |
| **Edit** a confirmed sale | any sale, any date | **no** |
| **Undo** a sale or service | any record, any date | their own, from the current Manila day only |

Editing is owner-only from `035_hide_provenance_and_names.sql`. It is not a
correction to one row: `edit_sale` hands back the stock every old line took,
deletes and re-inserts the lines, re-decrements stock for the new ones, and
writes a `void_increment` and a `sale_decrement` per product - so a staff edit
was a staff-initiated rewrite of the ledger and of `products.stock_on_hand`.
Before 035 staff could do that to their own sales on any date.

Undo is deliberately left with staff: it is the fix for the mistake they are
most likely to have just made, it is bounded to their own records and to today
in Manila, and it reverses a sale rather than rewriting one. The same-day limit
is compared in `Asia/Manila` inside `undo_sale`/`undo_service`, and the screens
use the same Manila date rather than the browser's, so the Undo link and the
function agree.

The Edit link and the edit panel are not rendered for staff at all, and
`edit_sale` refuses them regardless - the screen and the database say the same
thing, which is the point of doing both.

### How "staff never see cost or profit" is enforced

Row Level Security alone cannot do this. Owner and staff both authenticate as the
Postgres role `authenticated`, and RLS decides which ROWS a role may read, never
which columns. So until migration 034 the split was real in the UI and cosmetic
in the database: a staff session holding the publishable anon key could read
`products.unit_cost`, `sales.total_cost`, `sale_items.unit_cost` and
`line_cost`, `stock_movements.unit_cost`, `vw_product_velocity.gross_profit_90d`,
and call `sales_kpi_summary()`, `dashboard_margin_trend()` and
`dashboard_gross_net_range()`, whose `net` is profit.

Two mechanisms close it, and they work together:

1. **Column privileges** (`034_lock_cost_columns.sql`). `select` is revoked from
   `authenticated` on `products`, `sales`, `sale_items` and `stock_movements`,
   then granted back on the non-cost columns only. `vw_product_velocity` and the
   three cost-bearing functions are revoked outright. This takes the cost columns
   from the OWNER too, because the owner is `authenticated` as well, which is the
   point: there is no privilege that separates them.
2. **Owner-checked functions** (`033_add_owner_cost_access.sql`). Seven
   `security definer` functions with a fixed `search_path`, each opening with
   `if current_user_role() <> 'owner' then raise exception`. A definer function
   runs as its own owner, so column privileges do not apply inside it, and the
   role check is what decides who gets an answer. These are how the owner screens
   reach cost: `owner_product_catalog`, `owner_product_performance`,
   `owner_sales_kpi_summary`, `owner_margin_trend`, `owner_gross_net_range`,
   `owner_stockin_log`, `owner_stockin_by_supplier`.

`stock_movements`, `alerts` and `advisory_overrides` also become owner-only at the
row level: no staff screen reads any of them, which was checked in the code before
the policies changed.

`service_role` is untouched throughout. The forecast service, the seed scripts and
the CSV export routes hold their privileges separately, and the export routes use
the service-role client behind `requireOwner()`.

**Checked, not asserted.** `web/scripts/check-staff-access.mjs` creates a
temporary staff user through the admin API, signs in as that user with the anon
key the browser uses, and tries every cost column, view and function in turn,
then confirms staff can still do their job (read the product fields Sales Entry
needs, read sales and services, reach `confirm_sale`, and still reach
`undo_sale` and `undo_service`). It deletes the temporary user in a `finally`
block.

Three of its groups belong to 035 rather than 034 and hold in either `--expect`
mode: that `edit_sale` refuses staff and a caller with no profile row while undo
does not, that `data_origin` is unreadable by staff, and that
`profile_names()` returns a colleague's display name and nothing else. They
report FAIL or SKIP until 035 is applied, which is accurate - that is the state
035 changes.

```bash
cd web
node scripts/check-staff-access.mjs --expect=before   # before 034: cost reads succeed
node scripts/check-staff-access.mjs --expect=after    # after 034: they must all fail
```

It checks the owner side too, and for the opposite failure. Everything above
asks what staff cannot reach, which cannot notice an owner screen that is
simply broken - and that is what migration 036 was: two `owner_*` functions
erroring on their declared return types, the dashboard and Stock-In Tracker
empty in production, every staff check green. So a second temporary user is
created and promoted to owner with the service-role client, and it calls all
seven `owner_*` functions plus the reads the owner screens do directly. **Rows
coming back is the bar.** The one real owner account is read before and after
and compared, and the temporary owner is deleted in the same `finally` block
with its absence confirmed.

### Creating accounts

There is deliberately **no code path that creates an owner.** `handle_new_user()`
always writes `role = 'staff'`, ignoring any role in the sign-up metadata. That
metadata is supplied by whoever makes the sign-up request, so trusting it let a
single `/auth/v1/signup` call mint its own owner account. Promote the owner by hand,
once, in the Supabase SQL editor:

```sql
update profiles set role = 'owner' where username = 'you@example.com';
```

Two settings that matter:

* **"Allow new users to sign up" must be OFF** in Supabase → Authentication →
  Sign In / Providers. Staff accounts are created by the owner through `/settings`
  (service-role), which doesn't need public sign-up; leaving it on lets anyone
  create a working staff login against the project's anon key.
* `profiles` has **no update policy**. RLS has no column-level grain, so a
  self-service "update your own profile" policy also covered `role`. See
  `sql/migrations/030_fix_profiles_role_escalation.sql`. The only write to
  `profiles` in the whole app is `api/settings/toggle-user`, which uses the
  service-role client and bypasses RLS.

---

## 3. Project layout

```
web/                        the live application
  src/app/
    dashboard/               owner analytics. A hero card (gross profit margin with
                              a 90-day sparkline, total units in stock, critical
                              restocking count), Stock by Category as a donut with
                              the unit total in the centre and a "Show all
                              categories" list, the Gross & Net chart with a
                              calendar period picker (Day/Week/Month/Year), Top 5
                              best-selling parts, and the Tracking table (Balance
                              column, each SKU links to its ledger)
    forecasting/              5-model demand forecasting workspace (owner)
    decision-support/          low-stock / demand-spike / overstock advisories,
                                with owner-settable manual overrides per SKU
    ledger/[sku]/             per-product stock ledger (stock card): derived
                               opening balance, every stock movement, running
                               balance, date range in Manila time (owner)
    sales/                    Sales Entry, Services, Sales Tracker (owner + staff;
                               the tracker's peso totals are owner-only)
    stockin/                  Stock In + Stock-In Tracker (owner)
    products/                  product catalog management (owner)
    settings/                  staff account management (owner)
    login/, reset-password/, auth/confirm/
    api/                       server routes: CSV exports, the forecast-service
                                proxy, Supabase Admin-API actions, decision-support
                                override writes
  src/components/            shared across screens:
    CategoryProductPicker      category filter plus product search, used by Sales
                                Entry, Stock In and Products
    DateWindowPicker           the Day/Week/Month/Year period picker and its
                                calendar popover; the period lives in the URL
    PaginationControls         the count plus prev/next strip, with optional
                                First/Last, a page indicator and a jump box
    RowSizeSelect              rows-per-page (10/20/50), remembered per list
  src/lib/                   Supabase client/server/admin factories, plus:
    ledger.js                  builds a product's stock card: opening balance, one
                                row per movement, totals, and the paging maths
    grossNetRange.js           calendar period maths (day, Mon-Sun week, month,
                                year) in Manila time, shared by all three pickers
    alertsBatch.js             decides whether a Decision Support run differs from
                                the last one recorded, so `alerts` stops repeating
    pageSize.js                page size and page number for the paginated lists
    searchFilter.js            escapes user search text into PostgREST filters
    loginLockout.js            escalating login lockout and the password-reset quota
    decisionSupport.js         the rule engine: low stock, demand spike, overstock
    analytics.js               the dashboard's server-side figures
  src/proxy.js               Next.js 16's renamed middleware.js. Refreshes the auth
                              session, redirects signed-out and deactivated users,
                              and lets /api/* through to each route's own check
  scripts/                   node scripts, never bundled by Next:
    *.check.mjs                unit checks for the pure libraries, no database
                                needed: npm run check:ledger, check:gross-net,
                                check:backfill, check:alerts
    backfill-ledger.mjs        rebuilds every product's ledger chain backwards from
                                its stock_on_hand (run once, before the simulation)
    simulate-recent-activity.mjs  tops up sales/services from the last recorded
                                event to now, or fills an earlier window with
                                --from/--to
    cleanup-test-data.mjs      finds the hand-entered test rows and removes them,
                                recomputing every affected ledger chain; backs up
                                first and verifies the backup before writing
    restore-test-data-cleanup.mjs  undoes that cleanup from its backup file
    verify-gapfill.mjs,
    verify-cleanup.mjs         read-only checks that each of those did what it
                                said: chains consistent, no negative balances,
                                totals as expected
    check-staff-access.mjs     signs in as a temporary staff user, and a
                                temporary promoted owner, and proves what each
                                session can and cannot reach - including that
                                the owner screens come back with ROWS
    rls-timing.mjs             times the reads whose cost an RLS policy decides
                                (the stock ledger, Decision Support), as both
                                roles; how 037 was measured
    simulated-ids.json         the id ranges each run inserted
    backups/                   local only, gitignored: whole customer rows

forecast-service/            FastAPI microservice: SMA / WMA / Linear Regression /
                              ARIMA / Holt-Winters, rolling backtest + model
                              selection, called over HTTP from web/'s
                              /api/forecast/[sku] route

sql/
  supabase_schema.sql         full schema (tables, RLS policies, RPC functions) -
                               source of truth for a from-scratch setup
  migrations/NNN_*.sql        every change since, numbered in the order it was
                               applied; each mirrored into supabase_schema.sql
```

---

## 4. Local development

### Web app

```bash
cd web
npm install
cp .env.local.example .env.local   # fill in from Supabase/Resend/Render - see that file
npm run dev
```

Open <http://localhost:3000>.

### Forecast service

Only needed if you're changing forecasting logic. The deployed one on Render is what
the web app calls by default.

```bash
cd forecast-service
python -m venv .venv
.venv\Scripts\activate              # or source .venv/bin/activate
pip install -r requirements.txt
cp .env.example .env                # fill in Supabase service-role key + shared key
uvicorn main:app --reload
```

### Keeping the forecast service warm

Render's free tier spins the service down after ~15 minutes idle, and the next
request waits 30-50s for it to boot. That cold start, not the statistics, is the
biggest part of a slow "Run comparison"; the five-model fit itself is ~0.6s.

The service's `/health` endpoint is unauthenticated by design
(`forecast-service/main.py`), so anything that can make an HTTPS request can keep
the instance up - no key, no secret, no repository variable.

**The scheduler in use is pg_cron**, installed by
`sql/migrations/025_add_forecast_warm_cron.sql`. It calls `net.http_get()` against the
service's `/health` every 5 minutes from the Supabase database this project
already runs, with no third-party account in the loop:

```sql
select cron.schedule('keep-forecast-warm', '*/5 * * * *',
  $job$ select net.http_get('https://j1spa-dss.onrender.com/health') $job$);
```

Two other things also ping it:

* `/forecasting` calls `/api/cron/warm-forecast` when the owner opens the page, so
  the boot overlaps with them picking a SKU instead of with their first click.
  That route hits `/health` too, and authorizes either an owner session or a
  scheduler presenting `Authorization: Bearer $CRON_SECRET`.
* `.github/workflows/keep-forecast-warm.yml` pings `/health` **directly**, not
  through the Next.js route, on a `*/5` schedule. It is installed and works on
  `workflow_dispatch`, but GitHub queues scheduled runs on a best-effort basis and
  did not fire the schedule reliably - which is why pg_cron does the real work. It
  needs no secret; override the target with a repository variable
  `FORECAST_HEALTH_URL` only if the service moves.

Not Vercel Cron: the Hobby plan runs cron jobs at most once a day, which cannot
cover a 15-minute idle timeout.

Budget note: Render's free tier allows 750 instance-hours a month and keeping one
service always-on uses ~730 of them. Stop the ping when the service doesn't need to
be responsive - `select cron.unschedule('keep-forecast-warm');`, and disable the
GitHub workflow if it is enabled.

---

## 5. Database

`sql/supabase_schema.sql` is the full from-scratch schema. Every change since the
initial migration has also shipped as its own small, additive migration file, in
`sql/migrations/`, numbered in the order it was applied (`001_` first). They are safe
to run against a live database with real data, and are kept in sync with
`supabase_schema.sql` so a fresh setup and an already-running one stay equivalent.
Each file's header comment says what it depends on, if anything; apply unapplied ones
in number order via the Supabase SQL Editor.

Every migration through `041_tighten_staff_permissions.sql` has been applied to the
live database.
See [Creating accounts](#creating-accounts) for the manual owner promotion and the
Auth setting that goes with `030_fix_profiles_role_escalation.sql`.

**033 and 034 are ordered around a deploy, which is unusual here and matters.**

| | |
| --- | --- |
| `033_add_owner_cost_access.sql` | Run **before** deploying. Purely additive: it adds the owner-checked functions and revokes nothing, so the running code keeps working and the new functions sit unused. |
| `034_lock_cost_columns.sql` | Run **after** the deploy is live. Restrictive: it revokes the cost columns, the view and the three original functions. Run it against a deployment that still reads them directly and those screens break at once. |
| `034_rollback.sql` | Puts every grant and policy 034 changed back exactly as it was, if something breaks before there is time to fix it. It reopens the hole, so it buys an hour rather than being somewhere to stay. |

Confirm with `node scripts/check-staff-access.mjs --expect=after` once 034 is in.

`035_hide_provenance_and_names.sql` goes **before** deploying the code that reads
`profile_names()`, and is additive in the same sense: it adds a column and a
function and changes one function's `order by`. It does rewrite table data - it
moves the seed/simulated tags out of `note` into `data_origin` - so run the
dry-run count at the top of the file first and check the figures it reports.
`035_rollback.sql` puts the notes back from `data_origin` and drops the column.
The seed scripts (`backfill-ledger.mjs`, `simulate-recent-activity.mjs`,
`cleanup-test-data.mjs` and the verifiers) read `data_origin`, so they need 035
applied before they will run.

`036_fix_owner_function_types.sql` **was applied by hand on 3 Nov**, with the
owner dashboard and Stock-In Tracker empty in production: two `owner_*`
functions declared a return type their query did not produce (`units_90d`
numeric against bigint, `recorded_by` text against `varchar(128)`), and a
plpgsql `return query` only notices that when it returns a row - so zero rows
never failed and nothing caught it. The file is the record of the fix and is
idempotent. Its header carries the audit of the other six `return query`
functions.

`037_cache_rls_role_lookups.sql` is **applied** (confirmed live on 1 Dec 2026). It rewrites
all 18 RLS policies to call `current_user_role()`, `auth.uid()` and
`auth.role()` inside a scalar subquery, so each is evaluated once per statement
rather than once per row. Same logic, no table data touched. Before it, a staff
read of `stock_movements` hit the statement timeout at ~8.2 s rather than
returning empty, because the policy ran a `profiles` lookup for each of 279,362
rows; the owner paid the same per-row cost on the stock ledger and Decision
Support. `037_rollback.sql` puts the direct calls back.

`041_tighten_staff_permissions.sql` is **applied** (confirmed live on 3 Dec 2026),
and like 034 it was ordered around a deploy: the web changes went to Vercel first,
then the migration. It closes four permission holes, in one transaction.

| | |
| --- | --- |
| `products.supplier` | Still granted to `authenticated` by 034's final grant, and filled with the real supplier names by 039 - so any staff session could read every supplier the shop buys from, while the script and this file said they could not. Revoked, and served to the owner through `owner_product_catalog()`, exactly as 034 served cost. The Stock-In screen takes it as a `product_id -> supplier` map and the per-product ledger looks up the one SKU it shows; `stock_movements.supplier` keeps its grant, since that table is already owner-only at the row level. |
| `monthly_demand`, `monthly_demand_all` | Executable by staff with no check inside, which handed out the per-SKU sales history to any staff session. Owner-or-`service_role` now. The check is `require_demand_access()` called as a STATEMENT in front of each query, not a plpgsql guard: a `language sql` body may hold several statements, every one runs and the last is the result, so the queries themselves are untouched. A plpgsql `return query` would have needed a cast on `sku` (the 036 failure) and would have made `group by year, month` ambiguous with the OUT columns of the same name - which does not error, it groups by a null constant and returns the all-time total per SKU. |
| Deactivated accounts | `profiles.is_active` was enforced only in `proxy.js` and the login route, so a session issued before the owner deactivated the account kept working against PostgREST - `confirm_sale`, `record_service`, every read. `current_user_role()` now returns NULL for an inactive profile, so the five write RPCs stop at the null-role guard they already had, and `products`/`sales`/`sale_items`/`services` ask for a role instead of just a signed-in JWT. The app half is in `api/settings/toggle-user`, which bans the auth user as well as flipping the flag, so the refresh token stops working; `api/auth/login` turns that ban into the existing "deactivated" message rather than a wrong-password one, and does not count it against the lockout. |
| Username collisions | `handle_new_user()` fell back to the email's local part for `profiles.username`, which is unique, so adding `juan@b.com` after `juan@a.com` failed the whole sign-up. The fallback now appends the first 8 hex digits of the new auth user's id on collision. No existing username changes - the trigger runs on insert only. |

Run the read-only PRE-CHECK at the top of the file before applying it: the owner's
profile must be `is_active = true`, or the `current_user_role()` change would take
the system away from the owner, Settings included. `041_rollback.sql` restores 034's
grant, 032's two function bodies, the previous `current_user_role()`, the four select
policies and 030's `handle_new_user()`. It does not lift any ban already placed on a
deactivated account - the flag and the ban are meant to agree.

Confirm with `node scripts/check-staff-access.mjs --expect=after`, which gained a
group for supplier and demand and one for a session signed in before its account was
deactivated: 77 passed, 0 failed when 041 went live.

Multi-table writes (`confirm_sale`, `edit_sale`, `undo_sale`, `record_stock_movements`,
`record_service`, `undo_service`) are Postgres RPC functions: `security definer`,
row-locking and atomic, because PostgREST alone can't do a locking multi-statement
transaction in one call.

---

## 6. Security

* **Role checks on every page and route.** Each owner-only page re-reads the
  caller's role server-side and redirects; every route under `src/app/api/`
  calls `requireOwner()` (ten of them) or does the same two checks inline
  (`api/forecast/[sku]`), except `api/cron/warm-forecast`, which authorizes
  against `CRON_SECRET` or an owner session, and the two auth routes, which are
  public by design.
* **Login is server-side.** `api/auth/login` is the only place a password is
  checked, so the escalating lockout cannot be skipped by the browser: 3 failed
  attempts lock the account for 30s, and a repeat within five minutes moves up a
  ladder of 30s, 5min, 15min, 30min, 1hr, held in the `login_lockouts` table.
* **Password reset is rate limited.** Three requests per address and ten per IP
  per hour, counted in the same table, consumed before the account lookup so the
  limiter cannot be used to probe which addresses exist. The response is the same
  constant message either way.
* **No public sign-up, no self-service profile updates.** `handle_new_user()`
  always writes `role = 'staff'`, and `profiles` has no update policy at all:
  RLS has no column-level grain, so "update your own row" also covered `role`
  (`030_fix_profiles_role_escalation.sql`).
* **Anonymous access revoked.** All three reporting views run with
  `security_invoker = true` so the underlying RLS applies, and `anon` holds no
  privilege on them; `execute` on every function in `public` is revoked from
  `anon` and `PUBLIC` and granted only to `authenticated` and `service_role`,
  with default privileges set so the next function added inherits that
  (`031_fix_audit_batch_1.sql`).
* **Security headers.** `next.config.mjs` sends `X-Content-Type-Options`,
  `Referrer-Policy`, `X-Frame-Options: DENY`,
  `Content-Security-Policy: frame-ancestors 'none'` and a `Permissions-Policy`
  on every path, and `poweredByHeader: false` drops `X-Powered-By`.
* **Non-negative product figures.** `products` carries check constraints on
  `unit_cost`, `unit_price`, `reorder_point` and `stock_on_hand`
  (`031_fix_audit_batch_1.sql`), with `api/products/save` rejecting negatives
  with a 400 before they get that far.

* **Cost and profit are owner-only in the database**, not only in the UI: column
  privileges on the four tables that carry them, plus seven owner-checked
  security-definer functions for the owner screens that need them
  (`033_add_owner_cost_access.sql`, `034_lock_cost_columns.sql`). See
  [How "staff never see cost or profit" is enforced](#how-staff-never-see-cost-or-profit-is-enforced).

---

## 7. Seed and simulated data

The database is **not** real shop data. Two generators produced what is in it, and
both tag their rows so they can be told apart from anything genuine.

The tag lives in `data_origin` on `sales`, `services` and `stock_movements`:
`'seed'`, `'simulated'`, or NULL for a row somebody entered. It used to sit in
`note`, which the Sales screen, the edit-sale panel and both CSV exports all
show - so a staff member reading a sale was being told "simulated" by a column
meant for their own notes. Migration 035 moved it to its own column, which
`authenticated` has no select grant on: only the service-role scripts read it.
`note` is now only ever a note somebody typed.

| Where it came from | Period | Tag |
| --- | --- | --- |
| Seed sales + the ledger backfill | 1 Jan 2020, 08:35 → 30 Sep 2026, 17:50 | `stock_movements.data_origin = 'seed'` |
| `simulate-recent-activity.mjs` | 8 Oct 2026 → the last run | `data_origin = 'simulated'` on sales, services and movements |
| The same script in gap mode (`--from`/`--to`) | 1 to 6 Oct 2026 | the same tags. Added to fill the window between the seed's end and the simulated month, which read as a demand dip |
| Hand-entered test rows | 30 Sep to 6 Oct 2026 | **removed on 3 Nov 2026**, see below |

`web/scripts/simulated-ids.json` records every simulation run: the window it covered
and the exact `sales` / `services` id ranges it inserted, plus a `howToRemove` list.
The id ranges predate `data_origin` and are kept as a second record; either one
identifies the same rows.

### The hand-entered test data has been removed

Testing the app by hand left rows that carried no tag at all, so they could
only be found by evidence: untagged and dated after the seed's last sale
(30 Sep 2026, 17:50 Manila). `scripts/cleanup-test-data.mjs` found and removed
them on **3 November 2026**:

| | |
| --- | --- |
| 8 sales | `sale_id` 1 and 2 on the evening of 30 Sep, and 156467 to 156472 on 3-6 Oct. One carried `note = 'a'`, one the brand `'tagpe'` |
| 16 sale_items | theirs, plus the test product's |
| 25 stock_movements | their decrements, the stock-ins entered by hand at 19:48-20:27, and the test product's whole chain |
| 2 services | `'wash'` and `'brake'`, neither on the agreed list |
| 1 product | SKU `123` ("aaa"), inactive, outside the `J1-####` pattern |

Removing them shifted 80 `balance_after` values and 8 `stock_on_hand` figures,
because deleting a movement moves every later balance in that product's chain.
Two products, J1-0044 and J1-0283, would have gone negative: the hand-entered
stock-ins had supplied units that later simulated sales already consumed. Each
got one `stock_in` tagged `data_origin = 'simulated'`, placed just before the row that would
have gone negative and sized by the simulation's own delivery rule (10 and 8
units), with the product's own supplier and unit cost. Their ids are in
`simulated-ids.json` under `mode: "cleanup-restock"`.

Active stock went from 3,856 to **3,867**, which is the dry run's 3,849 plus
those 18 units. Every one of the 576 products' chains still walks end to end
and ends at its `stock_on_hand`, with no negative balance anywhere across
279,362 movements.

### Backups, and putting it back

`scripts/cleanup-test-data.mjs` writes a full backup before it touches a row,
reads it back off disk, and checks it against the plan table by table and id
by id. It refuses to write if anything does not match.

```bash
cd web
node scripts/cleanup-test-data.mjs                  # dry run, the default
node scripts/cleanup-test-data.mjs --backup-only    # write and verify the backup, change nothing
node scripts/cleanup-test-data.mjs --apply
node scripts/verify-cleanup.mjs <backup.json> --expect-stock 3867
node scripts/restore-test-data-cleanup.mjs <backup.json>   # dry run; --apply to undo
```

**`web/scripts/backups/` is gitignored and must stay that way.** It holds
whole customer rows, including names, contact numbers and addresses.

The restore puts back the overwritten `balance_after` and `stock_on_hand`
values directly and deletes the rescue restocks, but it cannot re-insert a
deleted row on its own: every id column here is
`bigint generated always as identity`, and Postgres needs
`overriding system value` to accept an explicit one, which PostgREST cannot
express. So it prints that SQL instead, ready to paste. Restoring with fresh
ids would be worse than useless, because `sale_items.sale_id` and
`stock_movements.reference` both point at the originals.

### Topping it up

The simulation fills the gap between the latest recorded sale or service and now, so
running it again adds only the days since the last run. It never writes a future
timestamp.

```bash
cd web
node scripts/simulate-recent-activity.mjs            # dry run - prints the whole plan, writes nothing
node scripts/simulate-recent-activity.mjs --apply    # write it
```

The dry run is the default and prints the full plan: daily volume against the seed,
stockout rate, ending stock, low-stock share and gross margin. Read it before
applying. On `--apply` the inserted id ranges are appended to `simulated-ids.json`.

It must run **after** `scripts/backfill-ledger.mjs --apply`, which anchors every
product's ledger on `products.stock_on_hand`; the simulation then moves that figure.

### Removing it before real use

`simulated-ids.json` carries this list; in short:

```sql
delete from stock_movements where data_origin = 'simulated';
delete from sale_items where sale_id in (select sale_id from sales where data_origin = 'simulated');
delete from sales where data_origin = 'simulated';
delete from services where data_origin = 'simulated';
-- or, equivalently, by the id ranges from runs[] in simulated-ids.json:
-- delete from services where service_id between <first> and <last>;
```

The hand-entered rows are already gone, with a backup kept locally, as described
above.

Then restore `products.stock_on_hand` from the `backup` schema, or recompute it from
the remaining ledger. Dropping the seed history as well means also deleting
`data_origin = 'seed'` movements and the sales behind them, at which point you are
starting from an empty catalog. That is the honest way to begin with real data.

---

## 8. Known limitations

**The data is simulated.** Everything above. No figure on any screen describes a real
month of trading, and the dashboard should be read as a demonstration that the
pipeline works, not as a finding about the business.

**Gross margin is flat at ~25.93%.** The seed generator priced the catalog at a 35%
markup over cost (559 of 577 products sit at exactly 1.35, the rest between 1.336
and 1.50), so the margin is arithmetically pinned near 0.35 / 1.35 = 25.93%. Measured
over all 253,313 `sale_items`: ₱260,274,527.50 revenue against ₱192,793,516.01 cost,
a margin of **25.9269%**. The dashboard's trailing-90-day figure only lifts off it (to
~26.2%) where simulated services, which are labour with no recorded cost, are mixed
in. A real catalog varies by category, supplier and season; none of that variation
exists here, so the margin sparkline is near-flat by construction rather than because
the shop is unusually consistent. Read it as "the arithmetic works", not as a finding.

**Forecasting has a cold start.** The forecast microservice runs on Render's free
tier, which spins the instance down after about 15 minutes idle. The next request
then waits 30-50s for the container to boot, far longer than the ~0.6s the model
fitting itself takes. Two things hide it: a pg_cron ping every ~10 minutes
(`sql/migrations/025_add_forecast_warm_cron.sql`) and `/api/cron/warm-forecast`,
which `/forecasting` calls on mount so the boot overlaps with picking a SKU. Neither
is a guarantee. If both are off, the first "Run comparison" of the day is slow. A
paid instance removes the behaviour entirely.

