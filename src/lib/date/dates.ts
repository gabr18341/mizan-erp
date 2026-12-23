// Dates for the shared date components. The stored value is always ISO yyyy-mm-dd; the screen shows day/month/year whatever the
// browser's locale is. Pure.

/** The company's calendar day (yyyy-mm-dd) in `timeZone` at `now`: never the UTC day (Khartoum is UTC+2). */
export function todayIso(timeZone: string, now: Date = new Date()): string {
  const parts = new Intl.DateTimeFormat("en-CA", { timeZone, year: "numeric", month: "2-digit", day: "2-digit" }).formatToParts(now);
  const get = (t: string) => parts.find((p) => p.type === t)?.value ?? "";
  return `${get("year")}-${get("month")}-${get("day")}`;
}

/** The company's zone wherever a moment is shown to every member alike (a stock document's steps, the time a report was printed). */
export const COMPANY_TZ = "Africa/Khartoum";

/** "03/12/2026 10:15" in the company's zone. */
export function dayTime(at: Date): string {
  const p = Object.fromEntries(new Intl.DateTimeFormat("en-GB", {
    timeZone: COMPANY_TZ, year: "numeric", month: "2-digit", day: "2-digit", hour: "2-digit", minute: "2-digit", hourCycle: "h23",
  }).formatToParts(at).map((x) => [x.type, x.value]));
  return `${p.day}/${p.month}/${p.year} ${p.hour}:${p.minute}`;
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

const SEPARATOR_RUN = /[/.\-\s\u00a0]/;

const MAX = [2, 2, 4];

/**
 * What the date field shows while the person types (C3-2, m4-3). Digits flow into the part being typed and on into the next one, the
 * "/" appearing when the next part starts (so Backspace is never stuck on a separator); a separator typed after one digit pads it
 * ("1/" -> "01/"); "/", "-", "." and spaces all count as separators; Arabic-Indic and Persian digits become Latin; an ISO date pasted
 * from elsewhere (2026-12-25) is turned round. Digits are never dropped or pushed into another part: a part that already ends with a
 * separator keeps what it holds (a 9 inserted in "25/12/2026" gives "295/12/2026", refused), and digits beyond dd/mm/yyyy stay in
 * the year (refused). Other characters are dropped.
 */
export function maskDateInput(text: string): string {
  const latin = toLatin(text).trim();
  const iso = /^(\d{4})-(\d{1,2})-(\d{1,2})$/.exec(latin);
  if (iso) return `${iso[3].padStart(2, "0")}/${iso[2].padStart(2, "0")}/${iso[1]}`;
  // the text between separators; an empty piece (two separators in a row, or one at the start) adds nothing
  const pieces = latin.split(SEPARATOR_RUN).map((p) => p.replace(/\D/g, ""));
  const endsOpen = pieces[pieces.length - 1] === "";
  const filled = pieces.filter((p, i) => p !== "" || i === pieces.length - 1);
  const parts: string[] = [];
  filled.forEach((piece, i) => {
    const last = i === filled.length - 1;
    if (!last) {
      // ended by a separator: kept as typed (a 1-digit day or month is padded), never cut or pushed along
      const at = parts.length;
      parts.push(at < 2 && piece.length === 1 ? piece.padStart(2, "0") : piece);
      return;
    }
    // the part being typed flows into the next ones; the year (or any part past the third) takes what is left
    let rest = piece;
    // after a part that is already too long nothing is reshaped any more: the text is shown as typed and refused
    if (parts.some((p, k) => p.length > (MAX[k] ?? 4))) { if (rest !== "") parts.push(rest); rest = ""; }
    while (rest !== "") {
      const at = parts.length;
      const take = at < 2 ? MAX[at] : rest.length;
      parts.push(rest.slice(0, take));
      rest = rest.slice(take);
    }
    if (endsOpen && piece === "" && parts.length > 0) parts.push("");
  });
  return parts.map((p, i) => (i === 0 ? p : "/" + p)).join("");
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

/**
 * A day coming from the platform's own date control (m5-1): checked like a typed one. A day outside min..max is shown (so the person
 * sees what was picked) but not given to the parent, with its problem. A year below 1000 is a year still being typed into the native
 * control on a browser without showPicker ("0002" after the first digit): unfinished, no value and no error yet.
 */
export function nativeDatePick(iso: string, opts: { required?: boolean; min?: string; max?: string }):
  { value: string; text: string; problem: DateProblem; unfinished?: true } {
  if (iso === "") return { value: "", text: "", problem: opts.required ? "required" : null };
  const parts = /^(\d{4})-(\d{2})-(\d{2})$/.exec(iso);
  const text = parts ? `${parts[3]}/${parts[2]}/${parts[1]}` : isoToDisplay(iso);
  if (/^0\d{3}-/.test(iso)) return { value: "", text, problem: null, unfinished: true };
  const problem = dateProblem(text, opts);
  return { value: problem ? "" : iso, text, problem };
}

/** The day a subscription ends for a merchant (Khartoum): the platform's page and its messages, never the UTC day. */
export const endDay = (iso: string): string => new Date(iso).toLocaleDateString("en-CA", { timeZone: "Africa/Khartoum" });
