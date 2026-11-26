#!/usr/bin/env node
// Verdict on the output of `select * from runtests(...)` (CI job `db`). Node built-ins only.
// Fails when: any `not ok` line (at any indent), no/duplicate top-level plan line `1..N`, N = 0, or the number of
// top-level `ok` + `not ok` lines differs from N (a test file or function silently dropped or the run cut short).
// Usage: node scripts/check-pgtap-output.mjs <output file>
import fs from 'node:fs';
import { pathToFileURL } from 'node:url';

export function checkPgtap(text) {
  const lines = text.replace(/\r\n?/g, '\n').split('\n');
  const plans = lines.map((l) => /^1\.\.(\d+)\s*$/.exec(l)).filter(Boolean).map((m) => Number(m[1]));
  const notOk = lines.filter((l) => /^\s*not ok\b/.test(l));
  const topOk = lines.filter((l) => /^ok\b/.test(l)).length;
  const topNotOk = lines.filter((l) => /^not ok\b/.test(l)).length;
  const problems = [];
  if (notOk.length) problems.push(`${notOk.length} failing line(s):\n${notOk.join('\n')}`);
  if (plans.length !== 1) problems.push(`expected exactly one final plan line "1..N", found ${plans.length}`);
  const plan = plans[0];
  if (plans.length === 1) {
    if (plan === 0) problems.push('plan is 1..0: no tests ran');
    const counted = topOk + topNotOk;
    if (counted !== plan) problems.push(`plan says ${plan} tests but ${counted} ok/not ok result lines were printed`);
  }
  return { ok: problems.length === 0, problems, plan, passed: topOk, failed: topNotOk };
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const file = process.argv[2];
  if (!file) { console.error('usage: check-pgtap-output.mjs <output file>'); process.exit(2); }
  const r = checkPgtap(fs.readFileSync(file, 'utf8'));
  for (const p of r.problems) console.error(`::error::pgTAP: ${p}`);
  if (!r.ok) process.exit(1);
  console.log(`pgTAP: plan 1..${r.plan}, ${r.passed} ok, ${r.failed} not ok`);
}
