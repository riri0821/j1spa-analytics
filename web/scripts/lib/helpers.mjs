// Shared helpers for the node scripts under web/scripts. No DB access
// here - see db.mjs for that.

// ---------------------------------------------------------------- Manila

// The Philippines is UTC+8 all year (no DST since 1978), so Manila wall
// clock is a fixed offset from UTC. Every timestamp these scripts generate
// is positioned by Manila local time, never the machine's zone.
export const MANILA_OFFSET_MS = 8 * 60 * 60 * 1000;

export const STORE_OPEN_HOUR = 8; // 8 AM
export const STORE_CLOSE_HOUR = 18; // 6 PM (exclusive)

/** Manila calendar fields for an epoch-ms instant. */
export function manilaParts(ms) {
  const d = new Date(ms + MANILA_OFFSET_MS);
  return {
    year: d.getUTCFullYear(),
    month: d.getUTCMonth() + 1,
    day: d.getUTCDate(),
    hour: d.getUTCHours(),
    minute: d.getUTCMinutes(),
    weekday: d.getUTCDay(), // 0 = Sunday
  };
}

/** The instant of a given Manila wall-clock time on the Manila date of `ms`. */
export function manilaSameDayAt(ms, hour, minute = 0, second = 0) {
  const d = new Date(ms + MANILA_OFFSET_MS);
  d.setUTCHours(hour, minute, second, 0);
  return d.getTime() - MANILA_OFFSET_MS;
}

export function addDaysMs(ms, days) {
  return ms + days * 86400000;
}

// ------------------------------------------------------------------ PRNG

/**
 * Small deterministic PRNG (mulberry32). Deterministic on purpose:
 * planning the same input twice must produce the identical plan, and a
 * report is only useful if re-running reproduces it.
 */
export function makeRand(seed) {
  let a = seed >>> 0;
  return function rand() {
    a = (a + 0x6d2b79f5) >>> 0;
    let t = a;
    t = Math.imul(t ^ (t >>> 15), t | 1);
    t ^= t + Math.imul(t ^ (t >>> 7), t | 61);
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
}

export function randInt(rand, min, max) {
  return min + Math.floor(rand() * (max - min + 1));
}

// -------------------------------------------------------------- reporting

export function fmtInt(n) {
  return Number(n).toLocaleString("en-US");
}

export function section(title) {
  console.log(`\n${"=".repeat(74)}\n  ${title}\n${"=".repeat(74)}`);
}

export function table(rows, columns) {
  if (rows.length === 0) return;
  const widths = columns.map((c) => Math.max(c.label.length, ...rows.map((r) => String(c.get(r) ?? "").length)));
  const line = (cells) => "  " + cells.map((c, i) => (columns[i].right ? c.padStart(widths[i]) : c.padEnd(widths[i]))).join("  ");
  console.log(line(columns.map((c) => c.label)));
  console.log("  " + widths.map((w) => "-".repeat(w)).join("  "));
  for (const r of rows) console.log(line(columns.map((c) => String(c.get(r) ?? ""))));
}

/** Delivery-receipt reference, e.g. DR-2023-0412. */
export function deliveryReceipt(ms) {
  const p = manilaParts(ms);
  return `DR-${p.year}-${String(p.month).padStart(2, "0")}${String(p.day).padStart(2, "0")}`;
}
