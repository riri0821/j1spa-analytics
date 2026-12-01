-- =====================================================================
--  MAINTENANCE - DATA ONLY. No schema change, no function change, no
--  policy change, no grant change, no application change.
--
--  Second of two. 2026-12-01_remove_040_test_rows.sql removed the 8 rows
--  left by the migration-040 test on 27 Nov 2026; this removes the 18 rows
--  left by the functional-test session on 13 Nov 2026 Manila, which are
--  what still holds the top-up's anchor at 13 Nov. Run that file first (it
--  has been applied); this one is independent of it and touches none of
--  the same rows.
--
--  THE 18 ROWS, all of them untagged (data_origin is null) and all on the
--  Manila day 2026-11-13:
--
--      sales            3 rows   159951 (00:32, J1-0055, 432.00),
--                                159953 (13:02, J1-0455, 94.50, later
--                                        edited), 159954 (13:43, J1-0455,
--                                        94.50) - all status 'voided'
--      sale_items       3 rows   255797 (159951, J1-0055, qty 1),
--                                255799 (159953, J1-0455, qty 1),
--                                255800 (159954, J1-0455, qty 1)
--      services         2 rows   141 (13:06), 142 (13:44), 'Test service',
--                                100.00, status 'voided'
--      stock_movements 10 rows   J1-0055: 279392 sale_decrement -1
--                                (sale:159951), 279393 void_increment +1
--                                (undo:159951)
--                                J1-0455: 343458 -2 (sale:159953),
--                                343459 +2 and 343460 -1 (edit:159953),
--                                343461 +1 (undo:159953), 343462 stock_in
--                                +10 (13:29) and 343463 adjustment -10
--                                (13:31), both with NO reference,
--                                343464 -1 (sale:159954), 343465 +1
--                                (undo:159954)
--
--  ONE SALE_ITEM PER SALE, which is why this is 18 rows and not 19. Sale
--  159953 was entered as qty 2 and edited down to qty 1: edit_sale deletes
--  and re-inserts a sale's lines rather than updating them (see README,
--  "What staff may change after recording it"), so the original line is
--  already gone and sale_item_id 255798 does not exist. The -2 / +2 / -1
--  movement sequence on J1-0455 is that edit, and it is why the line qty
--  and the movement quantities do not match one for one.
--
--  TWO MOVEMENTS CARRY NO REFERENCE: 343462 (stock_in +10) and 343463
--  (adjustment -10) were a Stock In and a correcting adjustment entered by
--  hand, and record_stock_movements() was called without one. They can
--  only be identified by movement_id, which is why every guard below works
--  from the explicit id list rather than from a reference pattern.
--
--  WHY: web/scripts/simulate-recent-activity.mjs anchors its top-up on
--  max(latest sale_ts, latest movement_ts, latest service_ts) - see the
--  `anchor` assignment in that file. With the 27 Nov rows gone these are
--  now the latest rows in all three tables (13 Nov 13:43 / 13:44 / 13:44),
--  so the top-up would start on 13 Nov and leave 3-12 Nov empty. Real
--  activity otherwise ends on 2 Nov 2026 at 17:19 Manila. With these 18
--  rows gone the anchor falls back there and the top-up covers the whole
--  gap.
--
--  WHAT IS NOT WRITTEN, and why that matters: no balance_after is
--  rewritten and no products.stock_on_hand is changed. Both products'
--  movements net to zero - J1-0055 (-1, +1) and J1-0455
--  (-2, +2, -1, +1, +10, -10, -1, +1) - and they are the LAST movements of
--  each chain, so removing them leaves the previous row's balance_after as
--  the closing balance, which already equals stock_on_hand (2 for
--  J1-0055, 10 for J1-0455). STEP 3 proves that before any delete runs and
--  STEP 5 proves it again afterwards. That is why plain SQL is enough
--  here, where the 3 Nov cleanup (web/scripts/cleanup-test-data.mjs)
--  needed a script: that one deleted rows from the MIDDLE of 576 chains
--  and had to rewalk 80 balances and 8 stock_on_hand figures.
--
--  Nothing else references these rows: alerts and advisory_overrides are
--  keyed on product_id, not sale_id, and stock_movements.reference is a
--  plain varchar label, not a foreign key.
--
--  SAFETY, in the order it runs:
--    STEP 1  full-row backup into the `backup` schema (not exposed by
--            PostgREST), which is also what the rollback file reads
--    STEP 2  aborts unless the backup holds EXACTLY the 18 rows listed
--            above BY ID, all untagged, every sale and service 'voided',
--            every row on the Manila day 2026-11-13, each product's
--            movements netting to zero, and nothing else matching the
--            same predicates
--    STEP 3  aborts unless those movements are the last movements of
--            J1-0055 and J1-0455 on (movement_ts, movement_id), and
--            unless each chain's last REMAINING balance_after would still
--            equal its products.stock_on_hand (2 and 10)
--    STEP 4  the deletes: sale_items, sales, stock_movements, services
--    STEP 5  aborts unless the 18 rows are gone, both ledgers still end at
--            stock_on_hand, the anchor now reads 2026-11-02 on all three
--            tables, and no untagged row survives after the seed's last
--            sale (30 Sep 2026 18:00 Manila)
--
--  Everything from `begin;` to `commit;` is ONE transaction. Every guard
--  is a `raise exception`, so if any of them fires nothing at all is
--  written - the backup tables included, since DDL is transactional in
--  Postgres.
--
--  Run STEP 0 first, one select at a time (the Supabase editor shows only
--  the last statement's grid), and read the 18 rows it lists. Then run
--  everything from `begin;` to `commit;` in ONE query tab. The
--  in-transaction listing arrives as NOTICE output, under the editor's
--  Messages/Logs pane rather than the results grid.
--
--  Re-running after a successful run aborts at STEP 2 and writes nothing,
--  which is the intended behaviour: the rows are already gone, and the
--  backup must not be refreshed from a database that no longer holds them.
--
--  Undo: sql/maintenance/2026-12-01_remove_1113_test_rows_rollback.sql,
--  which re-inserts all 18 rows from the STEP 1 backup tables with their
--  original ids. Read its header BEFORE the top-up is applied with
--  --apply: the rollback refuses to run once newer movements exist for
--  these two SKUs, because the restored balance_after values would then be
--  stale.
-- =====================================================================


-- =====================================================================
--  STEP 0 - PRE-FLIGHT, READ-ONLY. Run these three on their own, one at a
--  time, before the transaction below. They write nothing.
-- =====================================================================

-- 0a. The 18 rows, in one grid. Expect exactly 18: 3 sales, 3 sale_items,
--     2 services, 10 movements - every one with origin = '(untagged)',
--     every sale and service 'voided', every timestamp on 2026-11-13.
select 'sales' as what, s.sale_id::text as id,
       to_char(s.sale_ts at time zone 'Asia/Manila', 'YYYY-MM-DD HH24:MI') as when_manila,
       format('status %s, total %s, role %s, note %L',
              s.status, s.total_amount, s.user_role, s.note) as detail,
       coalesce(s.data_origin, '(untagged)') as origin
  from sales s
 where s.sale_id in (159951, 159953, 159954)
union all
select 'sale_items', si.sale_item_id::text,
       '-',
       format('sale %s, %s, qty %s, revenue %s', si.sale_id, si.sku, si.quantity, si.line_revenue),
       '(n/a - no data_origin column)'
  from sale_items si
 where si.sale_id in (159951, 159953, 159954)
union all
select 'services', sv.service_id::text,
       to_char(sv.service_ts at time zone 'Asia/Manila', 'YYYY-MM-DD HH24:MI'),
       format('status %s, total %s, type %L', sv.status, sv.total_amount, sv.service_type),
       coalesce(sv.data_origin, '(untagged)')
  from services sv
 where sv.service_id in (141, 142)
union all
select 'stock_movements', m.movement_id::text,
       to_char(m.movement_ts at time zone 'Asia/Manila', 'YYYY-MM-DD HH24:MI'),
       format('%s, %s, qty %s, balance_after %s, reference %L',
              m.sku, m.movement_type, m.quantity, m.balance_after, m.reference),
       coalesce(m.data_origin, '(untagged)')
  from stock_movements m
 where m.movement_id in (279392, 279393, 343458, 343459, 343460, 343461,
                         343462, 343463, 343464, 343465)
 order by what, id;

-- 0b. The anchor the top-up would use right now. Expect 2026-11-13 13:43,
--     13:44 and 13:44 - and 2026-11-02 on all three once this has run.
select 'latest sale_ts' as what,
       to_char(max(sale_ts) at time zone 'Asia/Manila', 'YYYY-MM-DD HH24:MI') as when_manila
  from sales
union all
select 'latest movement_ts',
       to_char(max(movement_ts) at time zone 'Asia/Manila', 'YYYY-MM-DD HH24:MI')
  from stock_movements
union all
select 'latest service_ts',
       to_char(max(service_ts) at time zone 'Asia/Manila', 'YYYY-MM-DD HH24:MI')
  from services;

-- 0c. The tail of both affected ledgers, with the product's stock_on_hand
--     beside it. Expect J1-0055's last 2 rows and J1-0455's last 8 rows to
--     be the test rows, the row before each run to carry the balance the
--     chain returns to, and stock_on_hand to equal both (2 for J1-0055,
--     10 for J1-0455).
select sku, when_manila, movement_id, movement_type, quantity, balance_after,
       reference, origin, stock_on_hand
  from (
    select p.sku,
           to_char(m.movement_ts at time zone 'Asia/Manila', 'YYYY-MM-DD HH24:MI') as when_manila,
           m.movement_id, m.movement_type, m.quantity, m.balance_after,
           coalesce(m.reference, '-') as reference,
           coalesce(m.data_origin, '(untagged)') as origin,
           p.stock_on_hand,
           m.movement_ts,
           row_number() over (partition by m.product_id
                              order by m.movement_ts desc, m.movement_id desc) as rn
      from stock_movements m
      join products p on p.product_id = m.product_id
     where p.sku in ('J1-0055', 'J1-0455')
  ) t
 where rn <= 10
 order by sku, movement_ts, movement_id;


-- =====================================================================
--  The transaction. Run from here to `commit;` in one query tab.
-- =====================================================================

begin;

-- ------------------------------------------------- STEP 1. the backup
--
-- Full rows (`select *`), so the rollback can put back every column
-- including data_origin, voided_ts and the customer fields. The `backup`
-- schema is not exposed through PostgREST, so these tables are not
-- reachable from the app or the browser - the same convention 029, 039 and
-- the 040 cleanup used.
--
-- `if not exists`: a second run must not overwrite the pre-change snapshot
-- with post-change values. STEP 2 then catches the stale case.
--
-- The predicates are the id lists, plus the attributes that make each row
-- identifiably part of the test session. sale_items are taken by sale_id
-- rather than by their own ids, so a line this file does not know about
-- would still be backed up - and STEP 2 then refuses to run because the
-- count no longer matches.
create schema if not exists backup;

create table if not exists backup.test1113_20261201_sales as
select * from sales
 where sale_id in (159951, 159953, 159954)
   and data_origin is null
   and status = 'voided'
   and sale_ts >= timestamptz '2026-11-13 00:00:00+08'
   and sale_ts <  timestamptz '2026-11-14 00:00:00+08';

create table if not exists backup.test1113_20261201_sale_items as
select * from sale_items
 where sale_id in (159951, 159953, 159954);

create table if not exists backup.test1113_20261201_services as
select * from services
 where service_id in (141, 142)
   and data_origin is null
   and status = 'voided'
   and service_type = 'Test service'
   and total_amount = 100.00
   and service_ts >= timestamptz '2026-11-13 00:00:00+08'
   and service_ts <  timestamptz '2026-11-14 00:00:00+08';

create table if not exists backup.test1113_20261201_stock_movements as
select * from stock_movements
 where movement_id in (279392, 279393, 343458, 343459, 343460, 343461,
                       343462, 343463, 343464, 343465)
   and data_origin is null
   and sku in ('J1-0055', 'J1-0455')
   and movement_ts >= timestamptz '2026-11-13 00:00:00+08'
   and movement_ts <  timestamptz '2026-11-14 00:00:00+08';

-- --------------------------------- STEP 2. exactly those rows, or abort
do $$
declare
  v_sales      bigint;
  v_items      bigint;
  v_services   bigint;
  v_movements  bigint;
  v_live       bigint;
  v_bad        bigint;
  r            record;
begin
  select count(*) into v_sales     from backup.test1113_20261201_sales;
  select count(*) into v_items     from backup.test1113_20261201_sale_items;
  select count(*) into v_services  from backup.test1113_20261201_services;
  select count(*) into v_movements from backup.test1113_20261201_stock_movements;

  if (v_sales, v_items, v_services, v_movements)
     <> (3::bigint, 3::bigint, 2::bigint, 10::bigint) then
    raise exception
      'Expected 3 sales, 3 sale_items, 2 services, 10 movements; the backup holds %, %, %, %. Nothing written.',
      v_sales, v_items, v_services, v_movements;
  end if;

  -- The exact ids, in every table. A row this file does not know about
  -- stops it rather than being deleted unexamined.
  select count(*) into v_bad
    from backup.test1113_20261201_sales
   where sale_id not in (159951, 159953, 159954);
  if v_bad > 0 then
    raise exception '% backed-up sale(s) are not 159951/159953/159954. Nothing written.', v_bad;
  end if;

  select count(*) into v_bad
    from backup.test1113_20261201_sale_items
   where sale_item_id not in (255797, 255799, 255800);
  if v_bad > 0 then
    raise exception
      '% backed-up sale_item(s) are not 255797/255799/255800 - re-read the lines of sales 159951/159953/159954 before running this. Nothing written.',
      v_bad;
  end if;

  select count(*) into v_bad
    from backup.test1113_20261201_services
   where service_id not in (141, 142);
  if v_bad > 0 then
    raise exception '% backed-up service(s) are not 141/142. Nothing written.', v_bad;
  end if;

  select count(*) into v_bad
    from backup.test1113_20261201_stock_movements
   where movement_id not in (279392, 279393, 343458, 343459, 343460, 343461,
                             343462, 343463, 343464, 343465);
  if v_bad > 0 then
    raise exception '% backed-up movement(s) are outside the listed ids. Nothing written.', v_bad;
  end if;

  -- Every backed-up row must still be live, and unchanged in the columns
  -- that identify it. A stale backup from an earlier run fails here.
  select count(*) into v_live
    from backup.test1113_20261201_sales b
    join sales s using (sale_id)
   where s.data_origin is null and s.status = b.status and s.sale_ts = b.sale_ts
     and s.total_amount = b.total_amount;
  if v_live <> 3 then
    raise exception 'The backed-up sales are no longer live and untagged (% of 3 match). Nothing written.', v_live;
  end if;

  select count(*) into v_live
    from backup.test1113_20261201_sale_items b
    join sale_items si using (sale_item_id)
   where si.sale_id = b.sale_id and si.sku = b.sku and si.quantity = b.quantity;
  if v_live <> 3 then
    raise exception 'The backed-up sale_items are no longer live (% of 3 match). Nothing written.', v_live;
  end if;

  select count(*) into v_live
    from backup.test1113_20261201_services b
    join services sv using (service_id)
   where sv.data_origin is null and sv.status = b.status
     and sv.service_type = b.service_type and sv.total_amount = b.total_amount;
  if v_live <> 2 then
    raise exception 'The backed-up services are no longer live and untagged (% of 2 match). Nothing written.', v_live;
  end if;

  select count(*) into v_live
    from backup.test1113_20261201_stock_movements b
    join stock_movements m using (movement_id)
   where m.data_origin is null and m.movement_type = b.movement_type
     and m.quantity = b.quantity and m.balance_after = b.balance_after
     and m.movement_ts = b.movement_ts
     and m.reference is not distinct from b.reference;
  if v_live <> 10 then
    raise exception 'The backed-up movements are no longer live and untagged (% of 10 match). Nothing written.', v_live;
  end if;

  -- And nothing ELSE matches, so nothing is missed and nothing extra goes.
  select count(*) into v_bad from sale_items where sale_id in (159951, 159953, 159954);
  if v_bad <> 3 then
    raise exception
      'The three sales have % live sale_items, not 3. Nothing written.', v_bad;
  end if;

  -- Every sale and service voided, with a voided_ts to show it.
  select count(*) into v_bad
    from backup.test1113_20261201_sales where status <> 'voided' or voided_ts is null;
  if v_bad > 0 then
    raise exception '% backed-up sale(s) are not voided with a voided_ts. Nothing written.', v_bad;
  end if;

  select count(*) into v_bad
    from backup.test1113_20261201_services where status <> 'voided' or voided_ts is null;
  if v_bad > 0 then
    raise exception '% backed-up service(s) are not voided with a voided_ts. Nothing written.', v_bad;
  end if;

  -- The lines are the two test SKUs, qty 1 each.
  select count(*) into v_bad
    from backup.test1113_20261201_sale_items
   where not (sku in ('J1-0055', 'J1-0455') and quantity = 1);
  if v_bad > 0 then
    raise exception '% sale_item(s) are not a J1-0055/J1-0455 qty 1 line. Nothing written.', v_bad;
  end if;

  -- Per product: the expected number of movements, netting to zero. The
  -- net is what makes the deletes balance-neutral, and it is checked per
  -- product rather than overall so two products cannot cancel each other.
  select count(*) into v_bad
    from (
      select sku, count(*) as n, sum(quantity) as net
        from backup.test1113_20261201_stock_movements
       group by sku
    ) g
   where not (
           (g.sku = 'J1-0055' and g.n = 2 and g.net = 0)
        or (g.sku = 'J1-0455' and g.n = 8 and g.net = 0)
         );
  if v_bad > 0 then
    raise exception
      '% SKU group(s) do not hold the expected movement count netting to zero (J1-0055 2 rows, J1-0455 8 rows). Nothing written.',
      v_bad;
  end if;

  -- Both products must actually be present: the check above passes
  -- vacuously for a group that is missing altogether.
  select count(distinct sku) into v_bad from backup.test1113_20261201_stock_movements;
  if v_bad <> 2 then
    raise exception
      'The backed-up movements cover % SKU(s), not 2 (J1-0055 and J1-0455). Nothing written.', v_bad;
  end if;

  -- The listing, as NOTICE output: exactly the rows that are about to go.
  raise notice '--- backed up and about to be deleted ---';
  for r in
    select 'sales' as tbl, sale_id as id,
           format('%s  status %s  total %s  role %s',
                  to_char(sale_ts at time zone 'Asia/Manila', 'YYYY-MM-DD HH24:MI'),
                  status, total_amount, user_role) as detail
      from backup.test1113_20261201_sales
    union all
    select 'sale_items', sale_item_id,
           format('sale %s  %s  qty %s  revenue %s', sale_id, sku, quantity, line_revenue)
      from backup.test1113_20261201_sale_items
    union all
    select 'services', service_id,
           format('%s  status %s  total %s  type %L',
                  to_char(service_ts at time zone 'Asia/Manila', 'YYYY-MM-DD HH24:MI'),
                  status, total_amount, service_type)
      from backup.test1113_20261201_services
    union all
    select 'stock_movements', movement_id,
           format('%s  %s  %s  qty %s  balance_after %s  ref %L',
                  to_char(movement_ts at time zone 'Asia/Manila', 'YYYY-MM-DD HH24:MI'),
                  sku, movement_type, quantity, balance_after, reference)
      from backup.test1113_20261201_stock_movements
    order by tbl, id
  loop
    raise notice '  % %  %', rpad(r.tbl, 16), r.id, r.detail;
  end loop;
  raise notice '--- 18 rows: 3 sales, 3 sale_items, 2 services, 10 movements, all untagged ---';
end $$;

-- ------------------- STEP 3. the last rows of both chains, or abort
--
-- Ledger order is (movement_ts, movement_id), the same key
-- web/scripts/lib/gapFill.mjs sorts on, so "last" here means last on the
-- stock card too. Note J1-0455 carries two movements at the SAME
-- movement_ts (343459 and 343460, the edit), which is exactly why the id
-- is part of the sort key.
do $$
declare
  r          record;
  v_after    bigint;
  v_closing  integer;
  v_first_ts timestamptz;
  v_first_id bigint;
begin
  for r in
    select p.product_id, p.sku, p.stock_on_hand
      from products p
     where p.sku in ('J1-0055', 'J1-0455')
     order by p.sku
  loop
    -- (b1) no other movement of this product sorts after the test run.
    --      The earliest test row is read into variables first: there is no
    --      min() aggregate for a record, so the two keys are compared as a
    --      row against scalars.
    select b.movement_ts, b.movement_id into v_first_ts, v_first_id
      from backup.test1113_20261201_stock_movements b
     where b.product_id = r.product_id
     order by b.movement_ts, b.movement_id
     limit 1;
    if v_first_ts is null then
      raise exception '%: the backup holds no movement for this product. Nothing written.', r.sku;
    end if;

    select count(*) into v_after
      from stock_movements m
     where m.product_id = r.product_id
       and m.movement_id not in (select movement_id from backup.test1113_20261201_stock_movements)
       and (m.movement_ts, m.movement_id) > (v_first_ts, v_first_id);
    if v_after > 0 then
      raise exception
        '%: % movement(s) sort after the test run, so it is not the end of the chain and removing it would shift later balances. Nothing written.',
        r.sku, v_after;
    end if;

    -- The state as it stands, for the record.
    select m.balance_after into v_closing
      from stock_movements m
     where m.product_id = r.product_id
     order by m.movement_ts desc, m.movement_id desc
     limit 1;
    raise notice '%: chain ends at % now, stock_on_hand %', r.sku, v_closing, r.stock_on_hand;
    if v_closing is distinct from r.stock_on_hand then
      raise notice '  ! %: the chain does not end at stock_on_hand even BEFORE this runs - report that before applying', r.sku;
    end if;

    -- (b2) what it will end at once the test rows are gone. This is the
    --      check that has to hold: 2 for J1-0055, 10 for J1-0455.
    select m.balance_after into v_closing
      from stock_movements m
     where m.product_id = r.product_id
       and m.movement_id not in (select movement_id from backup.test1113_20261201_stock_movements)
     order by m.movement_ts desc, m.movement_id desc
     limit 1;
    if v_closing is null then
      raise exception '%: no movement would remain. Nothing written.', r.sku;
    end if;
    if v_closing <> r.stock_on_hand then
      raise exception
        '%: the last remaining balance_after would be % but stock_on_hand is % - removing the test rows is not balance-neutral. Nothing written.',
        r.sku, v_closing, r.stock_on_hand;
    end if;
    raise notice '%: chain would end at %, which equals stock_on_hand - balance-neutral', r.sku, v_closing;
  end loop;
end $$;

-- --------------------------------------------------- STEP 4. the deletes
--
-- sale_items before sales. sale_items.sale_id is `on delete cascade`, so
-- deleting the sales alone would take them with them; doing it explicitly
-- keeps the backup and the deletes on the same three rows.
delete from sale_items
 where sale_item_id in (select sale_item_id from backup.test1113_20261201_sale_items);

delete from sales
 where sale_id in (select sale_id from backup.test1113_20261201_sales);

delete from stock_movements
 where movement_id in (select movement_id from backup.test1113_20261201_stock_movements);

delete from services
 where service_id in (select service_id from backup.test1113_20261201_services);

-- ------------------------------------- STEP 5. gone, and still balanced
do $$
declare
  r         record;
  v_left    bigint;
  v_closing integer;
  v_sale    text;
  v_move    text;
  v_serv    text;
begin
  select count(*) into v_left from sales where sale_id in (159951, 159953, 159954);
  if v_left <> 0 then raise exception '% of the 3 test sales are still there.', v_left; end if;

  select count(*) into v_left from sale_items where sale_id in (159951, 159953, 159954);
  if v_left <> 0 then raise exception '% sale_item(s) of the test sales are still there.', v_left; end if;

  select count(*) into v_left from services where service_id in (141, 142);
  if v_left <> 0 then raise exception '% of the 2 test services are still there.', v_left; end if;

  select count(*) into v_left from stock_movements
   where movement_id in (279392, 279393, 343458, 343459, 343460, 343461,
                         343462, 343463, 343464, 343465);
  if v_left <> 0 then raise exception '% of the 10 test movements are still there.', v_left; end if;

  for r in
    select p.product_id, p.sku, p.stock_on_hand
      from products p
     where p.sku in ('J1-0055', 'J1-0455')
     order by p.sku
  loop
    select m.balance_after into v_closing
      from stock_movements m
     where m.product_id = r.product_id
     order by m.movement_ts desc, m.movement_id desc
     limit 1;
    if v_closing is distinct from r.stock_on_hand then
      raise exception
        '%: the chain now ends at % but stock_on_hand is %. Rolling back.',
        r.sku, v_closing, r.stock_on_hand;
    end if;
    raise notice '%: chain ends at % = stock_on_hand', r.sku, v_closing;
  end loop;

  -- No untagged row may survive after the seed's last sale (30 Sep 2026
  -- 17:50 Manila), or something hand-entered is still holding the anchor.
  select count(*) into v_left from sales
   where data_origin is null and sale_ts > timestamptz '2026-09-30 18:00:00+08';
  if v_left <> 0 then raise exception '% untagged sale(s) remain after 30 Sep 18:00 Manila.', v_left; end if;

  select count(*) into v_left from services
   where data_origin is null and service_ts > timestamptz '2026-09-30 18:00:00+08';
  if v_left <> 0 then raise exception '% untagged service(s) remain after 30 Sep 18:00 Manila.', v_left; end if;

  select count(*) into v_left from stock_movements
   where data_origin is null and movement_ts > timestamptz '2026-09-30 18:00:00+08';
  if v_left <> 0 then raise exception '% untagged movement(s) remain after 30 Sep 18:00 Manila.', v_left; end if;

  -- The anchor itself: the Manila DATE of all three must now be 2 Nov
  -- 2026. The times differ (17:19 / 17:19 / 16:21) and do not matter - the
  -- top-up starts a minute after the latest of the three.
  select to_char(max(sale_ts)     at time zone 'Asia/Manila', 'YYYY-MM-DD HH24:MI') into v_sale from sales;
  select to_char(max(movement_ts) at time zone 'Asia/Manila', 'YYYY-MM-DD HH24:MI') into v_move from stock_movements;
  select to_char(max(service_ts)  at time zone 'Asia/Manila', 'YYYY-MM-DD HH24:MI') into v_serv from services;
  raise notice 'latest sale_ts     : %', v_sale;
  raise notice 'latest movement_ts : %', v_move;
  raise notice 'latest service_ts  : %', v_serv;
  if left(v_sale, 10) <> '2026-11-02'
  or left(v_move, 10) <> '2026-11-02'
  or left(v_serv, 10) <> '2026-11-02' then
    raise exception
      'The anchor should read 2026-11-02 on all three tables but reads % / % / %. Rolling back.',
      v_sale, v_move, v_serv;
  end if;

  raise notice '--- 18 rows deleted, both ledgers reconcile, anchor back on 2026-11-02 ---';
