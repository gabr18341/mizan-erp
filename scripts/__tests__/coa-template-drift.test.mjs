// Drift guard: the owner-approved chart (docs/accounting/chart-of-accounts.csv) and the SQL template rows in
// migration 20261215000001 must be identical (is_control: the update in 20261218000002; is_cost_sensitive: the update in
// 20261218000005). No database needed.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';

const root = new URL('../../', import.meta.url);
const read = (p) => readFileSync(fileURLToPath(new URL(p, root)), 'utf8');

const FIELDS = ['code', 'parent_code', 'name_ar', 'name_en', 'type', 'is_group', 'normal_balance', 'system_key'];
const CONTROL_MIGRATION = 'supabase/migrations/20261218000002_acc_control_accounts.sql';
// T012: 1143, added with its flags to both charts
const DELIVERY_MIGRATION = 'supabase/migrations/20270126000001_delivery_account.sql';
// T013: 1144, likewise
const TRANSIT_MIGRATION = 'supabase/migrations/20270131000001_receipt_state.sql';
// T013: 1156, likewise
const CLAIMS_MIGRATION = 'supabase/migrations/20270202000001_claims_tables.sql';
// T013 PR 4a: the group 512 and its ten, likewise (their way of sharing is pinned by t13_import)
const IMPORT_MIGRATION = 'supabase/migrations/20270203000002_import_accounts.sql';
const COST_MIGRATION = 'supabase/migrations/20261218000005_acc_cost_confidentiality.sql';
const EXPECTED_KEYS = [
  'cash', 'bank_default', 'ar', 'ap', 'inventory', 'cogs', 'sales', 'sales_returns', 'sales_discount', 'tax_output',
  'tax_input', 'fx_gain', 'fx_loss', 'rounding', 'cash_over_short', 'inventory_loss', 'inventory_adjust',
  'goods_in_transit', 'salaries_expense', 'salaries_payable', 'employee_advances', 'opening_balance',
  'retained_earnings', 'current_year_earnings', 'interbranch', 'inventory_undelivered', 'purchases_in_transit', 'supplier_claims',
];

// ---- CSV (no quoting in this file; asserted below)
function parseCsv(text) {
  const lines = text.split(/\r?\n/).filter((l) => l.trim() !== '');
  const header = lines[0].split(',');
  assert.deepEqual(header, ['activity', 'code', 'parent_code', 'name_ar', 'name_en', 'type', 'is_group', 'normal_balance', 'system_key', 'source', 'is_control', 'is_cost_sensitive']);
  return lines.slice(1).map((l, i) => {
    assert.ok(!l.includes('"'), `CSV row ${i + 2} uses quotes; extend the parser`);
    const f = l.split(',');
    assert.equal(f.length, header.length, `CSV row ${i + 2} has ${f.length} fields`);
    return Object.fromEntries(header.map((h, j) => [h, f[j]]));
  });
}

// ---- SQL tuples: ('a', null, true, 'it''s', ...)
function parseTuples(body) {
  const out = [];
  let i = 0;
  while (i < body.length) {
    if (body[i] !== '(') { i++; continue; }
    i++;
    const vals = [];
    for (;;) {
      while (body[i] === ' ' || body[i] === '\n') i++;
      if (body[i] === "'") {
        let s = '';
        i++;
        for (;;) {
          if (body[i] === "'" && body[i + 1] === "'") { s += "'"; i += 2; }
          else if (body[i] === "'") { i++; break; }
          else s += body[i++];
        }
        vals.push(s);
      } else {
        const m = /^(null|true|false)/.exec(body.slice(i));
        assert.ok(m, `unexpected token near: ${body.slice(i, i + 30)}`);
        vals.push(m[1] === 'null' ? null : m[1] === 'true');
        i += m[1].length;
      }
      while (body[i] === ' ' || body[i] === '\n') i++;
      if (body[i] === ',') { i++; continue; }
      assert.equal(body[i], ')');
      i++;
      break;
    }
    out.push(vals);
  }
  return out;
}

