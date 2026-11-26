// RPC signature guard (TRD 06 §4 `rpc-signatures`, Global Constraints: "no signature change after merge; breaking
// change = _v2"). Compares the public-schema functions of a database with the committed snapshot
// scripts/rpc-signatures.json.
//
//   pnpm tsx scripts/check-rpc-signatures.ts                       DATABASE_URL -> pg_proc
//   pnpm tsx scripts/check-rpc-signatures.ts --from-json rows.json rows already read (tests, no database)
//   options: --snapshot <file>  snapshot to compare with / extend (default scripts/rpc-signatures.json)
//            --base <file>      also require that <file> (the snapshot on the base branch) was only extended
//
// Exit 1: an existing signature changed (identity args, result type, security definer) or disappeared.
// New function: appended to the snapshot and printed (commit the snapshot with it).
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";

export type RpcRow = {
  name: string;
  /** pg_get_function_identity_arguments, e.g. "p_company_id uuid, p_branch jsonb" */
  args: string;
  /** pg_get_function_result, e.g. "jsonb" */
  returns: string;
  security_definer: boolean;
};

export type Diff = {
  changed: { key: string; before: RpcRow; after: RpcRow }[];
  removed: RpcRow[];
  added: RpcRow[];
};

/** Rows of public functions that belong to us: no extension members, no event triggers. */
export const PUBLIC_FUNCTIONS_SQL = `
select p.proname::text                          as name,
       pg_get_function_identity_arguments(p.oid) as args,
       pg_get_function_result(p.oid)             as returns,
       p.prosecdef                               as security_definer
from pg_proc p
join pg_namespace n on n.oid = p.pronamespace
where n.nspname = 'public'
  and p.prokind in ('f', 'p')
  and p.prorettype <> 'event_trigger'::regtype
  and not exists (
    select 1 from pg_depend d
    where d.classid = 'pg_proc'::regclass and d.objid = p.oid and d.deptype = 'e'
  )
order by p.proname, pg_get_function_identity_arguments(p.oid)`;

const keyOf = (r: RpcRow) => `${r.name}(${r.args})`;
const byKey = (a: RpcRow, b: RpcRow) => (keyOf(a) < keyOf(b) ? -1 : keyOf(a) > keyOf(b) ? 1 : 0);

export function normalizeRows(raw: unknown): RpcRow[] {
  if (!Array.isArray(raw)) throw new Error("expected a JSON array of function rows");
  return raw
    .map((r, i) => {
      const o = r as Record<string, unknown>;
      if (typeof o?.name !== "string" || typeof o.args !== "string" || typeof o.returns !== "string" || typeof o.security_definer !== "boolean") {
        throw new Error(`row ${i} must have name, args, returns (strings) and security_definer (boolean)`);
      }
      return { name: o.name, args: o.args, returns: o.returns, security_definer: o.security_definer };
    })
    .sort(byKey);
}

/**
 * `before` is the snapshot, `after` the live (or newer) set.
 * A function whose identity args changed has a new key: it shows up as `changed` (not as removed + added)
 * when no function of that name keeps the old args, so the report names the real problem.
 */
export function diffSignatures(before: RpcRow[], after: RpcRow[]): Diff {
  const afterMap = new Map(after.map((r) => [keyOf(r), r]));
  const beforeMap = new Map(before.map((r) => [keyOf(r), r]));
  const changed: Diff["changed"] = [];
  const removed: RpcRow[] = [];
  const consumedNew = new Set<string>();

  for (const b of before) {
    const a = afterMap.get(keyOf(b));
    if (a) {
      if (a.returns !== b.returns || a.security_definer !== b.security_definer) changed.push({ key: keyOf(b), before: b, after: a });
      continue;
    }
    // Same name, different args: report as a changed signature if the new key is not a snapshot entry itself.
    const renamedArgs = after.find((a) => a.name === b.name && !beforeMap.has(keyOf(a)) && !consumedNew.has(keyOf(a)));
    if (renamedArgs) {
      consumedNew.add(keyOf(renamedArgs));
      changed.push({ key: keyOf(b), before: b, after: renamedArgs });
    } else {
      removed.push(b);
    }
  }
  const added = after.filter((a) => !beforeMap.has(keyOf(a)) && !consumedNew.has(keyOf(a)));
  return { changed, removed, added };
}

