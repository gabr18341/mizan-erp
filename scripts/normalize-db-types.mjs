#!/usr/bin/env node
// Normalises a generated Supabase types file so two generators can be compared (CI job `types-drift`).
// The committed src/types/database.ts was produced from the dev project by the Supabase MCP tool; CI regenerates it
// from the local stack with the CLI. Content (tables, columns, functions, enums) must match; these things may not:
//   - the `__InternalSupabase { PostgrestVersion }` header (the PostgREST version of the server that was asked),
//   - line endings, trailing whitespace and blank lines (formatter differences).
// Nothing else is touched, so any real schema difference still shows up in the diff.
// Usage: node scripts/normalize-db-types.mjs <file>   (writes the normalised text to stdout)
import fs from 'node:fs';
import { pathToFileURL } from 'node:url';

export function normalizeDbTypes(text) {
  let t = text
    .replace(/\r\n?/g, '\n')
    .split('\n')
    .map((l) => l.replace(/[ \t]+$/, ''))
    .filter((l) => l !== '')
    .join('\n') + '\n';
  // The generator's header: its comment lines (directly above) and the __InternalSupabase block (no nested braces).
  t = t.replace(/^(?:[ \t]*\/\/[^\n]*\n)*[ \t]*__InternalSupabase:\s*\{[^{}]*\}[ \t]*\n/m, '');
  return t;
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const file = process.argv[2];
  if (!file) { console.error('usage: normalize-db-types.mjs <file>'); process.exit(2); }
  process.stdout.write(normalizeDbTypes(fs.readFileSync(file, 'utf8')));
}
