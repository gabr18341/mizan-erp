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

/** GitHub workflow-command escaping of a message (data) and of a property value. */
export const escapeData = (v) => String(v).replace(/%/g, '%25').replace(/\r/g, '%0D').replace(/\n/g, '%0A');
export const escapeProp = (v) => escapeData(v).replace(/:/g, '%3A').replace(/,/g, '%2C');

/**
 * One `::error title=pgTAP <bundle>::` line per failing result (at most `max`, then one summary line with the count), each carrying the
 * `not ok` line, the subtest it belongs to and the diagnostic lines that follow it (up to 8 lines, 1 KB); plan problems get a line of
 * their own. The job's annotations are all CI's API shows when the log is out of reach.
 */
export function pgtapAnnotations(text, bundle, max = 10) {
  const lines = text.replace(/\r\n?/g, '\n').split('\n');
  const out = [];
  const failing = [];
  let subtest = '';
  lines.forEach((l, i) => {
    const st = /^\s*# Subtest:\s*(.*)$/.exec(l);
    if (st) subtest = st[1];
    if (/^\s*not ok\b/.test(l)) {
      const diag = [];
      for (let j = i + 1; j < lines.length && diag.length < 8; j += 1) {
        if (/^\s*(not )?ok\b|^\s*1\.\.\d+|^\s*# Subtest:/.test(lines[j])) break;
        if (lines[j].trim() !== '') diag.push(lines[j]);
      }
      failing.push([subtest ? `[${subtest}]` : '', l.trim(), ...diag].filter(Boolean).join('\n').slice(0, 1024));
    }
  });
  const title = `title=${escapeProp(`pgTAP ${bundle}`)}`;
  failing.slice(0, max).forEach((m) => out.push(`::error ${title}::${escapeData(m)}`));
  if (failing.length > max) out.push(`::error ${title}::${escapeData(`${failing.length} failing lines in this bundle, the first ${max} are annotated`)}`);
  const r = checkPgtap(text);
  for (const p of r.problems) if (!/^\d+ failing line/.test(p)) out.push(`::error ${title}::${escapeData(p.slice(0, 1024))}`);
  return out;
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const file = process.argv[2];
  if (!file) { console.error('usage: check-pgtap-output.mjs <output file>'); process.exit(2); }
  const r = checkPgtap(fs.readFileSync(file, 'utf8'));
  for (const p of r.problems) console.error(`::error::pgTAP: ${p}`);
  if (!r.ok && process.env.GITHUB_ACTIONS) {
    const bundle = file.split('/').pop().replace(/\.out$/, '').replace(/\.sql$/, '');
    for (const a of pgtapAnnotations(fs.readFileSync(file, 'utf8'), bundle)) console.error(a);
  }
  if (!r.ok) process.exit(1);
  console.log(`pgTAP: plan 1..${r.plan}, ${r.passed} ok, ${r.failed} not ok`);
}
