// T005 Task 13: the performance gate on a year of data (supabase/perf/seed_large.sql + supabase/perf/explain_checks.sql).
//
//   PERF_DB_URL=postgresql://supabase_admin@127.0.0.1:54329/mizan_perf pnpm tsx scripts/perf-check.ts [--json out.json] [--plans dir] [--only a,b]
//
// LOCAL ONLY: the URL must point at localhost / 127.0.0.1 / ::1 (the seed writes straight into tables; never a remote project).
// The role must be a superuser (local `supabase_admin`): `LOAD 'auto_explain'` needs it, and auto_explain is what shows the plans of the
// statements INSIDE the functions a check calls (log_nested_statements, log_level notice: the plans come back as notices). Each check then
// runs as `authenticated` with the user's JWT claims, like PostgREST, in a transaction that is rolled back.
//
// Fails (exit 1) on any of (the brief, and fix round 1, I3):
//   * a Seq Scan on a big table (BIG_TABLES) in any plan of a check;
//   * a read of a big table that is not bound to the caller's company: a scan node whose conditions (Index Cond, Recheck Cond, Filter,
//     the Bitmap Index Scans under it) never name company_id, unless it is a lookup by a unique index with an Index Cond (a row by its
//     id); or a scan node that reads (rows kept + rows removed by its filter, per loop) more rows than the caller company holds in that
//     table. The seed holds a small SECOND company, so a read across companies shows up here, not only in the time;
//   * a check over its budget (median of 3 timed runs after a warm-up; budget_ms in explain_checks.sql: report 3 s, payroll 5 s; with `calls=9` nine
//     calls in the one session, and the slower of the first three and the last three).
// The fixture is ONE company (it owns ~all the rows of the big tables), so for a whole-year report the planner rightly reads a table whole:
// a plain EXPLAIN cannot tell "no index can serve this statement" (the missing index the brief is after: in production, with many
// companies, that statement reads every company's rows) from "the company's rows are the whole table here". So the timed runs use the
// planner's own choices, and the plan pass runs with enable_seqscan = off: the planner then takes an index wherever one applies, and a Seq
// Scan left on a big table is a statement that NO index can serve. That is the gate. A second plan pass keeps the planner's own choices and
// applies only the "no company_id at all" rule (a hashed subplan over a whole table, the planner's pick on a year of data, appears only there).
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";

export type Check = { name: string; as: string; budgetMs: number; kind: string; sql: string; /** how often it is called in the one session (4 when absent) */ calls?: number };
export type SeqScan = { relation: string; rows: number | null; query?: string; why?: "seq_scan" | "no_company" | "beyond_company"; pass?: "index" | "natural" };
export type Result = { name: string; as: string; kind: string; budgetMs: number; ms: number; runs: number[]; seqScans: SeqScan[]; plans: number; ok: boolean };

/** The large tables a plan must never read whole. `log` is audit.log (auto_explain names the relation without its schema). */
export const BIG_TABLES = new Set(["journal_lines", "stock_moves", "sales_invoices", "purchase_invoices", "log",
  "stock_move_costs", "sales_invoice_lines", "purchase_invoice_lines", "document_payments",
  "sales_line_reservations", "stock_reservation_moves", "delivery_notes", "delivery_note_lines", "receipt_notes", "receipt_note_lines", "purchase_line_receipts"]);

const SCANS = new Set(["Seq Scan", "Index Scan", "Index Only Scan", "Bitmap Heap Scan"]);

/** The conditions a scan node applies, with those of the Bitmap Index Scans under a Bitmap Heap Scan. */
function conditionsOf(n: Record<string, unknown>): string {
  const own = ["Index Cond", "Recheck Cond", "Filter"].map((k) => (typeof n[k] === "string" ? (n[k] as string) : "")).join(" ");
  const below = n["Node Type"] === "Bitmap Heap Scan" && Array.isArray(n.Plans) ? (n.Plans as Record<string, unknown>[]).map(conditionsOf).join(" ") : "";
  return `${own} ${below}`;
}

/**
 * Reads of a big table that are not bound to the caller's company (I3 b): a scan whose conditions never name company_id (a lookup through a
 * unique index with an Index Cond is a row by its id and is allowed), or one that reads more rows per loop than `companyRows[table]`.
 */
