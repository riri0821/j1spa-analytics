import { redirect } from "next/navigation";
import { createClient } from "@/lib/supabase/server";
import { buildLedger, formatManilaDate, manilaDayStart, paginateLedger, parseDateParam } from "@/lib/ledger";
import { escapeLikeTerm } from "@/lib/searchFilter";
import { theme, CATEGORICAL, DELTA_DOWN, DELTA_UP } from "../../dashboard/theme";
import Sidebar from "../../dashboard/Sidebar";
import Card from "../../dashboard/Card";
import LedgerDateFilter from "./LedgerDateFilter";
import LedgerPagination from "./LedgerPagination";

// PostgREST caps a response at 1000 rows, so a long-lived product's history
// has to be paged through - a single select would silently stop at the cap
// and every balance below it would be wrong.
const PAGE_SIZE = 1000;

async function fetchAllMovements(supabase, productId) {
  const all = [];
  for (let offset = 0; ; offset += PAGE_SIZE) {
    const { data, error } = await supabase
      .from("stock_movements")
      .select("movement_id, movement_ts, movement_type, quantity, balance_after, reference, note, supplier, user_id")
      .eq("product_id", productId)
      .order("movement_ts", { ascending: true })
      .order("movement_id", { ascending: true })
      .range(offset, offset + PAGE_SIZE - 1);

    if (error) throw new Error(`stock_movements read failed: ${error.message}`);

    all.push(...(data ?? []));
    if (!data || data.length < PAGE_SIZE) return all;
  }
}

// The SKU comes from the URL rather than from a lookup: generateMetadata
// runs as its own pass, and a second products query just to title the tab
// would double the page's cost for a product the page below is about to read
// anyway. A SKU that matches nothing still titles the "not found" card
// correctly.
export async function generateMetadata({ params }) {
  const { sku } = await params;
  return { title: `Ledger ${decodeURIComponent(sku)}` };
}

function peso(n) {
  return `₱${Number(n ?? 0).toLocaleString(undefined, { minimumFractionDigits: 2, maximumFractionDigits: 2 })}`;
}