end $$;

commit;


-- =====================================================================
--  VERIFY, after running. One select at a time.
-- =====================================================================

-- 1. The 18 rows are gone. Expect 0, 0, 0, 0.
select
  (select count(*) from sales      where sale_id in (159951, 159953, 159954))     as sales_left,
  (select count(*) from sale_items where sale_id in (159951, 159953, 159954))     as items_left,
  (select count(*) from services   where service_id in (141, 142))                as services_left,
  (select count(*) from stock_movements
    where movement_id in (279392, 279393, 343458, 343459, 343460, 343461,
                          343462, 343463, 343464, 343465))                        as movements_left;

-- 2. The backup still holds them, for the rollback. Expect 3, 3, 2, 10.
select
  (select count(*) from backup.test1113_20261201_sales)           as sales_backed,
  (select count(*) from backup.test1113_20261201_sale_items)      as items_backed,
  (select count(*) from backup.test1113_20261201_services)        as services_backed,
  (select count(*) from backup.test1113_20261201_stock_movements) as movements_backed;

-- 3. The anchor the top-up will use. Expect 2026-11-02 on all three rows
--    (17:19, 17:19 and 16:21).
select 'latest sale_ts' as what,
       to_char(max(sale_ts) at time zone 'Asia/Manila', 'YYYY-MM-DD HH24:MI') as when_manila
  from sales