export function findTenantLeaks(plan: unknown, companyRows: Record<string, number>, uniqueIndexes: Set<string>, tables: Set<string> = BIG_TABLES): SeqScan[] {
  const found: SeqScan[] = [];
  const walk = (n: unknown) => {
    if (Array.isArray(n)) return n.forEach(walk);
    if (!n || typeof n !== "object") return;
    const o = n as Record<string, unknown>;
    const rel = o["Relation Name"];
    if (typeof o["Node Type"] === "string" && SCANS.has(o["Node Type"]) && typeof rel === "string" && tables.has(rel)) {
      const conds = conditionsOf(o);
      const byUniqueKey = typeof o["Index Name"] === "string" && uniqueIndexes.has(o["Index Name"]) && typeof o["Index Cond"] === "string";
      const num = (k: string) => (typeof o[k] === "number" ? (o[k] as number) : 0);
      const read = num("Actual Rows") + num("Rows Removed by Filter") + num("Rows Removed by Index Recheck");
      if (!/\bcompany_id\b/.test(conds) && !byUniqueKey) found.push({ relation: rel, rows: read, why: "no_company" });
      else if (rel in companyRows && read > companyRows[rel]) found.push({ relation: rel, rows: read, why: "beyond_company" });
    }
    for (const v of Object.values(o)) if (v && typeof v === "object") walk(v);
  };
  walk(plan);
  return found;
}

const HEADER = /^--\s*@check\s+(.+)$/;

/** explain_checks.sql -> checks: a header `-- @check name | as=user | budget_ms=n | kind=k [| calls=n]`, then one statement up to the next header. */
export function parseChecks(text: string): Check[] {
  const out: Check[] = [];
  let cur: Omit<Check, "sql"> | null = null;
  let body: string[] = [];
  const flush = () => {
    if (!cur) return;
    const sql = body.filter((l) => !/^\s*--/.test(l)).join("\n").trim().replace(/;\s*$/, "");
    if (!sql) throw new Error(`check ${cur.name}: no statement`);
    if (sql.includes(";")) throw new Error(`check ${cur.name}: one statement only`);
    out.push({ ...cur, sql });
  };
  for (const line of text.split("\n")) {
    const m = HEADER.exec(line.trim());
    if (!m) {
      if (cur) body.push(line);
      continue;
    }
    flush();
    const [name, ...opts] = m[1].split("|").map((s) => s.trim());
    const kv = Object.fromEntries(opts.map((o) => o.split("=").map((s) => s.trim())));
    const budgetMs = Number(kv.budget_ms);
    const calls = kv.calls === undefined ? undefined : Number(kv.calls);
    if (calls !== undefined && !(Number.isInteger(calls) && calls > 6)) throw new Error(`bad check header: ${line}`); // the sixth call is where a plan is first reused
    if (!/^[a-z0-9_]+$/.test(name) || !kv.as || !Number.isFinite(budgetMs) || budgetMs <= 0 || !kv.kind) {
      throw new Error(`bad check header: ${line}`);
    }
    if (out.some((c) => c.name === name)) throw new Error(`duplicate check ${name}`);
    cur = { name, as: kv.as, budgetMs, kind: kv.kind, ...(calls ? { calls } : {}) };
    body = [];
  }
  flush();
  return out;
}

/** Every Seq Scan on a big table in an EXPLAIN (FORMAT JSON) plan tree (auto_explain's "Plan" object or EXPLAIN's [{"Plan": ...}]). */
export function findSeqScans(plan: unknown, tables: Set<string> = BIG_TABLES): SeqScan[] {
  const found: SeqScan[] = [];
  const walk = (n: unknown) => {
    if (Array.isArray(n)) return n.forEach(walk);
    if (!n || typeof n !== "object") return;
    const o = n as Record<string, unknown>;
    if (o["Node Type"] === "Seq Scan" && typeof o["Relation Name"] === "string" && tables.has(o["Relation Name"])) {
      const rows = o["Actual Rows"] ?? o["Plan Rows"];
      found.push({ relation: o["Relation Name"], rows: typeof rows === "number" ? rows : null, why: "seq_scan" });
    }
    for (const v of Object.values(o)) if (v && typeof v === "object") walk(v);
  };
  walk(plan);
  return found;
}