const fmt = (r: RpcRow) => `${r.name}(${r.args}) returns ${r.returns}${r.security_definer ? " security definer" : ""}`;

export function formatDiff(d: Diff): string[] {
  return [
    ...d.changed.map((c) => `CHANGED  ${fmt(c.before)}\n      ->  ${fmt(c.after)}`),
    ...d.removed.map((r) => `REMOVED  ${fmt(r)}`),
  ];
}

export type CheckResult = { exitCode: 0 | 1; snapshot: RpcRow[]; lines: string[]; added: RpcRow[] };

/** Pure core: decides the exit code and the snapshot to write. `base` is optional (snapshot of the base branch). */
export function check(snapshot: RpcRow[], live: RpcRow[], base?: RpcRow[]): CheckResult {
  const lines: string[] = [];
  let failed = false;

  if (base) {
    const guard = diffSignatures(base, snapshot);
    const bad = formatDiff(guard);
    if (bad.length) {
      failed = true;
      lines.push("The snapshot itself rewrites signatures that exist on the base branch (it may only grow):", ...bad);
    }
  }

  const d = diffSignatures(snapshot, live);
  const bad = formatDiff(d);
  if (bad.length) {
    failed = true;
    lines.push("Signature drift against scripts/rpc-signatures.json (breaking changes need a _v2 function):", ...bad);
  }
  if (failed) return { exitCode: 1, snapshot, lines, added: [] };

  for (const a of d.added) lines.push(`NEW      ${fmt(a)}  (added to the snapshot)`);
  return { exitCode: 0, snapshot: [...snapshot, ...d.added].sort(byKey), lines, added: d.added };
}

function readJson(file: string): unknown {
  return JSON.parse(fs.readFileSync(file, "utf8"));
}

async function readLiveRows(): Promise<RpcRow[]> {
  const url = process.env.DATABASE_URL;
  if (!url) throw new Error("DATABASE_URL is not set (or pass --from-json <file>)");
  const { Client } = await import("pg");
  const client = new Client({ connectionString: url });
  await client.connect();
  try {
    const res = await client.query(PUBLIC_FUNCTIONS_SQL);
    return normalizeRows(res.rows);
  } finally {
    await client.end();
  }
}

export async function main(argv: string[]): Promise<number> {
  const opts: Record<string, string> = {};
  for (let i = 0; i < argv.length; i += 2) {
    const k = argv[i];
    if (!["--from-json", "--snapshot", "--base"].includes(k) || argv[i + 1] === undefined) {
      console.error("usage: check-rpc-signatures.ts [--from-json <rows.json>] [--snapshot <file>] [--base <file>]");
      return 2;
    }
    opts[k.slice(2)] = argv[i + 1];
  }
  const here = path.dirname(fileURLToPath(import.meta.url));
  const snapshotFile = path.resolve(opts.snapshot ?? path.join(here, "rpc-signatures.json"));
  const snapshot = fs.existsSync(snapshotFile) ? normalizeRows(readJson(snapshotFile)) : [];
  const live = opts["from-json"] ? normalizeRows(readJson(opts["from-json"])) : await readLiveRows();
  const base = opts.base ? normalizeRows(readJson(opts.base)) : undefined;

  const r = check(snapshot, live, base);
  for (const l of r.lines) console.log(l);
  if (r.exitCode === 1) {
    console.error("rpc-signatures: FAILED");
    return 1;
  }
  if (r.added.length) fs.writeFileSync(snapshotFile, JSON.stringify(r.snapshot, null, 2) + "\n");
  console.log(`rpc-signatures: OK (${live.length} functions, ${r.added.length} new)`);
  return 0;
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
