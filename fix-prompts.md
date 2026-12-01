# Fix prompts for the programmer session

Part A (A1–A3) is **done, committed (6402e5f), pushed and verified live**.
This file now holds **Part C: every remaining fix**, checked against the defense script.

Send one prompt at a time, in order. Paste each reply back to the engineer session for
review before sending the next. Any SQL comes back to the engineer before you run it.

## What each prompt does to the script / slides

| Prompt | Script impact |
|---|---|
| C0 ground rules | – |
| C1 small fixes | None. |
| C2 Next.js patch upgrade | **Makes Slide 9 true again.** "npm audit found 0 production vulnerabilities" is currently false (1 moderate, in Next.js 16.4.4). |
| C3 database permissions | None visible. Makes Slide 8 / Q&A ("staff cannot see… even through a direct request") stronger. Re-run the staff access test; the Slide 9 count (56 passed) may change. |
| C4 edit-sale prices | None. |
| C5 login hardening | None. The script never mentions the attempt limit. |
| C6 forecast accuracy | ⚠️ **Changes Slide 11 numbers**: model counts (186/146/145/49/43), the J1-0455 example (12.43 units, ~24 days) and the advisory counts (63/11/63/439). Send it only when you're ready to update those; the engineer will re-measure them for you. |

Dropped: **B3 (1,000-row truncation)**. It was checked live and isn't happening: the 2025 sales export has
11,954 rows, 2026 has 11,123, products 576. The Supabase Max Rows setting is raised on purpose.

---

## C0 — Context and ground rules (paste first, in a fresh programmer session)

```
Context for this session (read before doing anything):

Project: J1SPA, our capstone system for J1 Scooter Parts and Accessories, in this repo
(C:\Users\user\Desktop\j1spa-analytics). Next.js 16 app in web/ (deployed on Vercel from
main), PostgreSQL/Supabase SQL in sql/ (migrations applied by hand in the Supabase SQL
editor, in numeric order), Python FastAPI forecasting service in forecast-service/ (on
Render). Roles: owner (everything) and staff (sales + services only, no cost/profit).
Read README.md and web/AGENTS.md first.

How we work: a separate reviewer session writes the prompts I send you and reviews your
replies and diffs before anything is committed, applied or deployed. Our defense is this
week and the slides and script are final, so stability matters more than anything else.

Already done (commit 6402e5f, pushed and live): crash fixes in the ledger date filter,
forecast proxy, Settings/Products buttons; silent-failure fixes in the trackers, forecast
cache, product double-submit, staff deletion; and migration 040 (staff can no longer
insert into sales/sale_items/services directly) - applied live and tested.

Ground rules for every prompt I send you:
- Minimal fixes only. No refactors, renames, new features or unrelated changes.
- Don't change layout, styling, wording or displayed numbers unless the prompt says so.
  Some prompts allow a migration or a small visible change; each says exactly what.
  Anything beyond that: STOP and ask me first.
- Never apply SQL to the live database and never run a script with --apply yourself
  unless the prompt says so. Give me SQL plus a rollback file.
- Don't commit, push or deploy unless I ask.
- NO AI attribution anywhere: no Co-Authored-By, no "Generated with", no AI names in
  commit messages, PR text, code comments, docs or file names. Commits are authored by
  Tamara only (use the repo's existing git config; don't change it).
- When done, list every file changed with a one-line reason, plus the verification output.

Reply "ready" and wait for the first task.
```

---

## D1 — Fill the November data gap (send right after C0)

