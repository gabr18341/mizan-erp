import { test } from 'node:test';
import assert from 'node:assert/strict';
import { evaluate, merchantRoutes, report } from '../check-bundle-size.mjs';

const appPathRoutes = {
  '/(app)/[companyId]/page': '/[companyId]',
  '/(app)/[companyId]/settings/page': '/[companyId]/settings',
  '/(auth)/login/page': '/login',
  '/admin/page': '/admin',
  '/design/page': '/design',
  '/page': '/',
};
const sizes = { 'a.js': 100_000, 'b.js': 60_000, 'big.js': 150_000 };
const gzipSize = (p) => sizes[p];
const stats = [
  { route: '/[companyId]', firstLoadChunkPaths: ['a.js', 'b.js'] },
  { route: '/[companyId]/settings', firstLoadChunkPaths: ['a.js', 'b.js', 'b.js'] }, // duplicate counted once
  { route: '/admin', firstLoadChunkPaths: ['a.js', 'big.js'] }, // over, but not a merchant page
  { route: '/login', firstLoadChunkPaths: ['a.js'] },
];

test('merchant routes are the (app) group only', () => {
  assert.deepEqual([...merchantRoutes(appPathRoutes)].sort(), ['/[companyId]', '/[companyId]/settings']);
});

test('sums unique chunks and passes under budget; admin overage does not fail', () => {
  const r = evaluate({ stats, appPathRoutes, gzipSize });
  assert.equal(r.ok, true);
  assert.equal(r.routes.find((x) => x.route === '/[companyId]/settings').gzipBytes, 160_000);
  assert.equal(r.routes.find((x) => x.route === '/admin').gzipBytes, 250_000);
  assert.equal(r.merchant.length, 2);
});

test('fails when a merchant page goes over, budget is inclusive', () => {
  const over = evaluate({ stats, appPathRoutes, gzipSize, budgetBytes: 159_999 });
  assert.equal(over.ok, false);
  assert.deepEqual(over.over.map((x) => x.route).sort(), ['/[companyId]', '/[companyId]/settings']);
  assert.equal(evaluate({ stats, appPathRoutes, gzipSize, budgetBytes: 160_000 }).ok, true);
  assert.match(report(over), /ERROR: \/\[companyId\] is 160\.0 KB, over the 160\.0 KB budget/);
});

test('fails when no merchant routes are found (guards against silent rename of the group)', () => {
  const r = evaluate({ stats: [{ route: '/login', firstLoadChunkPaths: ['a.js'] }], appPathRoutes: { '/(auth)/login/page': '/login' }, gzipSize });
  assert.equal(r.ok, false);
  assert.match(r.problems[0], /no merchant routes/);
});
