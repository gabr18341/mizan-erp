// Dates for the shared date components. The stored value is always ISO yyyy-mm-dd; the screen shows day/month/year whatever the
// browser's locale is. Pure.

/** The company's calendar day (yyyy-mm-dd) in `timeZone` at `now`: never the UTC day (Khartoum is UTC+2). */
export function todayIso(timeZone: string, now: Date = new Date()): string {
  const parts = new Intl.DateTimeFormat("en-CA", { timeZone, year: "numeric", month: "2-digit", day: "2-digit" }).formatToParts(now);
  const get = (t: string) => parts.find((p) => p.type === t)?.value ?? "";
  return `${get("year")}-${get("month")}-${get("day")}`;
}

const isRealDate = (y: number, m: number, d: number) => {
  const dt = new Date(Date.UTC(y, m - 1, d));
  return dt.getUTCFullYear() === y && dt.getUTCMonth() === m - 1 && dt.getUTCDate() === d;
};

/** "2026-12-31" -> "31/12/2026"; anything that is not a real ISO date -> "". */
export function isoToDisplay(iso: string): string {
  const m = /^(\d{4})-(\d{2})-(\d{2})$/.exec(iso);
  if (!m || !isRealDate(+m[1], +m[2], +m[3])) return "";
  return `${m[3]}/${m[2]}/${m[1]}`;
}

/** What a person typed (day first; "/", "-" or "." between; Arabic digits allowed) as ISO, or null when it is not a real date. */
export function displayToIso(text: string): string | null {
  const latin = text
    .replace(/[٠-٩]/g, (d) => String(d.charCodeAt(0) - 0x660))
    .replace(/[۰-۹]/g, (d) => String(d.charCodeAt(0) - 0x6f0))
    .trim();
  const m = /^(\d{1,2})[/.-](\d{1,2})[/.-](\d{4})$/.exec(latin);
  if (!m) return null;
  const [d, mo, y] = [+m[1], +m[2], +m[3]];
  if (!isRealDate(y, mo, d)) return null;
  return `${y}-${String(mo).padStart(2, "0")}-${String(d).padStart(2, "0")}`;
}
