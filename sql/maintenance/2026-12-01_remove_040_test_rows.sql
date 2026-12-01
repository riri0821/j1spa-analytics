-- =====================================================================
--  MAINTENANCE - DATA ONLY. No schema change, no function change, no
--  policy change, no grant change, no application change.
--
--  Removes the 8 rows left behind by the live test of migration 040 on
--  27 Nov 2026, ~21:09-21:10 Manila (owner session, a sale recorded and
--  then undone):
--
--      sales            1 row   sale_id 159955, note 'TEST 040 - undone',
--                               status 'voided'
--      sale_items       2 rows  J1-0141 qty 1, J1-0226 qty 1
--      services         1 row   service_id 143, 'TEST 040 - undone',
--                               total 1.00, status 'voided'
--      stock_movements  4 rows  reference 'sale:159955' / 'undo:159955',
--                               a sale_decrement (-1) and a void_increment
--                               (+1) for each of the two SKUs
--
--  All of them are untagged (data_origin is null), which is why they
--  cannot be removed by the ordinary
--  `delete ... where data_origin = 'simulated'`.
--
--  WHY: web/scripts/simulate-recent-activity.mjs anchors its top-up on
--  max(latest sale_ts, latest movement_ts, latest service_ts) - see the
--  `anchor` assignment in that file. These test rows are now the latest
--  rows in all three tables, so the top-up would start on 27 Nov and
--  leave 3-26 Nov empty. Real activity otherwise ends on 2 Nov 2026. With
--  these 8 rows gone the anchor falls back to 2 Nov and the top-up covers
--  the whole gap.
--
--  WHAT IS NOT WRITTEN, and why that matters: no balance_after is
--  rewritten and no products.stock_on_hand is changed. The two movements
--  per product are a decrement and its void_increment, they net to zero,
--  and they are the LAST two rows in each product's chain - so removing
--  them leaves the previous row's balance_after as the closing balance,
--  which already equals stock_on_hand. STEP 3 proves that before any
--  delete runs and STEP 5 proves it again afterwards. That is the whole
--  reason plain SQL is enough here, where the 3 Nov cleanup
--  (web/scripts/cleanup-test-data.mjs) needed a script: that one deleted
--  rows from the MIDDLE of 576 chains and had to rewalk 80 balances and 8
--  stock_on_hand figures.
--
--  Nothing else references these rows: alerts and advisory_overrides are
--  keyed on product_id, not sale_id, and stock_movements.reference is a
--  plain varchar label, not a foreign key.
--
--  SAFETY, in the order it runs:
--    STEP 1  full-row backup into the `backup` schema (not exposed by
--            PostgREST), which is also what the rollback file reads
--    STEP 2  aborts unless the backup holds EXACTLY 1 sale, 2 sale_items,
--            1 service and 4 movements, all untagged, all still live, and
--            unless nothing else matches the same predicates
--    STEP 3  aborts unless those 4 movements are the last movements of
--            J1-0141 and J1-0226, and unless each product's last
--            REMAINING balance_after would still equal its
--            products.stock_on_hand (39 and 61 at the time of the test)
--    STEP 4  the deletes: sale_items, sales, stock_movements, services
--    STEP 5  aborts unless the 8 rows are gone and both ledgers still end
--            at stock_on_hand
--
--  Everything from `begin;` to `commit;` is ONE transaction. Every guard
--  is a `raise exception`, so if any of them fires nothing at all is
--  written - the backup tables included, since DDL is transactional in
--  Postgres.
--
--  Run STEP 0 first, one select at a time (the Supabase editor shows only
--  the last statement's grid), and read the 8 rows it lists. Then run
--  everything from `begin;` to `commit;` in ONE query tab. The
--  in-transaction listing arrives as NOTICE output, under the editor's
--  Messages/Logs pane rather than the results grid.
--
--  Re-running after a successful run aborts at STEP 2 and writes nothing,
--  which is the intended behaviour: the rows are already gone, and the
--  backup must not be refreshed from a database that no longer holds
--  them.
--
--  Undo: sql/maintenance/2026-12-01_remove_040_test_rows_rollback.sql,
--  which re-inserts all 8 rows from the STEP 1 backup tables with their
--  original ids. Read its header BEFORE the top-up is applied with
--  --apply: the rollback refuses to run once newer movements exist for
--  these two SKUs, because the restored balance_after values would then
--  be stale.
-- =====================================================================


-- =====================================================================
--  STEP 0 - PRE-FLIGHT, READ-ONLY. Run these three on their own, one at a
--  time, before the transaction below. They write nothing.
-- =====================================================================

-- 0a. The 8 rows, in one grid. Expect exactly 8 rows: 1 sale, 2
--     sale_items, 1 service, 4 movements - every one of them with
--     origin = '(untagged)'.
select 'sales' as what, s.sale_id::text as id,
       to_char(s.sale_ts at time zone 'Asia/Manila', 'YYYY-MM-DD HH24:MI') as when_manila,
       format('status %s, total %s, note %L', s.status, s.total_amount, s.note) as detail,
       coalesce(s.data_origin, '(untagged)') as origin
  from sales s
 where s.sale_id = 159955
union all
select 'sale_items', si.sale_item_id::text,
       '-',
       format('sale %s, %s, qty %s, revenue %s', si.sale_id, si.sku, si.quantity, si.line_revenue),
       '(n/a - no data_origin column)'
  from sale_items si
 where si.sale_id = 159955
union all
select 'services', sv.service_id::text,
       to_char(sv.service_ts at time zone 'Asia/Manila', 'YYYY-MM-DD HH24:MI'),
       format('status %s, total %s, type %L', sv.status, sv.total_amount, sv.service_type),
       coalesce(sv.data_origin, '(untagged)')
  from services sv
 where sv.service_id = 143
union all
select 'stock_movements', m.movement_id::text,
       to_char(m.movement_ts at time zone 'Asia/Manila', 'YYYY-MM-DD HH24:MI'),
       format('%s, %s, qty %s, balance_after %s, reference %L',
              m.sku, m.movement_type, m.quantity, m.balance_after, m.reference),
       coalesce(m.data_origin, '(untagged)')
  from stock_movements m
 where m.reference in ('sale:159955', 'undo:159955')
 order by what, id;

-- 0b. The anchor the top-up would use right now. Expect all three to read
--     2026-11-27 - and 2026-11-02 once this file has run.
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
--     beside it. Expect the last two rows of each SKU to be the test pair
--     (reference sale:159955 / undo:159955), the row before them to carry
--     the same balance_after as the last one, and stock_on_hand to equal
--     both (39 for J1-0141, 61 for J1-0226).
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
     where p.sku in ('J1-0141', 'J1-0226')
  ) t
 where rn <= 4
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
-- reachable from the app or the browser - the same convention 029 and 039
-- used.
--
-- `if not exists`: a second run must not overwrite the pre-change snapshot
-- with post-change values. STEP 2 then catches the stale case.
create schema if not exists backup;