```
Task: fill the data gap from 3 November 2026 to now with the project's own top-up script,
web/scripts/simulate-recent-activity.mjs (see README.md section 7, "Seed and simulated
data", and "Topping it up"). The team, our TA and the client have approved this.
Keep the script's normal tagging exactly as it is: data_origin = 'simulated' in the
hidden column, plus the id ranges appended to web/scripts/simulated-ids.json. The tag is
invisible in the app (migration 035) and we need it to remove generated data cleanly
before the system is handed over to the real shop owner. Do not change the script.

Problem to solve first: the top-up starts after the LATEST sale_ts / service_ts /
movement_ts. On 27 Nov 2026 (~21:09-21:10 Manila) the reviewer ran a live test of
migration 040 as the owner and left untagged test rows that are now the latest rows:
  - sales: sale_id 159955 (note 'TEST 040 - undone', status 'voided') and its 2
    sale_items (J1-0141 qty 1, J1-0226 qty 1)
  - services: service_id 143 (service_type 'TEST 040 - undone', total 1.00, 'voided')
  - stock_movements: 4 rows on 27 Nov for J1-0141 and J1-0226 - a sale_decrement and a
    void_increment for each, referencing sale #159955. They net to zero per product.
Real activity otherwise ends on 2 Nov 2026, so the top-up would wrongly start on 27 Nov
and leave 3-26 Nov empty.

Step 1 (SQL for me to review, do NOT run it): write
sql/maintenance/2026-12-01_remove_040_test_rows.sql that, in ONE transaction:
  a. selects and shows exactly the rows above (by id / by sku + date + reference), and
     aborts (raise exception) unless it finds exactly 1 sale, 2 sale_items, 1 service and
     4 movements, all untagged (data_origin is null);
  b. checks those 4 movements are the LAST movements of J1-0141 and J1-0226, and that
     after removing them each product's last remaining balance_after still equals its
     products.stock_on_hand (39 and 61 at the time of the test) - abort otherwise;
  c. deletes them (sale_items before sales; movements; the service);
  d. re-checks the two ledgers end at stock_on_hand.
Also write a matching restore file that re-inserts the exact rows (overriding system
value) from a backup the script prints or stores first. Check how
web/scripts/cleanup-test-data.mjs did this on 3 Nov and follow the same safety pattern
if it fits better than plain SQL; tell me which approach you chose and why.

Step 2: run the top-up as a DRY RUN only (`cd web && node scripts/simulate-recent-activity.mjs`)
AFTER I tell you the cleanup has been applied. Paste me the full plan it prints
(start/end window, sales/services/deliveries counts, daily volume vs the seed, stockout
rate, ending stock, low-stock share, gross margin). Do not use --apply until I say so.

No commits yet.
```

---

## D2 — Tune the November fill so low stock stays realistic (send next; self-contained)

```
Context (in case this is a fresh session): J1SPA capstone repo at
C:\Users\user\Desktop\j1spa-analytics. Read README.md section 7 ("Seed and simulated
data") and web/AGENTS.md. Ground rules: minimal changes, never --apply or write to the
live database unless I say so, no commits, NO AI attribution anywhere (commit messages,
comments, docs, file names); commits are authored by Tamara only.

Where we are: we are filling the data gap from 2 Nov 2026 17:19 Manila (the last recorded
activity) to 30 Nov 2026 with the project's own top-up script,
web/scripts/simulate-recent-activity.mjs, keeping its normal hidden tagging
(data_origin = 'simulated' plus simulated-ids.json). Already done and applied live:
  - sql/maintenance/2026-12-01_remove_040_test_rows.sql (8 test rows from 27 Nov removed)
  - sql/maintenance/2026-12-01_remove_1113_test_rows.sql (18 test rows from 13 Nov removed)
  - the anchor reads 2026-11-02 on sales, movements and services; 0 untagged rows remain.
  - uncommitted: the new optional --until YYYY-MM-DD flag in the script (exclusive end).
Nothing has been written by the top-up yet. Nobody has recorded data since.

Problem: the dry run `cd web && node scripts/simulate-recent-activity.mjs --until 2026-12-01`
passes 4 of its 5 own goals but MISSES goal 4: products at/below reorder point fall from
63 (10.9%) to 5 (0.9%), because deliveries are placed proactively, before stock gets low.
That would empty Decision Support's Low Stock list and the dashboard's "Restocking items
(critical)" card, which our defense demo relies on. The rest of that dry run was good:
26.9 sales/day vs 26.1 (+3.0%), stockouts 0.46%, ending units 4,115 vs 3,867 (+6.4%),
gross margin 25.93% vs 25.93%, 780 sales / 1,079 lines / 146 services / 870 deliveries.

Task: find the smallest change to the simulated delivery rule that makes ALL FIVE goals OK
at once: daily sales within ~10%, stockout-trimmed/lost lines below 2%, ending units
within +/-10%, share at/below reorder point within +/-10pp of today's 10.9% (aim for
roughly 8-12%), gross margin within 2pp. For example: reorder when the balance reaches
the reorder point (reactive) instead of when it is projected to fall below it within the
lead time, or shorten that projection. Put it behind an opt-in flag (e.g.
--reorder-trigger at-rop) so the default behaviour is unchanged. Keep the fixed random
seed and the --until behaviour. Stock must never go negative.

Show me a small comparison table of the dry runs you tried (setting -> the five goal
results), then paste the full dry-run plan for the one you recommend, run with
--until 2026-12-01. Do not use --apply. No commits. List every file changed.
```

