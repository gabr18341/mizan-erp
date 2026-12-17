import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { checkServiceWorker, listFiles, manifestUrls, serwistRoutes, OUT_DIR } from '../build-sw.mjs';

const root = path.resolve(import.meta.dirname, '..', '..');
const body = 'x'.repeat(2000) + ';Rt.addEventListeners();';
const sw = (entries) => `var m=[${entries.map((u) => `{url:"${u}",revision:null}`).join(',')}];${body}\n//# sourceMappingURL=sw.js.map`;
const map = JSON.stringify({ version: 3, sources: ['../src/sw.ts', '../node_modules/serwist/dist/index.js'] });
const staticFiles = ['chunks/a.js', 'chunks/b.css', 'media/x.webp', 'BUILD/_buildManifest.js', 'chunks/a.js.LICENSE.txt'];
const good = sw(['/_next/static/chunks/a.js', '/_next/static/chunks/b.css', '/_next/static/media/x.webp', '/_next/static/BUILD/_buildManifest.js']);

test('manifestUrls reads minified and JSON manifests', () => {
  assert.deepEqual(manifestUrls('[{url:"/a",revision:null},{"url": "/b","revision":"1"}]'), ['/a', '/b']);
});

test('a complete worker passes', () => {
  assert.deepEqual(checkServiceWorker({ swText: good, mapText: map, staticFiles, cwd: '/home/u/app' }), []);
});

test('the manifest must cover every precacheable build asset (not .txt) and nothing else', () => {
  const p = checkServiceWorker({ swText: sw(['/_next/static/chunks/a.js', '/_next/static/old.js']), mapText: map, staticFiles, cwd: '/x' });
  assert.ok(p.some((s) => s.includes('missing from the precache manifest')));
  assert.ok(p.some((s) => s.includes('not in .next/static')));
});

test('an un-injected or empty manifest fails', () => {
  assert.ok(checkServiceWorker({ swText: `self.__SW_MANIFEST;${body}\n//# sourceMappingURL=sw.js.map`, mapText: map, staticFiles: [], cwd: '/x' }).some((s) => s.includes('not injected')));
  assert.ok(checkServiceWorker({ swText: sw([]), mapText: map, staticFiles: [], cwd: '/x' }).some((s) => s.includes('no /_next/static/')));
  assert.deepEqual(checkServiceWorker({ swText: '', mapText: map, staticFiles, cwd: '/x' }), ['sw.js is missing or empty']);
});

test('no localhost, absolute URL or build-machine path may leak', () => {
  const leak = (s) => checkServiceWorker({ swText: good.replace('var m', s + ';var m'), mapText: map, staticFiles, cwd: '/home/u/app' });
  assert.ok(leak('"http://localhost:3000"').length > 0);
  assert.ok(leak('"/home/u/app/src/sw.ts"').length > 0);
  assert.ok(leak('"/vercel/path0/src"').length > 0);
  const abs = sw(['https://cdn.example/_next/static/chunks/a.js', ...['a.js', 'b.css'].map((f) => `/_next/static/chunks/${f}`), '/_next/static/media/x.webp', '/_next/static/BUILD/_buildManifest.js']);
  assert.ok(checkServiceWorker({ swText: abs, mapText: map, staticFiles, cwd: '/x' }).some((s) => s.includes('site-relative')));
  const absMap = JSON.stringify({ sources: ['/home/u/app/src/sw.ts'] });
  assert.ok(checkServiceWorker({ swText: good, mapText: absMap, staticFiles, cwd: '/x' }).some((s) => s.includes('absolute source')));
});

test('the guard finds an app route serving /serwist/*', () => {
  assert.deepEqual(serwistRoutes({ '/serwist/[path]/route': '/serwist/[path]', '/page': '/' }), ['/serwist/[path]/route']);
  assert.deepEqual(serwistRoutes({ '/(app)/[companyId]/page': '/[companyId]' }), []);
});

// The real output, when a build has run (pnpm build): the same checks the build ran, plus no route in the source tree.
const swFile = path.join(root, OUT_DIR, 'sw.js');
test('the built public/serwist/sw.js is complete and portable', { skip: !fs.existsSync(swFile) && 'no build output (run pnpm build)' }, () => {
  const swText = fs.readFileSync(swFile, 'utf8');
  const problems = checkServiceWorker({
    swText,
    mapText: fs.readFileSync(path.join(root, OUT_DIR, 'sw.js.map'), 'utf8'),
    staticFiles: listFiles(path.join(root, '.next', 'static')),
    cwd: root,
  });
  assert.deepEqual(problems, []);
  assert.ok(manifestUrls(swText).length > 20);
  assert.ok(swText.includes('mizan-pos-pages') && swText.includes('mizan-pos-static'), 'runtime caching of src/sw.ts');
});

test('no app route serves /serwist (the worker is a static file)', () => {
  assert.equal(fs.existsSync(path.join(root, 'src', 'app', 'serwist')), false);
});