/** The JSON plan of an auto_explain notice ("duration: … ms  plan:\n{…}"), or null for any other notice. */
export function planOfNotice(message: string): unknown | null {
  const i = message.indexOf("plan:");
  if (!message.startsWith("duration:") || i < 0) return null;
  try {
    return JSON.parse(message.slice(i + "plan:".length).trim());
  } catch {
    return null;
  }
}

/** The first three runs or the last three, whichever is slower: PL/pgSQL keeps a plan from a session's sixth call on, and it may be a bad one. */
export const slower = (runs: number[]): number => Math.max(median(runs.slice(0, 3)), median(runs.slice(-3)));

export function median(xs: number[]): number {
  const s = [...xs].sort((a, b) => a - b);
  return s.length % 2 ? s[(s.length - 1) / 2] : (s[s.length / 2 - 1] + s[s.length / 2]) / 2;
}

/** The URL must be a local database: the seed and the checks never run against a remote project. */
export function assertLocalUrl(url: string): void {
  const host = new URL(url).hostname.replace(/^\[|\]$/g, "");
  if (!["localhost", "127.0.0.1", "::1"].includes(host)) throw new Error(`perf-check runs on a local database only (got host ${host})`);
}

export function verdict(r: Omit<Result, "ok">): boolean {
  return r.seqScans.length === 0 && r.ms <= r.budgetMs;
}

type Client = import("pg").Client;

/** One run of a check in a rolled-back transaction. With `onPlan`, auto_explain is on and every plan (nested ones included) is handed over. */
async function runOnce(client: Client, c: Check, user: string, onPlan?: (plan: unknown) => void, noSeqScan = true): Promise<number> {
  const onNotice = (n: { message?: string }) => {
    const p = onPlan && n.message ? planOfNotice(n.message) : null;
    if (p) onPlan!(p);
  };
  client.on("notice", onNotice);
  try {
    await client.query("begin");
    if (onPlan) {
      await client.query(
        "set local auto_explain.log_min_duration = 0; set local auto_explain.log_nested_statements = on; set local auto_explain.log_analyze = on;" +
          " set local auto_explain.log_timing = off; set local auto_explain.log_format = 'json'; set local auto_explain.log_level = 'notice';" +
          // the index pass asks for an index wherever one can serve (see the header): a Seq Scan left in it is a statement no index serves
          (noSeqScan ? " set local enable_seqscan = off;" : ""),
      );
    }
    await client.query("select set_config('request.jwt.claims', $1, true)", [JSON.stringify({ sub: user, role: "authenticated" })]);
    await client.query("set local role authenticated");
    const t0 = performance.now();
    await client.query(c.sql);
    return performance.now() - t0;
  } finally {
    await client.query("rollback").catch(() => undefined);
    client.off("notice", onNotice);
  }
}