---

## C1 — Small app and forecast-service fixes

```
Fix these in web/ and forecast-service/. No database changes. Visible changes allowed
ONLY where an item says so.

1. CSV formula injection. web/src/lib/csv.js quotes " , and \n but not cells starting with
   = + - @ (or a leading tab / carriage return), and staff-typed sales.note is exported.
   Prefix such STRING cells with a single quote ('). Never touch numeric values (negative
   numbers must stay numbers). Also quote values containing a bare \r.

2. Export date presets use the browser's timezone. web/src/app/sales/ExportButton.js
   (~18-41) builds Today / This week / This month / This year from getFullYear()/getDate().
   Compute them in Asia/Manila using the existing helpers in web/src/lib/grossNetRange.js
   (the same way the Undo "today" check is done). Same labels, same UI.

3. Stock-in accepts decimal quantities (e.g. 2.5). web/src/app/stockin/StockInScreen.js
   (~78-79). Require a positive whole number. VISIBLE CHANGE ALLOWED: show a validation
   message in the screen's existing error area, styled like its other errors.

4. Load failures shown as "No sales recorded yet" / "No services recorded yet".
   sales/SalesScreen.js (~51), sales/ServicesScreen.js (~31), and the detail fetches in
   SalesScreen.js (~284), SalesTracker.js (~143), stockin/StockInTracker.js (~80) ignore the
   Supabase error. VISIBLE CHANGE ALLOWED, failure case only: show the screen's existing
   error style with a short message like "Couldn't load sales. Please refresh." Normal
   (successful) rendering must be identical.

5. Login lockout allows 4 wrong passwords, not 3. web/src/lib/loginLockout.js
   recordFailure uses `failCount <= MAX_ATTEMPTS` (MAX_ATTEMPTS = 3). The 3rd consecutive
   wrong password must lock. Keep the existing messages; make "attempts remaining" correct.
   Check checkLockout agrees.

6. Forecast service hardening (forecast-service/):
   a. main.py (~15, ~54): if FORECAST_SERVICE_KEY is empty or missing, reject every request
      (or refuse to start). Compare keys as bytes so a non-ASCII header gives 401, not 500.
   b. main.py (~71): clamp ?horizon= to 7..90 (the UI's range; Slide 5 says 7- to 90-day).
   c. An item with only ONE month of sales currently returns chosen=None,
      forecast_next_month 0.0 and a moving-average curve anyway (service.py ~311). Our
      defense script says: "An item with a single month of sales gets no forecast until a
      second month is recorded." Make the service match that: return the same
      insufficient-history response shape the UI already handles (no curve, no
      forecast numbers) for a single month. Check web/src/app/forecasting/ForecastWorkspace.js
      already shows a notice for it; if it doesn't, STOP and tell me before adding UI.
      Items with 2–23 months must keep their current behaviour (Simple Moving Average with
      a notice) exactly.

7. Docs only: README.md (~line 366) says 037_cache_rls_role_lookups.sql is "new and not yet
   applied". It IS applied live (confirmed 1 Dec 2026: stock_movements_select reads
   "(( SELECT current_user_role() AS current_user_role) = 'owner'::user_role)"). Update that
   sentence to say it is applied, and check the README's other migration-status notes for
   038, 039 and 040 (all applied live) so they say the same.

Verify: cd web && npm run lint && npm run check:ledger && npm run check:gross-net &&
npm run check:alerts && npm run check:advisory && npm run build. Run the forecast service's
evaluate.py / tests locally if possible. Report the pass counts for each check.
```

---

## C2 — Next.js security patch (restores the Slide 9 "0 vulnerabilities" claim)

