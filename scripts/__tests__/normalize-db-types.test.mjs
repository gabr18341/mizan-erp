import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import { normalizeDbTypes } from '../normalize-db-types.mjs';

const body = `export type Database = {
  public: {
    Tables: {
      a: { Row: { id: string } }
    }
  }
}
`;
const withHeader = (v) => `export type Database = {
  // Allows to automatically instantiate createClient with right options
  // instead of createClient<Database, { PostgrestVersion: 'XX' }>(URL, KEY)
  __InternalSupabase: {
    PostgrestVersion: "${v}"
  }
  public: {
    Tables: {
      a: { Row: { id: string } }
    }
  }
}
`;

test('PostgREST version in the header does not matter', () => {
  assert.equal(normalizeDbTypes(withHeader('14.18')), normalizeDbTypes(withHeader('13.0.5')));
  assert.equal(normalizeDbTypes(withHeader('14.18')), normalizeDbTypes(body));
});

test('format-only differences (CRLF, trailing spaces, blank lines) vanish', () => {
  const noisy = withHeader('14.18').replace(/\n/g, '  \r\n\r\n');
  assert.equal(normalizeDbTypes(noisy), normalizeDbTypes(body));
});

test('a real schema difference survives', () => {
  const changed = withHeader('14.18').replace('id: string', 'id: number');
  assert.notEqual(normalizeDbTypes(changed), normalizeDbTypes(body));
  const extra = withHeader('14.18').replace('a: {', 'b: { Row: { x: string } }\n      a: {');
  assert.notEqual(normalizeDbTypes(extra), normalizeDbTypes(body));
});

test('the committed types file normalises without losing tables', () => {
  const n = normalizeDbTypes(fs.readFileSync(new URL('../../src/types/database.ts', import.meta.url), 'utf8'));
  assert.ok(!n.includes('__InternalSupabase: {'));
  assert.ok(!n.includes('Allows to automatically instantiate'));
  assert.ok(n.includes('Tables: {') && n.includes('Functions: {'));
});