create table if not exists backup.test040_20261201_sales as
select * from sales
 where sale_id = 159955
   and data_origin is null
   and status = 'voided'
   and note = 'TEST 040 - undone';

create table if not exists backup.test040_20261201_sale_items as
select * from sale_items
 where sale_id = 159955;

create table if not exists backup.test040_20261201_services as
select * from services
 where service_id = 143
   and data_origin is null
   and status = 'voided'
   and service_type = 'TEST 040 - undone'
   and total_amount = 1.00;

create table if not exists backup.test040_20261201_stock_movements as
select * from stock_movements
 where reference in ('sale:159955', 'undo:159955')
   and data_origin is null
   and movement_ts >= timestamptz '2026-11-27 00:00:00+08'
   and movement_ts <  timestamptz '2026-11-28 00:00:00+08'
   and sku in ('J1-0141', 'J1-0226');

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
  select count(*) into v_sales     from backup.test040_20261201_sales;
  select count(*) into v_items     from backup.test040_20261201_sale_items;
  select count(*) into v_services  from backup.test040_20261201_services;
  select count(*) into v_movements from backup.test040_20261201_stock_movements;

  if (v_sales, v_items, v_services, v_movements)
     <> (1::bigint, 2::bigint, 1::bigint, 4::bigint) then
    raise exception
      'Expected 1 sale, 2 sale_items, 1 service, 4 movements; the backup holds %, %, %, %. Nothing written.',
      v_sales, v_items, v_services, v_movements;
  end if;

  -- Every backed-up row must still be live, and unchanged in the columns
  -- that identify it. A stale backup from an earlier run fails here.
  select count(*) into v_live
    from backup.test040_20261201_sales b
    join sales s using (sale_id)
   where s.data_origin is null and s.status = b.status and s.note = b.note;
  if v_live <> 1 then
    raise exception 'The backed-up sale is no longer live and untagged (% match). Nothing written.', v_live;
  end if;

  select count(*) into v_live
    from backup.test040_20261201_sale_items b
    join sale_items si using (sale_item_id)
   where si.sale_id = b.sale_id and si.sku = b.sku and si.quantity = b.quantity;
  if v_live <> 2 then
    raise exception 'The backed-up sale_items are no longer live (% of 2 match). Nothing written.', v_live;
  end if;

  select count(*) into v_live
    from backup.test040_20261201_services b
    join services sv using (service_id)
   where sv.data_origin is null and sv.status = b.status and sv.service_type = b.service_type;
  if v_live <> 1 then
    raise exception 'The backed-up service is no longer live and untagged (% match). Nothing written.', v_live;
  end if;

  select count(*) into v_live
    from backup.test040_20261201_stock_movements b
    join stock_movements m using (movement_id)
   where m.data_origin is null and m.movement_type = b.movement_type
     and m.quantity = b.quantity and m.balance_after = b.balance_after
     and m.reference = b.reference;
  if v_live <> 4 then
    raise exception 'The backed-up movements are no longer live and untagged (% of 4 match). Nothing written.', v_live;
  end if;

  -- And nothing ELSE matches the same predicates, so nothing is missed
  -- and nothing extra is about to be removed.
  select count(*) into v_bad from sale_items where sale_id = 159955;
  if v_bad <> 2 then
    raise exception 'sale 159955 has % live sale_items, not 2. Nothing written.', v_bad;
  end if;

  select count(*) into v_bad from stock_movements where reference in ('sale:159955', 'undo:159955');
  if v_bad <> 4 then
    raise exception
      '% movements reference sale 159955, not 4 - some fall outside 27 Nov Manila or outside the two SKUs. Nothing written.',
      v_bad;
  end if;

  -- The shape of the test itself: one line each for the two SKUs, qty 1.
  select count(*) into v_bad
    from backup.test040_20261201_sale_items
   where not (sku in ('J1-0141', 'J1-0226') and quantity = 1);
  if v_bad > 0 then
    raise exception '% sale_item(s) are not the expected J1-0141/J1-0226 qty 1 lines. Nothing written.', v_bad;
  end if;

  -- Two movements per SKU, a -1 sale_decrement and a +1 void_increment,
  -- netting to zero. That net is what makes the deletes balance-neutral.
  select count(*) into v_bad
    from (
      select sku,
             count(*) as n,
             sum(quantity) as net,
             count(*) filter (where movement_type = 'sale_decrement' and quantity = -1) as dec_rows,
             count(*) filter (where movement_type = 'void_increment'  and quantity =  1) as inc_rows
        from backup.test040_20261201_stock_movements
       group by sku
    ) g
   where (g.n, g.net, g.dec_rows, g.inc_rows) <> (2::bigint, 0::bigint, 1::bigint, 1::bigint);
  if v_bad > 0 then
    raise exception
      '% SKU(s) do not hold exactly one -1 sale_decrement and one +1 void_increment netting to zero. Nothing written.',
      v_bad;
  end if;

  -- The listing, as NOTICE output: exactly the rows that are about to go.
  raise notice '--- backed up and about to be deleted ---';
  for r in
    select 'sales' as tbl, sale_id as id,
           format('%s  status %s  total %s  note %L',
                  to_char(sale_ts at time zone 'Asia/Manila', 'YYYY-MM-DD HH24:MI'),
                  status, total_amount, note) as detail
      from backup.test040_20261201_sales
    union all
    select 'sale_items', sale_item_id,
           format('sale %s  %s  qty %s  revenue %s', sale_id, sku, quantity, line_revenue)
      from backup.test040_20261201_sale_items
    union all
    select 'services', service_id,
           format('%s  status %s  total %s  type %L',
                  to_char(service_ts at time zone 'Asia/Manila', 'YYYY-MM-DD HH24:MI'),
                  status, total_amount, service_type)
      from backup.test040_20261201_services
    union all
    select 'stock_movements', movement_id,
           format('%s  %s  %s  qty %s  balance_after %s  ref %L',
                  to_char(movement_ts at time zone 'Asia/Manila', 'YYYY-MM-DD HH24:MI'),
                  sku, movement_type, quantity, balance_after, reference)
      from backup.test040_20261201_stock_movements
    order by tbl, id
  loop
    raise notice '  % %  %', rpad(r.tbl, 16), r.id, r.detail;
  end loop;
  raise notice '--- 8 rows: 1 sale, 2 sale_items, 1 service, 4 movements, all untagged ---';