export default async function LedgerPage({ params, searchParams }) {
  const supabase = await createClient();
  const {
    data: { user },
  } = await supabase.auth.getUser();

  if (!user) redirect("/login");

  const { data: profile } = await supabase
    .from("profiles")
    .select("role, full_name")
    .eq("id", user.id)
    .single();

  if (profile?.role !== "owner") redirect("/sales");

  const { sku: skuParam } = await params;
  const query = await searchParams;
  const from = parseDateParam(query.from);
  const to = parseDateParam(query.to);

  // SKUs are stored upper-case, but a hand-typed or older link can arrive in
  // any case. escapeLikeTerm keeps a SKU containing % or _ from being read
  // as a LIKE wildcard and matching a different product - this is where that
  // helper came from, and it is now shared with the search boxes.
  const requestedSku = decodeURIComponent(skuParam);
  const { data: product } = await supabase
    .from("products")
    // No created_at: the Beginning balance row used to fall back to it for
    // its date, which was the bug (an imported catalogue's created_at is the
    // import date, later than the movements it sat above). Nothing else on
    // this page reads it.
    // No supplier either: migration 041 revokes that column from
    // `authenticated`, which the owner's own session is too. It comes from
    // owner_product_catalog() below instead.
    .select("product_id, sku, name, category, brand, unit_price, reorder_point, stock_on_hand")
    .ilike("sku", escapeLikeTerm(requestedSku))
    .maybeSingle();

  if (!product) {
    return (
      <Shell fullName={profile.full_name} role={profile.role}>
        <Card title="Product not found" subtitle={`No product matches SKU "${requestedSku}".`}>
          <a href="/dashboard" className="text-sm" style={{ color: CATEGORICAL[0] }}>
            ← Back to dashboard
          </a>
        </Card>
      </Shell>
    );
  }

  // Supplier through the owner-checked function the Products screen reads
  // (migration 033), because the column itself is owner-only from 041 and a
  // definer function is not subject to column privileges. The function
  // escapes the LIKE metacharacters in p_search itself, and it searches
  // name/sku/supplier/category, so the exact SKU is picked out of whatever
  // comes back. A failure or a miss leaves the detail exactly as it renders
  // for a product with no supplier - this lookup must never take the page
  // down.
  let supplier = null;
  try {
    const { data: catalogRows, error: supplierError } = await supabase.rpc("owner_product_catalog", {
      p_search: product.sku,
      p_category: null,
      p_limit: 2000,
    });
    if (supplierError) {
      console.error(`ledger: supplier lookup failed for ${product.sku}:`, supplierError.message);
    } else {
      supplier = (catalogRows ?? []).find((r) => r.sku === product.sku)?.supplier ?? null;
    }
  } catch (err) {
    console.error(`ledger: supplier lookup threw for ${product.sku}:`, err.message);
  }

  const movements = await fetchAllMovements(supabase, product.product_id);

  const userIds = [...new Set(movements.map((m) => m.user_id).filter(Boolean))];
  const { data: staff } = userIds.length
    ? await supabase.from("profiles").select("id, full_name").in("id", userIds)
    : { data: [] };
  const names = new Map((staff ?? []).map((s) => [s.id, s.full_name]));

  const ledger = buildLedger({ product, movements, from, to, names });
  // Only the rendering is paged: every balance, total and warning below is
  // computed from the whole selected period.
  const view = paginateLedger(ledger, query.page);

  // Only meaningful for an open-ended period: with a "To" date the ledger
  // stops before today's movements, so a mismatch there is expected.
  const balanceMismatch = !to && ledger.endingBalance !== product.stock_on_hand;

  const forecastHref = `/forecasting?sku=${encodeURIComponent(product.sku)}`;

  return (
    <Shell fullName={profile.full_name} role={profile.role}>
      {/* No right-hand content on this row. Topbar is `fixed right-3 top-3
          z-50`, so at md+ (where main's content starts at its p-8 padding,
          above the bar's lower edge) anything right-aligned here is covered
          by the account menu - which is what hid all but a strip of the
          forecast button. The other screens with header controls offset
          them with mt-10 for the same reason (sales, decision-support);
          here the button moved into the Item details header below, which is
          clear of the bar at every width and already has a slot for it. */}
      <div className="mb-6">
        <a href="/dashboard" className="text-xs" style={{ color: CATEGORICAL[0] }}>
          ← Back to dashboard
        </a>
        <h1 className="mt-1 text-xl font-semibold" style={{ color: theme.textPrimary }}>
          Stock Ledger · <span className="font-mono">{product.sku}</span>
        </h1>
        <p className="text-sm" style={{ color: theme.textMuted }}>
          {product.name}
        </p>
      </div>

      <div className="mb-4">
        <Card
          title="Item details"
          // Card's header is flex-wrap with min-w-0 actions, so on a narrow
          // screen this drops to its own line under the title instead of
          // widening the card.
          actions={
            <a
              href={forecastHref}
              className="inline-block rounded px-4 py-1.5 text-sm font-medium whitespace-nowrap"
              style={{ backgroundColor: theme.accent, color: "#05230f" }}
            >
              View demand forecast
            </a>
          }
        >
          <dl className="grid gap-4 text-sm sm:grid-cols-3 lg:grid-cols-6">
            <Detail label="Category" value={product.category} />
            <Detail label="Brand" value={product.brand} />
            <Detail label="Supplier" value={supplier} />
            <Detail label="Unit price" value={peso(product.unit_price)} numeric />
            <Detail label="Stock on hand" value={product.stock_on_hand} numeric />
            <Detail label="Reorder point" value={product.reorder_point} numeric />
          </dl>
        </Card>
      </div>

      <Card
        title="Ledger"
        subtitle={
          from || to
            ? `Movements from ${from ? formatManilaDate(manilaDayStart(from)) : "the beginning"} to ${to ? formatManilaDate(manilaDayStart(to)) : "today"}`
            : "Every movement recorded for this item"
        }
        actions={<LedgerDateFilter sku={product.sku} from={from} to={to} />}
      >
        <div className="flex flex-col gap-3">
          {balanceMismatch && (
            <p
              className="rounded border px-3 py-2 text-xs"
              style={{ borderColor: "#fab21955", backgroundColor: "#fab21916", color: "#fab219" }}
            >
              Ledger balance ({ledger.endingBalance}) does not match current stock on hand (
              {product.stock_on_hand}).
            </p>
          )}

          {ledger.rows.length > 0 && (
            <div className="flex justify-end">
              <LedgerPagination
                sku={product.sku}
                from={from}
                to={to}
                page={view.page}
                totalPages={view.totalPages}
                rangeStart={view.rangeStart}
                rangeEnd={view.rangeEnd}
                total={view.total}
              />
            </div>
          )}

          <div className="overflow-x-auto rounded-lg border" style={{ borderColor: theme.border }}>
            <table className="w-full text-left text-sm">
              <thead>
                <tr style={{ color: theme.textMuted }}>
                  <th className="px-3 py-2 font-normal">Date</th>
                  <th className="px-3 py-2 font-normal">Particulars</th>
                  <th className="px-3 py-2 font-normal">Supplier</th>
                  <th className="px-3 py-2 text-right font-normal">IN (DR)</th>
                  <th className="px-3 py-2 text-right font-normal">OUT (CR)</th>
                  <th className="px-3 py-2 text-right font-normal">Balance</th>
                  <th className="px-3 py-2 font-normal">Recorded by</th>
                </tr>
              </thead>
              <tbody>
                {/* A stock card opens either at the period's own beginning
                    balance, or - from the second page on - at whatever the
                    page before it closed on. */}
                {view.isFirstPage ? (
                  <MarkerRow
                    dateLabel={ledger.beginningDateLabel}
                    label="Beginning balance"
                    balance={ledger.beginningBalance}
                  />
                ) : (
                  <MarkerRow label="Balance brought forward" balance={view.broughtForward} />
                )}

                {view.rows.map((r) => (
                  <tr key={r.movementId} className="border-t" style={{ borderColor: theme.border }}>
                    <td className="px-3 py-2 whitespace-nowrap" style={{ color: theme.textSecondary }}>
                      {r.dateLabel}
                    </td>
                    <td className="px-3 py-2" style={{ color: theme.textPrimary }}>
                      {r.particulars}
                    </td>
                    <td className="px-3 py-2" style={{ color: theme.textSecondary }}>
                      {r.supplier}
                    </td>
                    <td className="px-3 py-2 text-right tabular-nums" style={{ color: DELTA_UP }}>
                      {r.quantityIn ?? ""}
                    </td>
                    <td className="px-3 py-2 text-right tabular-nums" style={{ color: DELTA_DOWN }}>
                      {r.quantityOut ?? ""}
                    </td>
                    <td className="px-3 py-2 text-right tabular-nums" style={{ color: theme.textPrimary }}>
                      {r.balance}
                    </td>
                    <td className="px-3 py-2" style={{ color: theme.textSecondary }}>
                      {r.recordedBy}
                    </td>
                  </tr>
                ))}

                {!view.isLastPage && (
                  <MarkerRow label="Balance carried forward" balance={view.carriedForward} />
                )}

                {/* The totals close the period, not the page, so they belong
                    on the last page only - and they stay period-wide. */}
                {view.isLastPage && (
                  <tr className="border-t" style={{ borderColor: theme.border, backgroundColor: theme.cardBgAlt }}>
                    <td className="px-3 py-2" />
                    <td className="px-3 py-2 font-medium" style={{ color: theme.textPrimary }}>
                      Total transactions as of {ledger.asOfLabel}
                    </td>
                    <td className="px-3 py-2" />
                    <td className="px-3 py-2 text-right font-medium tabular-nums" style={{ color: DELTA_UP }}>
                      {ledger.totalIn}
                    </td>
                    <td className="px-3 py-2 text-right font-medium tabular-nums" style={{ color: DELTA_DOWN }}>
                      {ledger.totalOut}
                    </td>
                    <td className="px-3 py-2 text-right font-medium tabular-nums" style={{ color: theme.textPrimary }}>
                      {ledger.endingBalance}
                    </td>
                    <td className="px-3 py-2" />
                  </tr>
                )}
              </tbody>
            </table>
          </div>

          {ledger.rows.length === 0 && (
            <p className="text-xs" style={{ color: theme.textMuted }}>
              No transactions in this period.
            </p>
          )}
        </div>
      </Card>
    </Shell>
  );
}