```
Upgrade Next.js from 16.4.4 to the latest 16.4.x PATCH release only (16.4.6 at the time
of writing) in web/. Patch version only: no minor/major bumps, no other dependency
changes, no code changes unless the build fails (if it does, STOP and tell me). Also keep
eslint-config-next at the matching version if the project pins it.

Use npm install next@16.4.6 (and eslint-config-next@16.4.6 if present), not
`next upgrade --agent`, so nothing else changes.

Also, repo tidy-up: web/CLAUDE.md and web/AGENTS.md are files Next.js generates for AI
coding tools, and they're tracked in git, so they show on GitHub. Untrack them without
deleting them locally (git rm --cached web/CLAUDE.md web/AGENTS.md) and add both names to
web/.gitignore, so `next dev` re-creating them never shows up as a change again.

Verify: npm audit --omit=dev must report 0 vulnerabilities. Then npm run lint, all the
npm run check:* scripts, and npm run build. Report the audit output and pass counts.
```

---

## C3 — Database permission fixes (migration 041, plan first)

```
Database permission fixes. This prompt ALLOWS one new migration,
sql/migrations/041_tighten_staff_permissions.sql, plus 041_rollback.sql, plus the minimum
app changes the migration needs. Before editing anything, reply with your PLAN (what
changes in SQL and which web files must change) and wait for my OK. I will have the plan
reviewed first.

Background: owner and staff both use the Postgres role `authenticated`; owner/staff is
decided by current_user_role() (supabase_schema.sql ~123-131, cached per migration 037).
Owner-only data is served through SECURITY DEFINER owner_* functions (033/035/036). The
forecast service uses the service-role key.

1. Staff can read products.supplier via the public API. The final grant
   (034_lock_cost_columns.sql ~56-60) still lets authenticated read the supplier column,
   and 039 filled in real supplier names. Our script and README say staff never see
   supplier. Lock it the same way 034 locked the cost columns: revoke the column from
   authenticated and serve it to the owner through the existing owner path. Find every
   reader first (grep "supplier" in web/src: ledger page, ProductsScreen, StockInScreen,
   StockInTracker, CategoryProductPicker, searchFilter, export/products, products/save,
   reorder-point) and list in your plan which ones read through the user's session and
   must change. No screen may look different for the owner.

2. Staff can call monthly_demand and monthly_demand_all (032 ~105, ~134). They aren't
   revoked, so staff can pull per-SKU demand series (no cost data, but staff have no
   analytics). The owner's Decision Support calls monthly_demand_all with the OWNER's
   session, and the forecast service uses service_role, so a plain revoke from
   authenticated would break the owner. Restrict them to owner + service_role (e.g. a role
   check inside, or an owner_ wrapper). Keep monthly_demand_all a single fast call; see the
   comment in web/src/lib/decisionSupport.js (~226-235) about why it isn't paged.

3. Deactivated users keep working. Deactivation (profiles.is_active) is only enforced in
   web/src/proxy.js and the login route; current_user_role() ignores it, and
   web/src/app/api/settings/toggle-user/route.js (~37) only flips the flag. A deactivated
   staff member's existing session still works against the API (confirm_sale,
   record_service, reads).
   Fix both halves: (a) in the migration, make current_user_role() return null for an
   inactive profile, and make confirm_sale / record_service / undo_sale / undo_service /
   edit_sale reject an inactive caller; check the sales/services *_select policies, which
   use auth.role() = 'authenticated', not current_user_role(). (b) In toggle-user, ban the
   auth user on deactivate (admin.auth.admin.updateUserById(id, { ban_duration: ... })) and
   lift the ban on reactivate, so refresh tokens stop working. Never allow deactivating
   the owner.

4. Adding staff fails on a username collision. handle_new_user (030 ~81) falls back to the
   email's local part for profiles.username, which is unique, so adding juan@a.com after
   juan@b.com fails the whole sign-up. Make the fallback unique (e.g. append a short
   suffix on collision). Don't change existing usernames.

Rollback: 041_rollback.sql must restore the exact previous definitions.
Mirror the final state into sql/supabase_schema.sql AFTER I confirm it's applied (not now).

Verify (after my OK and your edits): lint + build + all check:* scripts. Update
web/scripts/check-staff-access.mjs with probes for items 1–3 (staff cannot read
products.supplier, cannot call monthly_demand_all, inactive staff cannot confirm_sale) and
tell me how to run it with --expect=after once the migration is applied.
```

---

## C4 — Editing an old sale re-prices it at today's prices (migration 042)

