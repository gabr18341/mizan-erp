#!/usr/bin/env node
// Builds the POS service worker (src/sw.ts) into a static file, public/serwist/sw.js (+ sw.js.map), AFTER `next build`,
// and fails the build if the result is not a complete, portable service worker. See docs/ops/service-worker.md.
//
// Why a file and not the old route (src/app/serwist/[path]/route.ts): with cacheComponents, Next 16 ignores the
// route's `dynamic = "force-static"`, so whether the route was prerendered depended on esbuild finishing inside the
// prerender window. When it did not, the route shipped as a function (ƒ) that ran Serwist at request time on Vercel,
// where next/dist/server/config.js, src/sw.ts and esbuild are absent: ERR_MODULE_NOT_FOUND, no service worker.
//
// Same output as the route: this calls the very createSerwistRoute of @serwist/turbopack with the same options (and globIgnores), so the
// precache manifest (every .next/static file of the build but the charts, url-hashed so revision null), the esbuild options (minified
// ESM, browserslist target, source map) and the runtime caching of src/sw.ts are unchanged.
//
// On Vercel the @vercel/next builder copies public/** into the build output after the build command exits (files the
// adapter already copied are kept), so a file written here, after `next build` but inside `pnpm build`, is served
// statically. `next start` serves public/ from disk, so CI's e2e (pnpm build && pnpm start) gets it too.
//
// Usage: node scripts/build-sw.mjs           generate + check (run after `next build`)
//        node scripts/build-sw.mjs --clean   remove a stale public/serwist (run before `next build`)
//        node scripts/build-sw.mjs --check   check the existing output only
import fs from 'node:fs';
import path from 'node:path';
import { pathToFileURL } from 'node:url';

export const OUT_DIR = 'public/serwist';
export const SW_FILES = ['sw.js', 'sw.js.map'];
const SW_SRC = 'src/sw.ts';
/** what @serwist/turbopack globs under <distDir>static (generateGlobPatterns) */
const PRECACHE_EXT = /\.(js|css|html|ico|apng|png|avif|jpg|jpeg|jfif|pjpeg|pjp|gif|svg|webp|json|webmanifest)$/;

/**
 * What only the chart file holds: Recharts names its classes `recharts-…`. The file is drawn on the owner's dashboard alone and is 132 KB
 * gzipped, so a till never downloads it: it is left out of the precache. Its name is a
 * hash that says nothing of what it holds and changes whenever its content does, so it is found by its content.
 */
const CHART_MARK = 'recharts-';

/** The scripts under .next/static that hold the charts (posix paths relative to it). There must be exactly one: see checkServiceWorker. */
export function chartFiles(staticDir) {
  return listFiles(staticDir).filter((f) => f.endsWith('.js') && fs.readFileSync(path.join(staticDir, f), 'utf8').includes(CHART_MARK));
}

/** Every `url` of the injected precache manifest (minified `url:"…"` or JSON `"url":"…"`). */
export function manifestUrls(swText) {
  return [...swText.matchAll(/(?:\burl|"url"):\s*"([^"]+)"/g)].map((m) => m[1]);
}

/** Relative paths of the files under dir (posix separators). */
export function listFiles(dir) {
  const out = [];
  const walk = (d) => {
    for (const e of fs.readdirSync(d, { withFileTypes: true })) {
      const p = path.join(d, e.name);
      if (e.isDirectory()) walk(p);
      else out.push(path.relative(dir, p).split(path.sep).join('/'));
    }
  };
  if (fs.existsSync(dir)) walk(dir);
  return out.sort();
}

/**
 * Pure core: the problems of a generated service worker, [] when it is fine.
 * `staticFiles` are the paths under .next/static, `charts` those of them left out of the precache (chartFiles); `cwd` is the project root (must not leak into the output).
 */
