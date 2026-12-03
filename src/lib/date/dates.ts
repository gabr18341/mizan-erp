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

const toLatin = (text: string) =>
  text.replace(/[٠-٩]/g, (d) => String(d.charCodeAt(0) - 0x660)).replace(/[۰-۹]/g, (d) => String(d.charCodeAt(0) - 0x6f0));

const SEPARATOR = /[/.\-\s\u00a0]/;

/**
 * What the date field shows while the person types (C3-2): digits only (an iPhone's numeric keypad has no "/") get the "/" inserted
 * when the next part's first digit arrives, so Backspace is never stuck on a separator; a separator typed after one digit pads it
 * ("1/" -> "01/"); "/", "-", "." and spaces all count as separators; Arabic-Indic and Persian digits become Latin; an ISO date pasted
 * from elsewhere (2026-12-25) is turned round; anything else is dropped. At most dd/mm/yyyy.
 */
export function maskDateInput(text: string): string {
  const latin = toLatin(text).trim();
  const iso = /^(\d{4})-(\d{1,2})-(\d{1,2})$/.exec(latin);
  if (iso) return `${iso[3].padStart(2, "0")}/${iso[2].padStart(2, "0")}/${iso[1]}`;
  const parts = ["", "", ""];
  const sepAfter = [false, false];
  let at = 0;
  for (const ch of latin) {
    if (/\d/.test(ch)) {
      if (at === 2 && parts[2].length === 4) break;
      parts[at] += ch;
      if (at < 2 && parts[at].length === 2) at++;
    } else if (SEPARATOR.test(ch)) {
      if (at < 2 && parts[at] !== "") { parts[at] = parts[at].padStart(2, "0"); sepAfter[at] = true; at++; }
      else if (at > 0 && parts[at] === "") sepAfter[at - 1] = true;
    }
  }
  let out = parts[0];
  if (parts[1] !== "" || sepAfter[0]) out += "/" + parts[1];
  if (parts[2] !== "" || sepAfter[1]) out += "/" + parts[2];
  return out;
}

/** What a person typed (day first; "/", "-", "." or none between; Arabic digits allowed; an ISO paste too) as ISO, or null when it is not a real date. */
export function displayToIso(text: string): string | null {
  const m = /^(\d{2})\/(\d{2})\/(\d{4})$/.exec(maskDateInput(text));
  if (!m) return null;
  const [d, mo, y] = [+m[1], +m[2], +m[3]];
  if (y < 1 || !isRealDate(y, mo, d)) return null;
  return `${m[3]}-${m[2]}-${m[1]}`;
}

export type DateProblem = "required" | "format" | "notReal" | "min" | "max" | null;

/** What is wrong with the typed text: missing, not yet dd/mm/yyyy, not a calendar day (31/02), or outside min..max (ISO). */
export function dateProblem(text: string, opts: { required?: boolean; min?: string; max?: string } = {}): DateProblem {
  const shown = maskDateInput(text);
  if (shown === "") return opts.required ? "required" : null;
  if (!/^\d{2}\/\d{2}\/\d{4}$/.test(shown)) return "format";
  const iso = displayToIso(shown);
  if (!iso) return "notReal";
  if (opts.min && iso < opts.min) return "min";
  if (opts.max && iso > opts.max) return "max";
  return null;
}
