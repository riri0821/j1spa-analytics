// A text cell that starts with = + - @ (or a tab / carriage return) is read
// as a formula by Excel and Google Sheets, and sales.note is free text that
// staff type - so a note like =HYPERLINK(...) would run when the owner opens
// the export. Such cells get a leading apostrophe, which spreadsheets treat
// as "this is text". Plain numbers, negative ones included, are left alone:
// they are values, not formulas, and must stay numbers in the sheet.
const FORMULA_START = /^[=+\-@\t\r]/;
const PLAIN_NUMBER = /^-?\d+(\.\d+)?$/;

function escapeField(value) {
  let s = value === null || value === undefined ? "" : String(value);
  if (typeof value !== "number" && FORMULA_START.test(s) && !PLAIN_NUMBER.test(s)) {
    s = `'${s}`;
  }
  return /[",\r\n]/.test(s) ? `"${s.replace(/"/g, '""')}"` : s;
}

/** columns: [{ key, label }]; rows: array of plain objects. */
export function toCsv(columns, rows) {
  const header = columns.map((c) => escapeField(c.label)).join(",");
  const lines = rows.map((row) => columns.map((c) => escapeField(row[c.key])).join(","));
  return [header, ...lines].join("\r\n");
}

export function csvResponse(filename, csv) {
  return new Response(csv, {
    headers: {
      "Content-Type": "text/csv; charset=utf-8",
      "Content-Disposition": `attachment; filename="${filename}"`,
    },
  });
}