function sqlTemplates() {
  const sql = read('supabase/migrations/20261215000001_acc_accounts_mappings.sql');
  const stmts = sql.match(/insert into private\.coa_templates[\s\S]*?;\n/g) ?? [];
  assert.ok(stmts.length >= 2, 'template inserts not found');
  const cols = '(activity_type, code, parent_code, name_ar, name_en, type, is_group, normal_balance, system_key)';
  const byAct = { supermarket: [], wholesale: [] };
  for (const st of stmts) {
    assert.ok(st.startsWith(`insert into private.coa_templates ${cols}`), 'unexpected insert column list');
    const rest = st.slice(st.indexOf(cols) + cols.length);
    if (/^\s*values/.test(rest)) {
      for (const v of parseTuples(rest)) {
        assert.equal(v.length, 9);
        byAct[v[0]].push(Object.fromEntries(FIELDS.map((f, j) => [f, v[j + 1]])));
      }
    } else {
      // the wholesale template starts as a verbatim copy of the supermarket one
      assert.ok(/select 'wholesale', t\.code, t\.parent_code, t\.name_ar, t\.name_en, t\.type, t\.is_group, t\.normal_balance, t\.system_key\s+from private\.coa_templates t where t\.activity_type = 'supermarket';/.test(rest),
        'unexpected insert-select form');
      byAct.wholesale.push(...byAct.supermarket.map((r) => ({ ...r })));
    }
  }
  // T003 Task CA: the control flag is set by one update naming the codes (1133 exists in the wholesale template only)
  const upd = /update private\.coa_templates set is_control = true where code in \(([^)]*)\);/.exec(read(CONTROL_MIGRATION));
  assert.ok(upd, 'is_control update of the template not found');
  const ctl = new Set([...upd[1].matchAll(/'([0-9]+)'/g)].map((x) => x[1]));
  for (const act of Object.keys(byAct)) for (const r of byAct[act]) r.is_control = ctl.has(r.code);
  // T003 Task CC: the cost-sensitive flag is set by one update naming the five system keys
  const cost = /update private\.coa_templates set is_cost_sensitive = true\s+where system_key in \(([^)]*)\);/.exec(read(COST_MIGRATION));
  assert.ok(cost, 'is_cost_sensitive update of the template not found');
  const costKeys = new Set([...cost[1].matchAll(/'([a-z_]+)'/g)].map((x) => x[1]));
  for (const act of Object.keys(byAct)) for (const r of byAct[act]) r.is_cost_sensitive = r.system_key !== null && costKeys.has(r.system_key);
  for (const file of [DELIVERY_MIGRATION, TRANSIT_MIGRATION, CLAIMS_MIGRATION, IMPORT_MIGRATION]) {
    const more = /insert into private\.coa_templates \(activity_type, code, parent_code, name_ar, name_en, type, is_group, normal_balance, system_key, is_control, is_cost_sensitive\) values([\s\S]*?);\n/.exec(read(file));
    assert.ok(more, `the template rows of ${file} not found`);
    for (const v of parseTuples(more[1])) byAct[v[0]].push(Object.fromEntries([...FIELDS, 'is_control', 'is_cost_sensitive'].map((f, j) => [f, v[j + 1]])));
  }
  return byAct;
}

function csvTemplates() {
  const byAct = { supermarket: [], wholesale: [] };
  for (const r of parseCsv(read('docs/accounting/chart-of-accounts.csv'))) {
    const row = {
      code: r.code,
      parent_code: r.parent_code === '' ? null : r.parent_code,
      name_ar: r.name_ar,
      name_en: r.name_en,
      type: r.type,
      is_group: r.is_group === 'true',
      normal_balance: r.normal_balance,
      system_key: r.system_key === '' ? null : r.system_key,
      is_control: r.is_control === 'true',
      is_cost_sensitive: r.is_cost_sensitive === 'true',
    };
    assert.ok(['true', 'false'].includes(r.is_control), `bad is_control for ${r.code}`);
    assert.ok(['true', 'false'].includes(r.is_cost_sensitive), `bad is_cost_sensitive for ${r.code}`);
    assert.ok(['true', 'false'].includes(r.is_group), `bad is_group for ${r.code}`);
    assert.ok(r.activity === 'all' || r.activity === 'wholesale', `bad activity for ${r.code}`);
    if (r.activity === 'all') byAct.supermarket.push(row);
    byAct.wholesale.push(row);
  }
  // wholesale = the shared rows plus its own, shared first; sort both sides by code for the comparison
  return byAct;
}

