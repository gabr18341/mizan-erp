#!/usr/bin/env node
// The messages in the build are the compiled ones (next.config.ts). next-intl compiles them with a loader that is matched by path: were it
// to stop matching, the build would still pass, the pages would carry ICU source, and the formatter without a parser would print it to the
// user as it is («{count, plural, one {…}}»). So the built files are read: no ICU choice as source, and the compiled ones are there.
// Usage: node scripts/check-compiled-messages.mjs [--dir <project root>]   Node built-ins only; run after `pnpm build`.
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';

const SOURCE = /\{\s*\w+\s*,\s*(?:plural|select|selectordinal)\s*,/;
/** A plural (2) or a select (1) as the compiler writes it, inside JSON or inside a string that holds JSON. */
const COMPILED = /\[\\*"\w+\\*",[12],\{/;

/** `files`: [path, text][]. What is wrong with them, as sentences; empty when all is well. */
export function problemsIn(files) {
  const problems = files.filter(([, text]) => SOURCE.test(text)).map(([file, text]) => `${file}: ICU source «${text.match(SOURCE)[0]}…» — the messages were not compiled`);
  if (!files.some(([, text]) => COMPILED.test(text))) problems.push('no compiled message found in the build: is the catalogue still loaded from src/i18n?');
  return problems;
}

/** What the browser gets (.next/static, the prerendered pages) and what the server renders with, the catalogues included. */
export function builtFiles(root) {
  const next = path.join(root, '.next');
  const out = [];
  for (const dir of ['static', 'server']) {
    const at = path.join(next, dir);
    if (!fs.existsSync(at)) throw new Error(`.next/${dir} not found: run \`pnpm build\` first`);
    for (const f of fs.readdirSync(at, { recursive: true, encoding: 'utf8' })) {
      if (/\.(js|html|rsc|body)$/.test(f)) out.push([path.join('.next', dir, f), fs.readFileSync(path.join(at, f), 'utf8')]);
    }
  }
  return out;
}

function main(argv) {
  if (argv.length && (argv[0] !== '--dir' || !argv[1])) throw new Error('usage: check-compiled-messages.mjs [--dir <project root>]');
  const files = builtFiles(path.resolve(argv[1] ?? path.join(path.dirname(fileURLToPath(import.meta.url)), '..')));
  const problems = problemsIn(files);
  for (const p of problems) console.error(`ERROR: ${p}`);
  if (!problems.length) console.log(`✓ messages: compiled, no ICU source in ${files.length} built files`);
  process.exit(problems.length ? 1 : 0);
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  try { main(process.argv.slice(2)); } catch (e) { console.error(e.message); process.exit(1); }
}