union all
select 'latest movement_ts',
       to_char(max(movement_ts) at time zone 'Asia/Manila', 'YYYY-MM-DD HH24:MI')
  from stock_movements
union all
select 'latest service_ts',
       to_char(max(service_ts) at time zone 'Asia/Manila', 'YYYY-MM-DD HH24:MI')
  from services;

-- 4. Both ledgers end at stock_on_hand. Expect J1-0055 2/2 and
--    J1-0455 10/10, with matches = true on both rows.
select p.sku,
       p.stock_on_hand,
       (select m.balance_after
          from stock_movements m
         where m.product_id = p.product_id
         order by m.movement_ts desc, m.movement_id desc
         limit 1) as chain_ends_at,
       (select m.balance_after
          from stock_movements m
         where m.product_id = p.product_id
         order by m.movement_ts desc, m.movement_id desc
         limit 1) = p.stock_on_hand as matches
  from products p
 where p.sku in ('J1-0055', 'J1-0455')
 order by p.sku;

-- 5. No untagged row survives after the seed's last sale (30 Sep 2026
--    17:50 Manila) in any of the three tables - nothing hand-entered is
--    left to move the anchor again, from either test session. Expect
--    0, 0, 0.
select
  (select count(*) from sales
    where data_origin is null and sale_ts > timestamptz '2026-09-30 18:00:00+08')      as untagged_sales,
  (select count(*) from services
    where data_origin is null and service_ts > timestamptz '2026-09-30 18:00:00+08')   as untagged_services,
  (select count(*) from stock_movements
    where data_origin is null and movement_ts > timestamptz '2026-09-30 18:00:00+08')  as untagged_movements;

-- The backup tables are left in place on purpose, so the rollback can be
-- run or re-checked. Drop them only when the generated data has been
-- removed for the real handover and the test rows no longer matter:
--   drop table backup.test1113_20261201_sale_items;
--   drop table backup.test1113_20261201_sales;
--   drop table backup.test1113_20261201_stock_movements;
--   drop table backup.test1113_20261201_services;
