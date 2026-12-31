import { createClient } from "@supabase/supabase-js";

type Row = Record<string, unknown>;
type Tables = Record<string, Row[]>;

/** `a,b(c,d),"x,y"` split on its own commas. */
function split(list: string): string[] {
  const out: string[] = [];
  let depth = 0, quoted = false, cur = "";
  for (let i = 0; i < list.length; i++) {
    const c = list[i];
    if (c === "\\" && quoted) { cur += c + list[++i]; continue; }
    if (c === '"') quoted = !quoted;
    else if (!quoted && (c === "(" || c === "{" || c === "[")) depth++;
    else if (!quoted && (c === ")" || c === "}" || c === "]")) depth--;
    if (c === "," && depth === 0 && !quoted) { out.push(cur); cur = ""; } else cur += c;
  }
  return cur ? [...out, cur] : out;
}
const bare = (v: string) => (v.startsWith('"') ? v.slice(1, -1).replace(/\\(.)/g, "$1") : v);

/** One PostgREST condition (`eq.x`, `in.(a,b)`, `cs.{a}`, `not.is.null`) on a value. An operator it does not know throws: never a silent pass. */
function holds(value: unknown, cond: string): boolean {
  if (cond.startsWith("not.")) return !holds(value, cond.slice(4));
  const op = cond.slice(0, cond.indexOf(".")), arg = cond.slice(cond.indexOf(".") + 1);
  const s = value === null || value === undefined ? null : String(value);
  if (op === "is") return arg === "null" ? s === null : s === arg;
  if (op === "cs") {
    if (value === null || value === undefined) return false;
    const want = bare(arg);
    if (want.startsWith("{")) return split(want.slice(1, -1)).every((w) => (value as unknown[]).includes(bare(w)));
    return (JSON.parse(want) as Row[]).every((w) => (value as Row[]).some((v) => Object.entries(w).every(([k, x]) => v[k] === x)));
  }
  if (s === null) return false;
  if (op === "eq") return s === bare(arg);
  if (op === "neq") return s !== bare(arg);
  if (op === "lt") return s < bare(arg);
  if (op === "in") return split(arg.slice(1, -1)).map(bare).includes(s);
  if (op === "ilike") return s.toLowerCase().includes(bare(arg).replace(/[*%]/g, "").toLowerCase());
  throw new Error(`the double does not know ${cond}`);
}

/**
 * The real supabase client over a small PostgREST of the test's own rows: the URL the client really builds is what decides the rows, so a
 * condition written after a limit, a wrong `or` or a dropped parent shows. `urls` = every request, in order; an RPC is `rpc/<name> <its body>` and
 * answers what `rpcs` gives. An embedded table is a key of
 * the row holding its rows (or its one row); `alias:table(…)` reads the key `table`.
 */
export function restDouble(tables: Tables, rpcs?: (name: string) => unknown) {
  const urls: string[] = [];
  const fetch = async (input: RequestInfo | URL, init?: RequestInit) => {
    const url = new URL(String(input));
    if (url.pathname.includes("/rpc/")) {
      const name = url.pathname.split("/").pop()!;
      urls.push(`rpc/${name} ${String(init?.body ?? "")}`);
      return new Response(JSON.stringify(rpcs?.(name) ?? null), { status: 200, headers: { "content-type": "application/json" } });
    }
    urls.push(decodeURIComponent(url.pathname.split("/").pop() + url.search));
    const embeds = new Map([...(url.searchParams.get("select") ?? "").matchAll(/(?:(\w+):)?(\w+)(!inner)?\(/g)].map((m) => [m[1] ?? m[2], { table: m[2], inner: !!m[3] }]));
    const embedded = (row: Row, name: string): Row[] => {
      const v = row[embeds.get(name)!.table];
      return (Array.isArray(v) ? v : v ? [v] : []) as Row[];
    };
    const kept = (row: Row, name: string) => embedded(row, name).filter((r) => [...url.searchParams].every(([k, c]) => !k.startsWith(`${name}.`) || k.endsWith(".limit") || holds(r[k.slice(name.length + 1)], c)));
    const test = (row: Row, key: string, cond: string): boolean => (embeds.has(key) ? holds(kept(row, key).length ? "row" : null, cond) : holds(row[key], cond));
    const any = (row: Row, list: string): boolean => split(list.slice(1, -1)).some((p) => (p.startsWith("and(")
      ? split(p.slice(4, -1)).every((q) => test(row, q.slice(0, q.indexOf(".")), q.slice(q.indexOf(".") + 1)))
      : test(row, p.slice(0, p.indexOf(".")), p.slice(p.indexOf(".") + 1))));
    let rows = (tables[url.pathname.split("/").pop()!] ?? []).filter((row) => [...url.searchParams].every(([k, c]) =>
      ["select", "order", "limit", "offset"].includes(k) || k.includes(".") || (k === "or" ? any(row, c) : test(row, k, c))) && [...embeds].every(([name, e]) => !e.inner || kept(row, name).length > 0));
    for (const o of (url.searchParams.get("order") ?? "").split(",").filter(Boolean).reverse()) {
      const [col, dir] = o.split(".");
      rows = rows.map((r, i) => ({ r, i })).sort((a, b) => (String(a.r[col]) < String(b.r[col]) ? -1 : String(a.r[col]) > String(b.r[col]) ? 1 : 0) * (dir === "desc" ? -1 : 1) || a.i - b.i).map((x) => x.r);
    }
    const from = Number(url.searchParams.get("offset") ?? 0);
    const total = rows.length;
    rows = rows.slice(from, from + Math.min(Number(url.searchParams.get("limit") ?? 1000), 1000)); // max_rows
    const counted = new Headers(init?.headers).get("prefer")?.includes("count=exact");
    return new Response(JSON.stringify(rows), { status: 200, headers: { "content-type": "application/json", ...(counted && { "content-range": `${from}-${from + rows.length - 1}/${total}` }) } });
  };
  return { urls, client: createClient("http://x.test", "k", { auth: { persistSession: false, autoRefreshToken: false }, global: { fetch: fetch as typeof globalThis.fetch } }) };
}