end $$;

-- ------------------- STEP 3. the last rows of both chains, or abort
--
-- Ledger order is (movement_ts, movement_id), the same key
-- web/scripts/lib/gapFill.mjs sorts on, so "last" here means last on the
-- stock card too.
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
     where p.sku in ('J1-0141', 'J1-0226')
     order by p.sku
  loop
    -- (b1) no other movement of this product sorts after the test pair.
    --      The earliest of the pair is read into variables first: there is
    --      no min() aggregate for a record, so the two keys are compared
    --      as a row against scalars.
    select b.movement_ts, b.movement_id into v_first_ts, v_first_id
      from backup.test040_20261201_stock_movements b
     where b.product_id = r.product_id
     order by b.movement_ts, b.movement_id
     limit 1;
    if v_first_ts is null then
      raise exception '%: the backup holds no movement for this product. Nothing written.', r.sku;
    end if;

    select count(*) into v_after
      from stock_movements m
     where m.product_id = r.product_id
       and m.movement_id not in (select movement_id from backup.test040_20261201_stock_movements)
       and (m.movement_ts, m.movement_id) > (v_first_ts, v_first_id);
    if v_after > 0 then
      raise exception
        '%: % movement(s) sort after the test pair, so it is not the end of the chain and removing it would shift later balances. Nothing written.',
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

    -- (b2) what it will end at once the pair is gone. This is the check
    --      that has to hold: 39 for J1-0141, 61 for J1-0226.
    select m.balance_after into v_closing
      from stock_movements m
     where m.product_id = r.product_id
       and m.movement_id not in (select movement_id from backup.test040_20261201_stock_movements)
     order by m.movement_ts desc, m.movement_id desc
     limit 1;
    if v_closing is null then
      raise exception '%: no movement would remain. Nothing written.', r.sku;
    end if;
    if v_closing <> r.stock_on_hand then
      raise exception
        '%: the last remaining balance_after would be % but stock_on_hand is % - removing the pair is not balance-neutral. Nothing written.',
        r.sku, v_closing, r.stock_on_hand;
    end if;
    raise notice '%: chain would end at %, which equals stock_on_hand - balance-neutral', r.sku, v_closing;
  end loop;
