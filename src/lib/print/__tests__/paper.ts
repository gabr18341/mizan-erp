import type { ReactNode } from "react";
import { createTranslator } from "next-intl";
import { renderToReadableStream } from "react-dom/server";
import ar from "@/i18n/ar.json";
import en from "@/i18n/en.json";
import { now } from "./paper-intl";

// The harness of the drawn-paper tests: what stands on a printed document or report, read back from the HTML of its real page or view. The data
// goes in as the database answers it (`db`: rows by table, answers by RPC, `fail` = the read that breaks), so a figure, a name or a status taken
// from another field on the way to the paper shows another value than the test wrote.
type Row = Record<string, unknown>;
type Answer = { data: unknown; error: { code: string; message: string } | null };
export const db = { tables: {} as Record<string, Row[]>, rpc: {} as Record<string, unknown>, fail: new Set<string>(), asked: [] as { name: string; args: Row }[] };
export const at = { locale: "ar" as "ar" | "en", shell: null as unknown };
export const reset = () => { db.tables = {}; db.rpc = {}; db.fail = new Set(); db.asked = []; reads.clear(); at.locale = "ar"; at.shell = null; };

const broken = { code: "XX000", message: "the read broke" };
export const reads = new Map<string, number>();
/** `fail` names a table, or one read of it: "payroll_runs#2" = the second. */
const breaks = (table: string) => { const n = (reads.get(table) ?? 0) + 1; reads.set(table, n); return db.fail.has(table) || db.fail.has(`${table}#${n}`); };
function from(table: string) {
  const fails = breaks(table);
  const tests: ((r: Row) => boolean)[] = [];
  const b: Record<string, unknown> = {};
  for (const m of ["select", "order", "limit", "range", "gte", "lte", "or", "is", "not"]) b[m] = () => b;
  // a row that does not carry the column was not written with it: only a different value leaves it out
  b.eq = (c: string, v: unknown) => { tests.push((r) => !(c in r) || r[c] === v); return b; };
  b.neq = (c: string, v: unknown) => { tests.push((r) => !(c in r) || r[c] !== v); return b; };
  b.in = (c: string, v: unknown[]) => { tests.push((r) => !(c in r) || v.includes(r[c])); return b; };
  b.ilike = (c: string, v: string) => { tests.push((r) => !(c in r) || String(r[c]).toLowerCase() === v.toLowerCase()); return b; };
  const rows = () => (db.tables[table] ?? []).filter((r) => tests.every((t) => t(r)));
  const answer = (one: boolean): Answer => (fails ? { data: null, error: broken } : { data: one ? rows()[0] ?? null : rows(), error: null });
  b.maybeSingle = b.single = () => Promise.resolve(answer(true));
  b.then = (ok: (r: Answer) => unknown, bad?: (e: unknown) => unknown) => Promise.resolve(answer(false)).then(ok, bad);
  return b;
}
async function rpc(name: string, args: Row = {}): Promise<Answer & { status: number }> {
  db.asked.push({ name, args });
  const v = db.rpc[name];
  if (db.fail.has(name) || v instanceof Error) return { data: null, error: v instanceof Error ? { code: "P0001", message: v.message } : broken, status: 500 };
  return { data: typeof v === "function" ? (v as (a: Row) => unknown)(args) : v ?? null, error: null, status: 200 };
}
const client = {
  from, rpc: (name: string, args?: Row) => { const p = rpc(name, args); return Object.assign(p, { maybeSingle: () => p, single: () => p }); },
  auth: { getUser: async () => ({ data: { user: { id: "me" } }, error: null }), getClaims: async () => ({ data: { claims: { sub: "me" } }, error: null }) },
  storage: { from: () => ({ createSignedUrl: async (path: string) => ({ data: { signedUrl: `https://files.test/${path}` }, error: null }) }) },
};
/** The modules a test replaces: `vi.mock("...", async () => (await import(".../paper")).mocks.intlServer)`. */
const catalog = () => (at.locale === "en" ? en : ar) as typeof ar;
const translator = (ns?: string) => createTranslator({ locale: at.locale, messages: catalog(), namespace: ns as never });
now.translator = translator;
now.locale = () => at.locale;
export const mocks = {
  supabase: { createServerClient: async () => client, createAnonClient: async () => client },
  intlServer: { getLocale: async () => at.locale, getTranslations: async (ns?: string) => translator(ns) },
  navigation: { useRouter: () => ({}), usePathname: () => "/", useSearchParams: () => new URLSearchParams(), notFound: () => { throw new Error("not found"); } },
  shell: { getShell: async () => at.shell },
};

/** The page's HTML, and what it threw while it was drawn (a failed read stops the page: the browser shows its error, never a paper). */
export async function draw(page: ReactNode | Promise<ReactNode>): Promise<{ html: string; errors: string[] }> {
  const errors: string[] = [];
  const stream = await renderToReadableStream(await page, { onError: (e) => { errors.push(e instanceof Error ? e.message : String(e)); } });
  await stream.allReady;
  return { html: (await new Response(stream).text()).replaceAll("<!-- -->", "").replace(/\s*\n\s*/g, " "), errors };
}
/** A route's page with its parameters. */
export const route = (Page: unknown, params: Row, query: Record<string, string> = {}) =>
  draw((Page as (p: unknown) => ReactNode)({ params: Promise.resolve(params), searchParams: Promise.resolve(query) }));

