// Display helpers of the stock document screens (strings only, server and client). Dates in the company's zone, Latin digits.
import { isoToDisplay } from "@/lib/date/dates";
import type { DocNames, Me } from "@/types/stock";
import { fmtNum, nameOf } from "../format";

export const COMPANY_TZ = "Africa/Khartoum";
export { fmtNum, nameOf };

/** "2026-12-03T08:15:00Z" -> "03/12/2026 10:15" in the company's zone. */
export function fmtWhen(iso: string | null | undefined): string | undefined {
  if (!iso) return undefined;
  const p = Object.fromEntries(new Intl.DateTimeFormat("en-GB", {
    timeZone: COMPANY_TZ, year: "numeric", month: "2-digit", day: "2-digit", hour: "2-digit", minute: "2-digit", hourCycle: "h23",
  }).formatToParts(new Date(iso)).map((x) => [x.type, x.value]));
  return `${p.day}/${p.month}/${p.year} ${p.hour}:${p.minute}`;
}

/** "10:05" in the company's zone. */
export function fmtTime(iso: string | null | undefined): string {
  if (!iso) return "";
  return new Intl.DateTimeFormat("en-GB", { timeZone: COMPANY_TZ, hour: "2-digit", minute: "2-digit", hourCycle: "h23" }).format(new Date(iso));
}

/** The day of a timestamp in the company's zone: "03/12/2026". */
export const fmtDay = (iso: string | null | undefined) => (iso ? (fmtWhen(iso) ?? "").slice(0, 10) : "");
export const fmtIsoDate = (iso: string | null | undefined) => (iso ? isoToDisplay(iso.slice(0, 10)) : "");

/** Who did it: "you", the member's e-mail, or the role name when there is no e-mail. */
export function personLabel(names: DocNames, id: string | null | undefined, me: Me | null, words: { you: string; someone: string; role: (r: string) => string }): string | undefined {
  if (!id) return undefined;
  if (me && (id === me.userId || id === me.memberId)) return words.you;
  const p = names.people[id];
  if (!p) return words.someone;
  return p.email ?? words.role(p.role);
}

export const itemLabel = (names: DocNames, id: string, locale: string) => {
  const i = names.items[id];
  return i ? nameOf(i, locale) : "—";
};
export const unitLabel = (names: DocNames, id: string | undefined, locale: string) => {
  const u = id ? names.units[id] : undefined;
  return u ? nameOf(u, locale) : "";
};
export const warehouseLabel = (names: DocNames, id: string, locale: string, unknown = "—") => {
  const w = names.warehouses[id];
  return w ? nameOf(w, locale) : unknown;
};

/** A document number inside a sentence or a title: kept in one piece and in its own direction ("ADJ-MAIN-9" never splits at a hyphen, minor 24). */
export const isolated = (number: string) => `\u2068${number.replace(/-/g, "\u2011")}\u2069`;

/** A code shown in a narrow cell (a batch number, an item code): its hyphens never break the line ("LB-2611" stays whole, minor 23). */
export const unbroken = (code: string) => code.replace(/-/g, "\u2011");