end $$;

-- --------------------------------------------------- STEP 4. the deletes
--
-- sale_items before sales. sale_items.sale_id is `on delete cascade`, so
-- deleting the sale alone would take them with it; doing it explicitly
-- keeps the backup and the deletes on the same two rows.
delete from sale_items
 where sale_item_id in (select sale_item_id from backup.test040_20261201_sale_items);

delete from sales
 where sale_id in (select sale_id from backup.test040_20261201_sales);

delete from stock_movements
 where movement_id in (select movement_id from backup.test040_20261201_stock_movements);

delete from services
 where service_id in (select service_id from backup.test040_20261201_services);

-- ------------------------------------- STEP 5. gone, and still balanced
do $$
declare
  r         record;
  v_left    bigint;
  v_closing integer;
begin
  select count(*) into v_left from sales where sale_id = 159955;
  if v_left <> 0 then raise exception 'sale 159955 is still there (% rows).', v_left; end if;

  select count(*) into v_left from sale_items where sale_id = 159955;
  if v_left <> 0 then raise exception '% sale_item(s) for sale 159955 are still there.', v_left; end if;

  select count(*) into v_left from services where service_id = 143;
  if v_left <> 0 then raise exception 'service 143 is still there (% rows).', v_left; end if;

  select count(*) into v_left from stock_movements where reference in ('sale:159955', 'undo:159955');
  if v_left <> 0 then raise exception '% movement(s) still reference sale 159955.', v_left; end if;

  for r in
    select p.product_id, p.sku, p.stock_on_hand
      from products p
     where p.sku in ('J1-0141', 'J1-0226')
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

  raise notice '--- 8 rows deleted, both ledgers reconcile ---';
  raise notice 'latest sale_ts     : %',
    (select to_char(max(sale_ts) at time zone 'Asia/Manila', 'YYYY-MM-DD HH24:MI') from sales);
  raise notice 'latest movement_ts : %',
    (select to_char(max(movement_ts) at time zone 'Asia/Manila', 'YYYY-MM-DD HH24:MI') from stock_movements);
  raise notice 'latest service_ts  : %',
    (select to_char(max(service_ts) at time zone 'Asia/Manila', 'YYYY-MM-DD HH24:MI') from services);
  raise notice 'all three should now read 2026-11-02 - that is where the top-up will start';
