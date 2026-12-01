-- =====================================================================
--  Undo sql/maintenance/2026-12-01_remove_1113_test_rows.sql.
--
--  Puts all 18 rows of the 13 Nov 2026 functional-test session back, with
--  their ORIGINAL ids and every original column value, from the backup
--  tables that file created before it deleted anything:
--
--      backup.test1113_20261201_sales            3 rows
--      backup.test1113_20261201_sale_items       3 rows
--      backup.test1113_20261201_services         2 rows
--      backup.test1113_20261201_stock_movements 10 rows
--
--  DATA ONLY. No schema change, no function change, no policy change, no
--  grant change. No balance_after is rewritten and no
--  products.stock_on_hand is changed: both products' restored movements
--  net to zero and go back at the end of each chain, exactly where they
--  were (J1-0055 closes at 2, J1-0455 at 10, either way).
--
--  This is the 13 Nov session only. The 27 Nov migration-040 rows have
--  their own pair of files and their own backup tables; neither rollback
--  touches the other's rows.
--
--  `overriding system value` is required and is why this is SQL rather
--  than a script: every id column here is
--  `bigint generated always as identity`, Postgres rejects an explicit
--  value for one without it, and PostgREST cannot express it (the same
--  limitation web/scripts/restore-test-data-cleanup.mjs documents). The
--  original ids are not optional - sale_items.sale_id points at the sale,
--  and eight of the ten movements carry 'sale:' / 'undo:' / 'edit:'
--  references naming these sale ids, so fresh ids would reconnect the
--  rows to nothing.
--
--  ORDER MATTERS. Run this BEFORE the top-up
--  (web/scripts/simulate-recent-activity.mjs --apply) writes anything, or
--  AFTER the generated rows have been removed again
--  (`delete from stock_movements where data_origin = 'simulated'` and the
--  rest of the list in web/scripts/simulated-ids.json). Once simulated
--  movements exist for J1-0055 or J1-0455 after 13 Nov 2026, these ten
--  rows no longer belong at the end of those chains and their recorded
--  balance_after values are stale - putting them back would leave the
--  stock card not reconciling. STEP 2 checks for exactly that and aborts;
--  it is a guard, not something to work around.
--
--  Everything from `begin;` to `commit;` is ONE transaction, and every
--  guard is a `raise exception`, so a failed check writes nothing.
--
--  Run the whole file from `begin;` to `commit;` in ONE query tab.
--  Re-running after a successful restore aborts at STEP 1 ("already
--  present") and writes nothing.
-- =====================================================================

begin;

-- ------------------------- STEP 1. the backup, and a clean slate to fill
do $$
declare
  v_sales     bigint;
  v_items     bigint;
  v_services  bigint;
  v_movements bigint;
  v_live      bigint;
begin
  if to_regclass('backup.test1113_20261201_sales')           is null
  or to_regclass('backup.test1113_20261201_sale_items')      is null
  or to_regclass('backup.test1113_20261201_services')        is null
  or to_regclass('backup.test1113_20261201_stock_movements') is null then
    raise exception
      'The backup tables from 2026-12-01_remove_1113_test_rows.sql are gone - there is nothing to restore from. Nothing written.';
  end if;

  select count(*) into v_sales     from backup.test1113_20261201_sales;
  select count(*) into v_items     from backup.test1113_20261201_sale_items;
  select count(*) into v_services  from backup.test1113_20261201_services;
  select count(*) into v_movements from backup.test1113_20261201_stock_movements;

  if (v_sales, v_items, v_services, v_movements)
     <> (3::bigint, 3::bigint, 2::bigint, 10::bigint) then
    raise exception
      'The backup should hold 3 sales, 3 sale_items, 2 services, 10 movements; it holds %, %, %, %. Nothing written.',
      v_sales, v_items, v_services, v_movements;
  end if;

  -- None of them may be live already: a partial restore must be reported,
  -- not silently completed, and a second run must not duplicate anything.
  select (select count(*) from sales      where sale_id in (159951, 159953, 159954))
       + (select count(*) from sale_items where sale_id in (159951, 159953, 159954))
       + (select count(*) from services   where service_id in (141, 142))
       + (select count(*) from stock_movements
           where movement_id in (279392, 279393, 343458, 343459, 343460, 343461,
                                 343462, 343463, 343464, 343465))
    into v_live;
  if v_live <> 0 then
    raise exception
      '% of the 18 rows are already present - the restore is already done, or half done. Nothing written.',
      v_live;
  end if;

  raise notice 'backup present and complete: 3 sales, 3 sale_items, 2 services, 10 movements';
end $$;

-- --------------- STEP 2. the two chains must still end where they ended
--
-- The restored movements go back at the END of J1-0055's and J1-0455's
-- chains, carrying the balance_after values they had on 13 Nov. That is
-- only true if nothing has been recorded for those products since - which
-- is exactly what the top-up would do. Ledger order is
-- (movement_ts, movement_id), the same key web/scripts/lib/gapFill.mjs
-- sorts on.
do $$
declare
  r          record;
  v_newer    bigint;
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
    select b.movement_ts, b.movement_id into v_first_ts, v_first_id
      from backup.test1113_20261201_stock_movements b
     where b.product_id = r.product_id
     order by b.movement_ts, b.movement_id
     limit 1;
    if v_first_ts is null then
      raise exception '%: the backup holds no movement for this product. Nothing written.', r.sku;
    end if;

    select count(*) into v_newer
      from stock_movements m
     where m.product_id = r.product_id
       and (m.movement_ts, m.movement_id) > (v_first_ts, v_first_id);
    if v_newer > 0 then
      raise exception
        '%: % movement(s) have been recorded since the test session, so the backed-up balance_after values are stale and these rows no longer belong at the end of the chain. Remove the generated rows first (see this file''s header). Nothing written.',
        r.sku, v_newer;
    end if;

    -- The chain has to reconcile before the restore, or putting
    -- balance-neutral rows back cannot make it reconcile after.
    select m.balance_after into v_closing
      from stock_movements m
     where m.product_id = r.product_id
     order by m.movement_ts desc, m.movement_id desc
     limit 1;
    if v_closing is distinct from r.stock_on_hand then
      raise exception
        '%: the chain ends at % but stock_on_hand is % - fix that before restoring. Nothing written.',
        r.sku, v_closing, r.stock_on_hand;
    end if;
    raise notice '%: chain ends at % = stock_on_hand, nothing recorded since the test', r.sku, v_closing;
  end loop;
end $$;

-- ------------------------------------------------- STEP 3. the re-insert
--
-- sales before sale_items (sale_items.sale_id references it). Columns are
-- listed explicitly rather than `select *`, so a column added to either
-- table later makes this fail loudly instead of writing the wrong value
-- into the wrong place.
insert into sales (
  sale_id, sale_ts, user_id, user_role, total_amount, total_cost, status,
  voided_ts, note, source_type, customer_name, customer_contact,
  customer_address, customer_vehicle_brand, data_origin
) overriding system value
select
  sale_id, sale_ts, user_id, user_role, total_amount, total_cost, status,
  voided_ts, note, source_type, customer_name, customer_contact,
  customer_address, customer_vehicle_brand, data_origin
from backup.test1113_20261201_sales;

insert into sale_items (
  sale_item_id, sale_id, product_id, sku, quantity, unit_price, unit_cost,
  line_revenue, line_cost
) overriding system value
select
  sale_item_id, sale_id, product_id, sku, quantity, unit_price, unit_cost,
  line_revenue, line_cost
from backup.test1113_20261201_sale_items;

insert into stock_movements (
  movement_id, movement_ts, product_id, sku, movement_type, quantity,
  balance_after, user_id, reference, note, supplier, unit_cost, data_origin
) overriding system value
select
  movement_id, movement_ts, product_id, sku, movement_type, quantity,
  balance_after, user_id, reference, note, supplier, unit_cost, data_origin
from backup.test1113_20261201_stock_movements;

insert into services (
  service_id, service_ts, user_id, user_role, service_type, total_amount,
  status, voided_ts, customer_name, customer_contact, customer_address,
  customer_vehicle_brand, data_origin
) overriding system value
select
  service_id, service_ts, user_id, user_role, service_type, total_amount,
  status, voided_ts, customer_name, customer_contact, customer_address,
  customer_vehicle_brand, data_origin
from backup.test1113_20261201_services;

-- ---------------------------- STEP 4. back, and identical to the backup
do $$
declare
  r         record;
  v_n       bigint;
  v_diff    bigint;
  v_closing integer;
begin
  select count(*) into v_n from sales where sale_id in (159951, 159953, 159954);
  if v_n <> 3 then raise exception 'test sales: % rows back, expected 3. Rolling back.', v_n; end if;

  select count(*) into v_n from sale_items where sale_id in (159951, 159953, 159954);
  if v_n <> 3 then raise exception 'their sale_items: % rows back, expected 3. Rolling back.', v_n; end if;

  select count(*) into v_n from services where service_id in (141, 142);
  if v_n <> 2 then raise exception 'test services: % rows back, expected 2. Rolling back.', v_n; end if;

  select count(*) into v_n from stock_movements
   where movement_id in (279392, 279393, 343458, 343459, 343460, 343461,
                         343462, 343463, 343464, 343465);
  if v_n <> 10 then raise exception 'test movements: % rows back, expected 10. Rolling back.', v_n; end if;

  -- Column by column against the backup, on the rows that carry the
  -- figures: nothing restored approximately. `is not distinct from` on
  -- reference, because two of the ten movements have none.
  select count(*) into v_diff
    from backup.test1113_20261201_stock_movements b
    join stock_movements m using (movement_id)
   where (m.movement_ts, m.product_id, m.sku, m.movement_type, m.quantity,
          m.balance_after, m.data_origin)
         is distinct from
         (b.movement_ts, b.product_id, b.sku, b.movement_type, b.quantity,
          b.balance_after, b.data_origin)
      or m.reference is distinct from b.reference;
  if v_diff > 0 then
    raise exception '% restored movement(s) do not match the backup. Rolling back.', v_diff;
  end if;

  select count(*) into v_diff
    from backup.test1113_20261201_sale_items b
    join sale_items si using (sale_item_id)
   where (si.sale_id, si.product_id, si.sku, si.quantity, si.unit_price,
          si.unit_cost, si.line_revenue, si.line_cost)
         is distinct from
         (b.sale_id, b.product_id, b.sku, b.quantity, b.unit_price,
          b.unit_cost, b.line_revenue, b.line_cost);
  if v_diff > 0 then
    raise exception '% restored sale_item(s) do not match the backup. Rolling back.', v_diff;
  end if;

  select count(*) into v_diff
    from backup.test1113_20261201_sales b
    join sales s using (sale_id)
   where (s.sale_ts, s.user_id, s.user_role, s.total_amount, s.total_cost,
          s.status, s.voided_ts, s.source_type, s.data_origin)
         is distinct from
         (b.sale_ts, b.user_id, b.user_role, b.total_amount, b.total_cost,
          b.status, b.voided_ts, b.source_type, b.data_origin)
      or s.note is distinct from b.note;
  if v_diff > 0 then
    raise exception '% restored sale(s) do not match the backup. Rolling back.', v_diff;
  end if;

  select count(*) into v_diff
    from backup.test1113_20261201_services b
    join services sv using (service_id)
   where (sv.service_ts, sv.user_id, sv.user_role, sv.service_type,
          sv.total_amount, sv.status, sv.voided_ts, sv.data_origin)
         is distinct from
         (b.service_ts, b.user_id, b.user_role, b.service_type,
          b.total_amount, b.status, b.voided_ts, b.data_origin);
  if v_diff > 0 then
    raise exception '% restored service(s) do not match the backup. Rolling back.', v_diff;
  end if;

  -- And both chains still end at stock_on_hand, now on the restored
  -- closing row of each run.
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

  raise notice '--- all 18 rows restored, identical to the backup, both ledgers reconcile ---';
end $$;

commit;


-- =====================================================================
--  VERIFY, after running. One select at a time.
-- =====================================================================

-- 1. All 18 back. Expect 3, 3, 2, 10.
select
  (select count(*) from sales      where sale_id in (159951, 159953, 159954)) as sales_back,
  (select count(*) from sale_items where sale_id in (159951, 159953, 159954)) as items_back,
  (select count(*) from services   where service_id in (141, 142))            as services_back,
  (select count(*) from stock_movements
    where movement_id in (279392, 279393, 343458, 343459, 343460, 343461,
                          343462, 343463, 343464, 343465))                    as movements_back;

-- 2. The anchor is back on 13 Nov 2026, which is the point: the top-up
--    will no longer fill 3-12 Nov until the rows are removed again.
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

-- 3. Both ledgers end at stock_on_hand. Expect J1-0055 2/2 and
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