const byCode = (rows) => [...rows].sort((a, b) => (a.code < b.code ? -1 : a.code > b.code ? 1 : 0));

test('CSV has 139 rows: 137 shared + 2 wholesale-only', () => {
  const rows = parseCsv(read('docs/accounting/chart-of-accounts.csv'));
  assert.equal(rows.length, 139);
  assert.equal(rows.filter((r) => r.activity === 'all').length, 137);
  assert.deepEqual(rows.filter((r) => r.activity === 'wholesale').map((r) => r.code).sort(), ['1133', '4123']);
});

for (const act of ['supermarket', 'wholesale']) {
  test(`${act}: migration template rows equal the CSV row for row (all 8 fields + the two flags)`, () => {
    const sql = byCode(sqlTemplates()[act]);
    const csv = byCode(csvTemplates()[act]);
    assert.equal(sql.length, csv.length);
    for (let i = 0; i < csv.length; i++) assert.deepEqual(sql[i], csv[i], `row ${csv[i].code}`);
  });

  test(`${act}: codes unique, parents exist and are groups, keys valid`, () => {
    const rows = sqlTemplates()[act];
    const codes = new Set(rows.map((r) => r.code));
    assert.equal(codes.size, rows.length, 'duplicate codes');
    for (const r of rows) {
      if (r.parent_code !== null) {
        const p = rows.find((x) => x.code === r.parent_code);
        assert.ok(p, `${r.code}: parent ${r.parent_code} missing`);
        assert.ok(p.is_group, `${r.code}: parent ${r.parent_code} is not a group`);
      }
      if (r.system_key !== null) assert.ok(!r.is_group, `${r.code}: system account must not be a group`);
      assert.ok(['debit', 'credit'].includes(r.normal_balance), `${r.code}: bad normal_balance`);
    }
    const keys = rows.map((r) => r.system_key).filter((k) => k !== null);
    assert.equal(new Set(keys).size, keys.length, 'a system key is used twice');
    assert.equal(new Set(keys).size, 28);
    assert.deepEqual([...new Set(keys)].sort(), [...EXPECTED_KEYS].sort());
  });
}

test('the migration check constraint and the test list name exactly the 28 keys', () => {
  const sql = read(CLAIMS_MIGRATION); // the latest definition of the check
  const m = /accounts_system_key_check check \(system_key in \(([\s\S]*?)\)\);/.exec(sql);
  assert.ok(m, 'system_key check constraint not found');
  const keys = [...m[1].matchAll(/'([a-z_]+)'/g)].map((x) => x[1]);
  assert.deepEqual([...keys].sort(), [...EXPECTED_KEYS].sort());
});

test('every CSV row obeys the code rule: digits only, parent code + exactly one digit (root = one digit)', () => {
  for (const r of parseCsv(read('docs/accounting/chart-of-accounts.csv'))) {
    assert.match(r.code, /^[0-9]+$/, `${r.code}: digits only`);
    if (r.parent_code === '') assert.equal(r.code.length, 1, `${r.code}: a root has one digit`);
    else {
      assert.equal(r.code.length, r.parent_code.length + 1, `${r.code}: one digit longer than ${r.parent_code}`);
      assert.ok(r.code.startsWith(r.parent_code), `${r.code}: starts with ${r.parent_code}`);
    }
  }
});

test('the accounts.code table check is digits only', () => {
  const sql = read('supabase/migrations/20261215000001_acc_accounts_mappings.sql');
  assert.ok(sql.includes("check (code ~ '^[0-9]{1,20}$')"));
});

test('control accounts: exactly 1131, 1141, 1143, 1144, 1156, 2111 (all) and 1133 (wholesale); leaves; the keys inventory / inventory_undelivered / purchases_in_transit / supplier_claims / ar / ap', () => {
  const t = sqlTemplates();
  const codes = (rows) => rows.filter((r) => r.is_control).map((r) => r.code).sort();
  assert.deepEqual(codes(t.supermarket), ['1131', '1141', '1143', '1144', '1156', '2111']);
  assert.deepEqual(codes(t.wholesale), ['1131', '1133', '1141', '1143', '1144', '1156', '2111']);
  for (const r of t.wholesale.filter((x) => x.is_control)) assert.equal(r.is_group, false, `${r.code}: a control account is a leaf`);
  const keys = t.supermarket.filter((r) => r.is_control).map((r) => r.system_key).sort();
  assert.deepEqual(keys, ['ap', 'ar', 'inventory', 'inventory_undelivered', 'purchases_in_transit', 'supplier_claims']);
});