end $$;

commit;


-- =====================================================================
--  VERIFY, after running. One select at a time.
-- =====================================================================

-- 1. The 8 rows are gone. Expect 0, 0, 0, 0.
select
  (select count(*) from sales           where sale_id = 159955)                          as sales_left,
  (select count(*) from sale_items      where sale_id = 159955)                          as items_left,
  (select count(*) from services        where service_id = 143)                          as services_left,
  (select count(*) from stock_movements where reference in ('sale:159955','undo:159955')) as movements_left;

-- 2. The backup still holds them, for the rollback. Expect 1, 2, 1, 4.
select
  (select count(*) from backup.test040_20261201_sales)           as sales_backed,
  (select count(*) from backup.test040_20261201_sale_items)      as items_backed,
  (select count(*) from backup.test040_20261201_services)        as services_backed,
  (select count(*) from backup.test040_20261201_stock_movements) as movements_backed;

-- 3. The anchor the top-up will use. Expect 2026-11-02 on all three rows.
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

-- 4. Both ledgers end at stock_on_hand. Expect J1-0141 39/39 and
--    J1-0226 61/61, with matches = true on both rows.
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
 where p.sku in ('J1-0141', 'J1-0226')
 order by p.sku;

-- 5. No untagged row survives after the seed's last sale (30 Sep 2026
--    17:50 Manila) in any of the three tables - i.e. nothing
--    hand-entered is left to move the anchor again. Expect 0, 0, 0.
select
  (select count(*) from sales
    where data_origin is null and sale_ts > timestamptz '2026-09-30 18:00:00+08')      as untagged_sales,
  (select count(*) from services
    where data_origin is null and service_ts > timestamptz '2026-09-30 18:00:00+08')   as untagged_services,
  (select count(*) from stock_movements
    where data_origin is null and movement_ts > timestamptz '2026-09-30 18:00:00+08')  as untagged_movements;

-- The backup tables are left in place on purpose, so the rollback can be
-- run or re-checked. Drop them only when the generated data has been
-- removed for the real handover and 040's test rows no longer matter:
--   drop table backup.test040_20261201_sale_items;
--   drop table backup.test040_20261201_sales;
--   drop table backup.test040_20261201_stock_movements;
--   drop table backup.test040_20261201_services;
