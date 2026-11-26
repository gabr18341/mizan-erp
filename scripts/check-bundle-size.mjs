#!/usr/bin/env node
// Bundle budget (TRD 06 §4 `bundle-size`): merchant pages must stay under 200 KB of gzipped first-load JS.
// Source: Next 16's .next/diagnostics/route-bundle-stats.json (route -> first-load chunk paths), each chunk gzipped
// here. The nomodule polyfill chunk is not part of first load, so it is not counted.
// "Merchant pages" = routes whose app path lives in the (app) route group, i.e. /[companyId]/**. Auth, onboarding,
// invite, admin, design previews and the root redirect are not merchant pages.
// Usage: node scripts/check-bundle-size.mjs [--dir <project root>] [--budget-kb <n>]   (1 KB = 1000 bytes)
// Node built-ins only.
import fs from 'node:fs';
import path from 'node:path';
import zlib from 'node:zlib';
import { fileURLToPath, pathToFileURL } from 'node:url';

export const DEFAULT_BUDGET_BYTES = 200_000;
export const MERCHANT_GROUP = '(app)';

/** URL routes that belong to the merchant (app) group, from app-path-routes-manifest.json. */
export function merchantRoutes(appPathRoutes, group = MERCHANT_GROUP) {
  const out = new Set();
  for (const [appPath, url] of Object.entries(appPathRoutes)) {
    if (appPath.startsWith(`/${group}/`)) out.add(url);
  }
  return out;
}

/**
 * Pure core. `stats` is route-bundle-stats.json; `gzipSize(chunkPath)` returns the gzipped bytes of one chunk.
 * Returns every route with its first-load gzip size, flags the merchant ones and those over budget.
 */
export function evaluate({ stats, appPathRoutes, gzipSize, budgetBytes = DEFAULT_BUDGET_BYTES }) {
  const merchant = merchantRoutes(appPathRoutes);
  const cache = new Map();
  const size = (p) => {
    if (!cache.has(p)) cache.set(p, gzipSize(p));
    return cache.get(p);
  };
  const routes = stats
    .map((r) => ({
      route: r.route,
      merchant: merchant.has(r.route),
      chunks: new Set(r.firstLoadChunkPaths).size,
      gzipBytes: [...new Set(r.firstLoadChunkPaths)].reduce((sum, p) => sum + size(p), 0),
    }))
    .sort((a, b) => b.gzipBytes - a.gzipBytes);
  const merchantList = routes.filter((r) => r.merchant);
  const over = merchantList.filter((r) => r.gzipBytes > budgetBytes);
  const problems = [];
  if (merchantList.length === 0) problems.push('no merchant routes found in the build output (is the (app) group still there?)');
  return { routes, merchant: merchantList, over, budgetBytes, ok: over.length === 0 && problems.length === 0, problems };
}

const kb = (n) => (n / 1000).toFixed(1);

export function report(r) {
  const lines = [`Gzipped first-load JS per route (budget for merchant pages: ${kb(r.budgetBytes)} KB)`];
  for (const x of r.routes) {
    const flag = x.merchant ? (x.gzipBytes > r.budgetBytes ? 'OVER ' : 'merchant') : '        ';
    lines.push(`  ${kb(x.gzipBytes).padStart(7)} KB  ${flag.padEnd(8)}  ${x.route}`);
  }
  for (const p of r.problems) lines.push(`ERROR: ${p}`);
  for (const x of r.over) lines.push(`ERROR: ${x.route} is ${kb(x.gzipBytes)} KB, over the ${kb(r.budgetBytes)} KB budget`);
  return lines.join('\n');
}

export function checkDir(root, budgetBytes = DEFAULT_BUDGET_BYTES) {
  const next = path.join(root, '.next');
  const statsFile = path.join(next, 'diagnostics', 'route-bundle-stats.json');
  const routesFile = path.join(next, 'app-path-routes-manifest.json');
  for (const f of [statsFile, routesFile]) {
    if (!fs.existsSync(f)) throw new Error(`${path.relative(root, f)} not found: run \`pnpm build\` first`);
  }
  const stats = JSON.parse(fs.readFileSync(statsFile, 'utf8'));
  const appPathRoutes = JSON.parse(fs.readFileSync(routesFile, 'utf8'));
  const gzipSize = (p) => zlib.gzipSync(fs.readFileSync(path.join(root, p))).length;
  return evaluate({ stats, appPathRoutes, gzipSize, budgetBytes });
}

function main(argv) {
  const opts = {};
  for (let i = 0; i < argv.length; i += 2) {
    if (!['--dir', '--budget-kb'].includes(argv[i]) || argv[i + 1] === undefined) {
      throw new Error('usage: check-bundle-size.mjs [--dir <project root>] [--budget-kb <n>]');
    }
    opts[argv[i].slice(2)] = argv[i + 1];
  }
  const root = path.resolve(opts.dir ?? path.join(path.dirname(fileURLToPath(import.meta.url)), '..'));
  const budget = opts['budget-kb'] ? Number(opts['budget-kb']) * 1000 : DEFAULT_BUDGET_BYTES;
  if (!Number.isFinite(budget) || budget <= 0) throw new Error('--budget-kb must be a positive number');
  const r = checkDir(root, budget);
  console.log(report(r));
  process.exit(r.ok ? 0 : 1);
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  try { main(process.argv.slice(2)); } catch (e) { console.error(e.message); process.exit(1); }
}