// The non-movement lines of the stock card - beginning balance, and the
// brought/carried forward pair that joins one page to the next. All three
// share this markup so a carry line cannot drift into looking like a real
// movement: no quantities, no supplier, no recorder.
function MarkerRow({ dateLabel, label, balance }) {
  return (
    <tr className="border-t" style={{ borderColor: theme.border }}>
      <td className="px-3 py-2" style={{ color: theme.textSecondary }}>
        {dateLabel}
      </td>
      <td className="px-3 py-2 font-medium" style={{ color: theme.textPrimary }}>
        {label}
      </td>
      <td className="px-3 py-2" />
      <td className="px-3 py-2" />
      <td className="px-3 py-2" />
      <td className="px-3 py-2 text-right font-medium tabular-nums" style={{ color: theme.textPrimary }}>
        {balance}
      </td>
      <td className="px-3 py-2" />
    </tr>
  );
}

function Detail({ label, value, numeric }) {
  return (
    <div>
      <dt className="text-xs" style={{ color: theme.textMuted }}>
        {label}
      </dt>
      <dd className={numeric ? "tabular-nums" : ""} style={{ color: theme.textPrimary }}>
        {value}
      </dd>
    </div>
  );
}

function Shell({ fullName, role, children }) {
  return (
    <div
      className="flex flex-col md:flex-row h-screen overflow-hidden font-sans"
      style={{ backgroundColor: theme.pageBg }}
    >
      <Sidebar active="dashboard" fullName={fullName} role={role} />
      <main className="flex-1 overflow-y-auto p-4 md:p-8">{children}</main>
    </div>
  );
}