```
Bug in edit_sale (final definition: sql/migrations/035_hide_provenance_and_names.sql
~395-428). It deletes the sale's lines and re-inserts every line at the product's CURRENT
unit_price and unit_cost, so correcting anything on an old sale after a price change
silently rewrites total_amount, total_cost and the margin history.

This prompt ALLOWS one migration: sql/migrations/042_edit_sale_keep_prices.sql plus
042_rollback.sql (restoring the exact 035 definition). Change ONLY the pricing: a product
that was already on the sale keeps its original unit_price and unit_cost from the old
line; a product newly added during the edit uses current prices. Everything else in
edit_sale (owner-only guard, stock hand-back and re-decrement, ledger movements, row
locking order, Manila handling) must stay byte-for-byte the same. Show me a diff of the
function body against 035.

Don't apply it. Give me the SQL and a manual test: as owner, edit a sale from before a
price change by changing only its note/customer, and confirm total_amount is unchanged.
```

---

## C5 — Login hardening

```
Login security. Reply with your PLAN first and wait for my OK, because part of this may
depend on our Supabase plan and dashboard settings.

1. The lockout can be bypassed. web/src/lib/loginLockout.js is enforced only in
   web/src/app/api/auth/login/route.js, but the Supabase anon key is public, so password
   guesses can go straight to <SUPABASE_URL>/auth/v1/token?grant_type=password and skip
   it. Find out what our Supabase plan supports:
   - a "Password verification attempt" Auth Hook that applies the same lockout in the
     database (check whether our plan includes Auth Hooks of this type), or
   - Supabase Auth rate limits (Dashboard -> Authentication -> Rate Limits) tightened for
     sign-ins.
   Recommend one. Do NOT add a CAPTCHA or anything visible on the login page.
   Also fix README.md (~line 390), which says the login route is the only place a password
   is checked.

2. Parallel requests to the login route all pass checkLockout before any recordFailure.
   Make check-and-record atomic (one SECURITY DEFINER SQL function with a row lock on the
   login_lockouts row, service_role only) in a migration 043 + rollback. Behaviour for a
   normal user must be identical (same messages, lock on the 3rd wrong password).

3. web/src/app/api/auth/forgot-password/route.js builds the emailed reset link from
   new URL(request.url).origin. Use a configured site URL env var (NEXT_PUBLIC_SITE_URL or
   similar; add it to web/.env.local.example), falling back to the request origin only in
   development. Tell me exactly what to set in Vercel.

List any Supabase dashboard / Vercel settings I need to change by hand, step by step.
```

---

## C6 — Forecast accuracy (⚠️ changes Slide 11 numbers; send last)

```
Forecast accuracy fixes in forecast-service/. These WILL change forecast numbers; that is
expected and approved. Keep the API response shape and the UI unchanged.

1. History stops at the last month with a sale, and the current partial month is treated
   as complete. monthly_demand (sql/supabase_schema.sql ~1093) only returns months that
   had a sale; service.py (~220) fills gaps only between the first and last sale month.
   An item last sold in June gets a "next month = July" forecast from June-level demand,
   so forecasts are too high and days_to_depletion too optimistic. Fix: extend the
   zero-filled monthly index to the last COMPLETE month in Asia/Manila, and exclude the
   current partial month from training and back-testing. Check _daily_curve's start_rate
   (~262) still makes sense. Keep the 24-month threshold and the short-history behaviour.

2. The Holt-Winters back-test scores a different model than the one it forecasts with.
   evaluate.py (~172) trains on y[:i], which with 24–29 months is under 24 points, so
   models.py (~82) fits the NON-seasonal variant, while forecast_path (models.py ~135)
   fits the SEASONAL one on the full series. Make the back-test and the final forecast use
   the same variant for a given series (decide the variant once from the full series
   length and use it in both).

Keep selection by lowest MSE over the six-month back-test (Slides 7 and 11 describe this).

Verify locally with a small synthetic series, and show me a before/after forecast for an
item whose last sale was several months ago. Don't deploy; I'll tell you when.
```

---

### Checked and working (no action)
- Logged out: every page redirects to login; every API returns 401/405.
- The redirect guard on the password-reset link holds.
- Dashboard, ledgers, exports (no truncation), role checks, forecasts all working live.
- ⚠️ Never run `034_rollback.sql` or `035_rollback.sql`.
