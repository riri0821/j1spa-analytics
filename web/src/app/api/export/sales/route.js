import { requireOwner } from "@/lib/requireOwner";
import { createAdminClient } from "@/lib/supabase/admin";
import { toCsv, csvResponse } from "@/lib/csv";
import { addDays, isValidDate, manilaInstant } from "@/lib/grossNetRange";

const COLUMNS = [
  { key: "sale_id", label: "sale_id" },
  { key: "date", label: "date" },
  { key: "sku", label: "sku" },
  { key: "name", label: "name" },
  { key: "quantity", label: "quantity" },
  { key: "unit_price", label: "unit_price" },
  { key: "unit_cost", label: "unit_cost" },
  { key: "line_revenue", label: "line_revenue" },
  { key: "note", label: "note" },
];

// One row per sale line item (matching the shape Data Import used to
// accept), filtered to confirmed sales in [start, end] inclusive.
export async function GET(request) {
  const auth = await requireOwner();
  if (auth.error) return auth.error;

  const { searchParams } = new URL(request.url);
  const start = searchParams.get("start");
  const end = searchParams.get("end");
  // Validated, not just present: addDays() on a malformed date builds an
  // Invalid Date and throws on toISOString(), which would 500 the request
  // instead of saying what was wrong.
  if (!isValidDate(start) || !isValidDate(end)) {
    return Response.json({ error: "start and end are required (YYYY-MM-DD)." }, { status: 400 });
  }
  if (start > end) {
    return Response.json({ error: "start must not be after end." }, { status: 400 });
  }
  // Manila day bounds, not UTC ones. `${end}T00:00:00Z` put the window
  // eight hours out from every screen in the app, so a CSV for a given date
  // range quietly disagreed with the totals the Sales Tracker showed for the
  // same dates - the worst kind of reporting bug, because both look right.
  const startInstant = manilaInstant(start);
  const endExclusive = manilaInstant(addDays(end, 1));

  // Service-role, not the caller's session: this exports cost columns, and
  // migration 034 revokes those from `authenticated` - which an owner's
  // session is too. requireOwner() above is the gate; this is server-side
  // only and the key never leaves it.
  const supabase = createAdminClient();
  const { data, error } = await supabase
    .from("sale_items")
    .select("sale_id, sku, quantity, unit_price, unit_cost, line_revenue, products(name), sales!inner(sale_ts, note, status)")
    .eq("sales.status", "confirmed")
    .gte("sales.sale_ts", startInstant)
    .lt("sales.sale_ts", endExclusive)
    // sale_ts lives on the embedded `sales`, which PostgREST can only order
    // within the embed, not across the top-level rows - so the sort is done
    // below, once each line carries its sale's timestamp.
    .order("sale_id");

  if (error) return Response.json({ error: error.message }, { status: 400 });

  const rows = (data ?? []).map((r) => ({
    sale_id: r.sale_id,
    date: r.sales?.sale_ts,
    sku: r.sku,
    name: r.products?.name,
    quantity: r.quantity,
    unit_price: r.unit_price,
    unit_cost: r.unit_cost,
    line_revenue: r.line_revenue,
    note: r.sales?.note,
  }));

  // Chronological, by time rather than by id: an id reflects when a row was
  // entered, not the date it records, so ordering by id could put a
  // back-dated sale last in a CSV that reads as a timeline. sale_id is the tie-break,
  // which also keeps one sale's lines together.
  rows.sort((a, b) => {
    const at = Date.parse(a.date ?? "");
    const bt = Date.parse(b.date ?? "");
    if (at !== bt) return at - bt;
    return a.sale_id - b.sale_id;
  });

  const csv = toCsv(COLUMNS, rows);
  return csvResponse(`sales-${start}-to-${end}.csv`, csv);
}