export function checkServiceWorker({ swText, mapText, staticFiles, charts, cwd }) {
  const problems = [];
  // none: the charts moved or changed their mark, and may be in every till's download again; several: they are split, or inside a file a page needs
  if (charts.length !== 1) problems.push(`expected one chart file (a script holding "${CHART_MARK}") to leave out of the precache, found ${charts.length}${charts.length ? `: ${charts.join(', ')}` : ''}`);
  if (!swText || swText.length < 1000) return [...problems, 'sw.js is missing or empty'];
  if (swText.includes('__SW_MANIFEST')) problems.push('the precache manifest was not injected (self.__SW_MANIFEST left in sw.js)');
  if (!swText.includes('addEventListeners')) problems.push('sw.js does not look like the Serwist worker of src/sw.ts');
  if (!/sourceMappingURL=sw\.js\.map\s*$/.test(swText)) problems.push('sw.js does not end with its sourceMappingURL=sw.js.map');

  const urls = manifestUrls(swText);
  const staticUrls = urls.filter((u) => u.startsWith('/_next/static/'));
  if (staticUrls.length === 0) problems.push('the precache manifest has no /_next/static/ entry');
  const expected = staticFiles.filter((f) => PRECACHE_EXT.test(f) && !charts.includes(f)).map((f) => `/_next/static/${f}`);
  const have = new Set(staticUrls);
  const missing = expected.filter((u) => !have.has(u));
  if (missing.length) problems.push(`${missing.length} build asset(s) missing from the precache manifest, e.g. ${missing.slice(0, 3).join(', ')}`);
  const known = new Set(expected);
  const chartUrls = charts.map((f) => `/_next/static/${f}`).filter((u) => have.has(u));
  if (chartUrls.length) problems.push(`the chart file is in the precache: ${chartUrls.join(', ')}`);
  const stale = staticUrls.filter((u) => !known.has(u) && !chartUrls.includes(u));
  if (stale.length) problems.push(`${stale.length} precache entr(y/ies) not in .next/static, e.g. ${stale.slice(0, 3).join(', ')}`);
  const odd = urls.filter((u) => !u.startsWith('/') || u.startsWith('//'));
  if (odd.length) problems.push(`precache URLs must be site-relative paths: ${odd.slice(0, 3).join(', ')}`);

  // Nothing of the build machine may leak into a file every till downloads.
  const leaks = [/localhost/i, /127\.0\.0\.1/, /file:\/\//, /\/vercel\/(path\d|build)\//];
  if (cwd && cwd.length > 1) leaks.push(new RegExp(cwd.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')));
  for (const re of leaks) if (re.test(swText)) problems.push(`sw.js contains ${re}`);

  if (mapText) {
    let map;
    try {
      map = JSON.parse(mapText);
    } catch {
      problems.push('sw.js.map is not JSON');
    }
    const abs = (map?.sources ?? []).filter((s) => path.isAbsolute(s) || /^[a-z]:[\\/]/i.test(s) || s.startsWith('file:'));
    if (abs.length) problems.push(`sw.js.map has absolute source paths: ${abs.slice(0, 3).join(', ')}`);
  } else problems.push('sw.js.map is missing');
  return problems;
}

/** The guard against the old failure: no app route may serve /serwist/* (it would run Serwist at request time). */
export function serwistRoutes(appPathRoutes) {
  return Object.entries(appPathRoutes ?? {})
    .filter(([, url]) => url === '/serwist' || url.startsWith('/serwist/'))
    .map(([appPath]) => appPath);
}

function readJson(file) {
  return fs.existsSync(file) ? JSON.parse(fs.readFileSync(file, 'utf8')) : null;
}

/** Runs @serwist/turbopack's own builder (the code the route ran) and returns { 'sw.js': text, 'sw.js.map': text }. */
async function generate(cwd) {
  // DEV in @serwist/turbopack is read when the module loads: never build a dev worker (no manifest, unminified).
  process.env.NODE_ENV = 'production';
  const { createSerwistRoute } = await import('@serwist/turbopack');
  const globIgnores = ['**/node_modules/**/*', ...chartFiles(path.join(cwd, '.next', 'static')).map((f) => `**/static/${f}`)];
  const route = createSerwistRoute({ cwd, swSrc: SW_SRC, useNativeEsbuild: true, additionalPrecacheEntries: [], globIgnores });
  const params = await route.generateStaticParams();
  const names = params.map((p) => p.path).sort();
  if (JSON.stringify(names) !== JSON.stringify([...SW_FILES].sort())) throw new Error(`unexpected Serwist outputs: ${names.join(', ')}`);
  const files = {};
  for (const name of names) {
    const res = await route.GET(new Request(`http://build.invalid/serwist/${name}`), { params: Promise.resolve({ path: name }) });
    if (!res.ok) throw new Error(`Serwist returned ${res.status} for ${name}`);
    files[name] = await res.text();
  }
  return files;
}

function check(cwd) {
  const outDir = path.join(cwd, OUT_DIR);
  const read = (n) => (fs.existsSync(path.join(outDir, n)) ? fs.readFileSync(path.join(outDir, n), 'utf8') : '');
  const problems = checkServiceWorker({
    swText: read('sw.js'),
    mapText: read('sw.js.map'),
    staticFiles: listFiles(path.join(cwd, '.next', 'static')),
    charts: chartFiles(path.join(cwd, '.next', 'static')),
    cwd,
  });
  const routes = serwistRoutes(readJson(path.join(cwd, '.next', 'app-path-routes-manifest.json')));
  if (routes.length) problems.push(`an app route serves /serwist/* (${routes.join(', ')}): the worker must be the static ${OUT_DIR}/sw.js`);
  return problems;
}

async function main(argv) {
  const cwd = process.cwd();
  const outDir = path.join(cwd, OUT_DIR);
  if (argv.includes('--clean')) {
    fs.rmSync(outDir, { recursive: true, force: true });
    return 0;
  }
  if (!argv.includes('--check')) {
    if (!fs.existsSync(path.join(cwd, '.next', 'BUILD_ID'))) {
      console.error('build-sw: no .next/BUILD_ID — run it after `next build`.');
      return 1;
    }
    fs.rmSync(outDir, { recursive: true, force: true });
    const files = await generate(cwd);
    fs.mkdirSync(outDir, { recursive: true });
    for (const [name, text] of Object.entries(files)) fs.writeFileSync(path.join(outDir, name), text);
  }
  const problems = check(cwd);
  if (problems.length) {
    console.error(`build-sw: the POS service worker is not shippable:\n${problems.map((p) => `  - ${p}`).join('\n')}`);
    return 1;
  }
  const sw = fs.readFileSync(path.join(outDir, 'sw.js'), 'utf8');
  console.log(`✓ (serwist) ${OUT_DIR}/sw.js: ${manifestUrls(sw).length} precache entries, ${(sw.length / 1024).toFixed(1)} KiB`);
  return 0;
}

if (process.argv[1] && import.meta.url === pathToFileURL(path.resolve(process.argv[1])).href) {
  main(process.argv.slice(2)).then(
    (code) => process.exit(code),
    (err) => {
      console.error('build-sw: failed to build the POS service worker:', err);
      process.exit(1);
    },
  );
}