for (const [name, startsWith, min] of [['BACKFILL', 'update public.accounts a', 2], ['GUARD', 'do $$', 1]]) {
  test(`the pgTAP test runs the same statement as the migration (between the ${name} T003-CA markers)`, () => {
    const block = (text) => {
      const m = new RegExp(`-- ==== BEGIN ${name} T003-CA ====\\n([\\s\\S]*?)-- ==== END ${name} T003-CA ====`, 'g');
      return [...text.matchAll(m)].map((x) => x[1].split('\n').map((l) => l.trim()).filter(Boolean).join('\n'));
    };
    const mig = block(read(CONTROL_MIGRATION));
    assert.equal(mig.length, 1);
    assert.ok(mig[0].startsWith(startsWith));
    const tap = block(read('supabase/tests/accounting/control_accounts.test.sql'));
    assert.ok(tap.length >= min, `the test runs the statement ${min} time(s)`);
    for (const b of tap) assert.equal(b, mig[0]);
  });
}

test('cost-sensitive accounts: exactly the accounts of the five cost keys, 1143, 1144, 1156 and the ten of import expenses, leaves, in both charts', () => {
  const t = sqlTemplates();
  for (const act of ['supermarket', 'wholesale']) {
    const rows = t[act].filter((r) => r.is_cost_sensitive);
    assert.deepEqual(rows.map((r) => r.code).sort(), ['1141', '1142', '1143', '1144', '1156', '5111', '5113', '5114', '5120', '5121', '5122', '5123', '5124', '5125', '5126', '5127', '5128', '5129'], act);
    assert.deepEqual(rows.filter((r) => r.parent_code !== '512').map((r) => r.system_key).sort(), ['cogs', 'goods_in_transit', 'inventory', 'inventory_adjust', 'inventory_loss', 'inventory_undelivered', 'purchases_in_transit', 'supplier_claims'], act);
    for (const r of rows.filter((x) => x.parent_code === '512')) assert.equal(r.system_key, null, `${r.code}: no key`);
    for (const r of rows) assert.equal(r.is_group, false, `${r.code}: a cost-sensitive account is a leaf`);
  }
});

test('the pgTAP test runs the same backfill statement as the migration (between the BACKFILL T003-CC markers)', () => {
  const block = (text) => {
    const m = /-- ==== BEGIN BACKFILL T003-CC ====\n([\s\S]*?)-- ==== END BACKFILL T003-CC ====/g;
    return [...text.matchAll(m)].map((x) => x[1].split('\n').map((l) => l.trim()).filter(Boolean).join('\n'));
  };
  const mig = block(read(COST_MIGRATION));
  assert.equal(mig.length, 1);
  assert.ok(mig[0].startsWith('update public.accounts a'));
  const tap = block(read('supabase/tests/accounting/cost_confidentiality.test.sql'));
  assert.ok(tap.length >= 2, 'the test runs the statement twice');
  for (const b of tap) assert.equal(b, mig[0]);
  // the statement names the same five keys as the template update
  const keys = [...mig[0].matchAll(/'([a-z_]+)'/g)].map((x) => x[1]);
  assert.deepEqual([...new Set(keys)].sort(), ['cogs', 'goods_in_transit', 'inventory', 'inventory_adjust', 'inventory_loss']);
});

test('the pgTAP test runs the same guard statement as the migration (between the GUARD T003-CC markers)', () => {
  const block = (text) => {
    const m = /-- ==== BEGIN GUARD T003-CC ====\n([\s\S]*?)-- ==== END GUARD T003-CC ====/g;
    return [...text.matchAll(m)].map((x) => x[1].split('\n').map((l) => l.trim()).filter(Boolean).join('\n'));
  };
  const mig = block(read(COST_MIGRATION));
  assert.equal(mig.length, 1);
  assert.ok(mig[0].startsWith('do $$'));
  const tap = block(read('supabase/tests/accounting/cost_confidentiality.test.sql'));
  assert.equal(tap.length, 1);
  assert.equal(tap[0], mig[0]);
});