export async function main(argv: string[]): Promise<number> {
  const opt = (k: string) => {
    const i = argv.indexOf(k);
    return i >= 0 ? argv[i + 1] : undefined;
  };
  const url = process.env.PERF_DB_URL ?? "postgresql://supabase_admin@127.0.0.1:54329/mizan_perf";
  assertLocalUrl(url);
  const here = path.dirname(fileURLToPath(import.meta.url));
  let checks = parseChecks(fs.readFileSync(path.join(here, "..", "supabase", "perf", "explain_checks.sql"), "utf8"));
  const only = opt("--only")?.split(",");
  if (only) checks = checks.filter((c) => only.includes(c.name));
  const { Client } = await import("pg");
  const client = new Client({ connectionString: url });
  await client.connect();
  const results: Result[] = [];
  try {
    await client.query("load 'auto_explain'");
    const users = new Map<string, string>((await client.query("select k, v::text from perf.k")).rows.map((r) => [r.k, r.v]));
    // what the caller company holds in each big table (all checks run as members of perf.k('company')), and the unique indexes on them
    const companyRows: Record<string, number> = {};
    for (const t of BIG_TABLES) {
      const q = `select count(*)::bigint as n from ${t === "log" ? "audit.log" : `public.${t}`} where company_id = perf.k('company')`;
      companyRows[t] = Number((await client.query(q)).rows[0].n);
    }
    const uniqueIndexes = new Set<string>((await client.query(
      "select i.indexrelid::regclass::text as name from pg_index i join pg_class c on c.oid = i.indrelid join pg_namespace s on s.oid = c.relnamespace" +
        " where i.indisunique and s.nspname in ('public', 'audit') and c.relname = any ($1)", [[...BIG_TABLES]],
    )).rows.map((r) => String(r.name).replace(/^(public|audit)\./, "")));
    const plansDir = opt("--plans");
    if (plansDir) fs.mkdirSync(plansDir, { recursive: true });
    for (const c of checks) {
      const user = users.get(c.as);
      if (!user) throw new Error(`check ${c.name}: no user ${c.as} in perf.k`);
      await runOnce(client, c, user);
      const runs: number[] = [];
      for (let i = 1; i < (c.calls ?? 4); i++) runs.push(await runOnce(client, c, user));
      const ms = slower(runs);
      // the plans: counted and searched as they arrive (a loop inside a function can log thousands); written one per line with --plans
      const seqScans: SeqScan[] = [];
      let plans = 0;
      const fd = plansDir ? fs.openSync(path.join(plansDir, `${c.name}.ndjson`), "w") : null;
      // two plan passes, each in a session of its own (PL/pgSQL keeps the plans it made in the timed runs for the life of a session):
      //   1. enable_seqscan off: a Seq Scan left on a big table, or a read not bound to the company;
      //   2. the planner's own choices: a read with no company_id condition at all (a hashed subplan over a whole table shows up only here).
      for (const noSeqScan of [true, false]) {
        const planClient = new Client({ connectionString: url });
        await planClient.connect();
        try {
          await planClient.query("load 'auto_explain'");
          await runOnce(planClient, c, user, (p) => {
            plans += 1;
            const q = (p as { "Query Text"?: string })["Query Text"]?.replace(/\s+/g, " ").slice(0, 160);
            // the natural pass keeps only "no company_id at all": there a whole-table Seq Scan filtered by company is the planner's right
            // choice for a company that owns ~all the rows (it is judged in the index pass)
            const leaks = findTenantLeaks(p, companyRows, uniqueIndexes).filter((x) => noSeqScan || x.why === "no_company");
            const found = [...(noSeqScan ? findSeqScans(p) : []), ...leaks];
            seqScans.push(...found.map((x): SeqScan => ({ ...x, query: q, pass: noSeqScan ? "index" : "natural" })));
            if (fd !== null) fs.writeSync(fd, `${JSON.stringify({ pass: noSeqScan ? "index" : "natural", plan: p })}\n`);
          }, noSeqScan);
        } finally {
          await planClient.end();
        }
      }
      if (fd !== null) fs.closeSync(fd);
      const r = { name: c.name, as: c.as, kind: c.kind, budgetMs: c.budgetMs, ms: Math.round(ms * 10) / 10, runs, seqScans, plans };
      results.push({ ...r, ok: verdict(r) });
      const last = results[results.length - 1];
      const scans = [...new Set(seqScans.map((s) => `${s.pass}/${s.why}:${s.relation}(${s.rows ?? "?"})`))].join(" ");
      console.log(`${last.ok ? "ok  " : "FAIL"} ${c.name.padEnd(40)} ${String(last.ms).padStart(9)} ms / ${c.budgetMs} ms  ${scans ? `plan: ${scans}` : ""}`);
    }
  } finally {
    await client.end();
  }
  const out = opt("--json");
  if (out) fs.writeFileSync(out, JSON.stringify(results, null, 1));
  const failed = results.filter((r) => !r.ok);
  console.log(`\n${results.length - failed.length}/${results.length} checks pass`);
  return failed.length ? 1 : 0;
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  main(process.argv.slice(2)).then(
    (code) => process.exit(code),
    (e) => {
      console.error(e instanceof Error ? e.message : e);
      process.exit(1);
    },
  );
}