export const text = (h: string) => h.replace(/<style.*?<\/style>/g, "").replace(/<\/(?:p|div|h2)>|<\/bdi>(?=<bdi>)/g, " ").replace(/<[^>]+>/g, "").replaceAll("&amp;", "&").replaceAll("&quot;", '"').replaceAll("&#x27;", "'")
  .replaceAll("&lt;", "<").replaceAll("&gt;", ">").replace(/[\u2066-\u2069]/g, "").replaceAll("\u00a0", " ").replace(/\s+/g, " ").trim();
const all = (h: string, re: RegExp) => [...h.matchAll(re)].map((m) => m[1]);
const terms = (h: string, cls: string) => all(h, new RegExp(`<dl class="${cls}">(.*?)</dl>`, "g")).flatMap((dl) => [...dl.matchAll(/<dt>(.*?)<\/dt><dd[^>]*>(.*?)<\/dd>/g)].map((m) => [text(m[1]), text(m[2])] as [string, string]));
const letterhead = (h: string) => {
  const co = /<div class="mz-pd__co-text">(.*?)<\/div>/.exec(h)?.[1] ?? "";
  return all(co, /<p[^>]*>(.*?)<\/p>/g).flatMap((p) => (p.includes("mz-pd__parts") ? all(p, /<bdi>(.*?)<\/bdi>/g) : /<span/.test(p) ? all(p, /<span[^>]*>(.*?)<\/span>(?=<span|$)/g) : [p])).map(text);
};
/** The facing boxes of the head, in their order: [heading, "label: value", ...]; the label and the value are of one row of the page. */
const boxes = (h: string) => all(h, /<section class="mz-pd__box">(.*?)<\/section>/g).map((b) => [text(/mz-pd__box-title">(.*?)<\/p>/.exec(b)?.[1] ?? ""),
  ...[...b.matchAll(/<div class="mz-pd__rows-row"><dt>(.*?)<\/dt><dd[^>]*>(.*?)<\/dd><\/div>/g)].map((m) => `${text(m[1])}: ${text(m[2])}`)]);
export type Paper = ReturnType<typeof read>;
function read(h: string) {
  const tables = Object.fromEntries([...h.matchAll(/<table class="mz-pd-table" aria-label="([^"]*)">(.*?)<\/table>/g)].map((m) => [text(m[1]),
    [...m[2].matchAll(/<tr([^>]*)>(.*?)<\/tr>/g)].filter((r) => !r[1].includes("__close")).map((r) => [...r[2].matchAll(/<t([hd])[^>]*>(.*?)<\/t\1>/g)].map((c) => text(c[2])).join(" | "))]));
  return {
    company: letterhead(h), title: text(/mz-pd__title">(.*?)<\/(?:p|h1)>/.exec(h)?.[1] ?? ""), boxes: boxes(h),
    status: text(/<span class="mz-pd__status[^>]*>(.*?)<\/span>/.exec(h)?.[1] ?? "") || null, mark: text(/<div class="mz-pd__mark"[^>]*>(.*?)<\/div>/.exec(h)?.[1] ?? "") || null,
    notice: text(/<div class="mz-pd__notice">(.*?)<\/div>/.exec(h)?.[1] ?? "") || null,
    amount: text(/<span class="mz-pd-amount__value"[^>]*>(.*?)<\/span>/.exec(h)?.[1] ?? "") || null,
    facts: Object.fromEntries(terms(h, "mz-pd-facts")), tables, totals: Object.fromEntries(terms(h, "mz-pd__totals")),
    words: all(h, /<p class="mz-pd__words">(.*?)<\/p>/g).map(text).concat(all(h, /<span class="mz-pd-amount__words">(.*?)<\/span>/g).map(text)),
    notes: all(h, /<div class="mz-pd__note">(.*?)<\/div><\/div>/g).map(text), trail: all(h, /<li>(.*?)<\/li>/g).map(text), signs: all(h, /mz-pd__sign-line">(.*?)<\/p>/g).map(text),
  };
}
/** The one document on the page's paper. */
export function paperOf({ html, errors }: { html: string; errors: string[] }): Paper {
  if (errors.length > 0) throw new Error(`the page stopped: ${errors.join("; ")}`);
  const found = [...html.matchAll(/<article class="mz-pd .*?<\/article>/g)];
  if (found.length !== 1) throw new Error(`${found.length} documents on the paper`);
  return read(found[0][0]);
}
/** A printed report: its header, and the text of the page's own tables under it. */
export function reportOf({ html, errors }: { html: string; errors: string[] }) {
  if (errors.length > 0) throw new Error(`the page stopped: ${errors.join("; ")}`);
  const head = /<div class="mz-pd-report">.*$/.exec(html)?.[0] ?? "";
  return { company: letterhead(head), title: text(/mz-pd__title">(.*?)<\/h1>/.exec(head)?.[1] ?? ""), scope: Object.fromEntries(terms(head, "mz-pd-report__scope")), boxes: boxes(head),
    rows: [...html.matchAll(/<table class="mz-table[^>]*>(.*?)<\/table>/g)].map((m) => [...m[1].matchAll(/<tr[^>]*>(.*?)<\/tr>/g)].map((r) => [...r[1].matchAll(/<t([hd])[^>]*>(.*?)<\/t\1>/g)].map((c) => text(c[2])).join(" | "))) };
}
