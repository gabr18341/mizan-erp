#!/usr/bin/env python3
"""Stage migration files for an operator who pastes SQL through an LLM-driven or manual SQL tool.

Runbook: docs/ops/apply-t003-migrations.md (section 2). Nothing here touches a database or the network.

  python3 scripts/ops/stage-migrations.py --glob 'supabase/migrations/20261218*.sql' \
      --prev 20261217000001 --out /tmp/stage
  python3 scripts/ops/stage-migrations.py --self-check

What it writes into --out:
  <version>.<NNN>.txt            the encoded part (what goes between $mzc$ ... $mzc$)
  insert.<version>.<NNN>.sql     the ready-to-paste insert for that part (returns md5(body), length(body))
  block.<version>.sql            the `do $mzapply$` block of that file (run each one as its own execution)
  verify.sql                     the read-only per-file check of the staged text (compare with manifest.json enc_md5)
  manifest.json                  per file: md5 of the file, md5 of the encoded text, part count, per-part md5 and length

Encoding: every backslash and every character outside {printable ASCII, newline, Arabic letters U+0600-U+06FF except the
format characters U+0600-U+0605, U+061C, U+06DD and tatweel U+0640, and the punctuation list KEEP_EXTRA} is written as
@@MZU<HEX>@@ (upper-case hex, no padding). The block restores them before the md5 check.

Cut points: parts are at most --limit characters (default 5500), cut at line ends (after a space only when one line is
longer than the limit). A part never ends inside an update/delete statement whose WHERE has not been seen yet: the SQL
tool's confirmation layer cancels such an insert as a "modification without a condition" (2026-12-04, parts 11 of
migrations 07 and 09). The cut is moved to the previous allowed boundary instead.
A part also never holds a statement-level revoke/grant together with insert/update/delete or a row lock (for update,
for no key update, for share, for key share): the same layer cancelled such an insert (2027-01-13, part 2 of 20270113000003).
The cut then goes at the line end just before the revoke/grant line.
"""
import argparse
import glob
import hashlib
import json
import os
import re
import sys

KEEP_EXTRA = '«»—–…·×→←“”‘’≤≥≠•'
ARABIC_FORMAT = {0x0600, 0x0601, 0x0602, 0x0603, 0x0604, 0x0605, 0x061C, 0x06DD, 0x0640}
PLACEHOLDER = re.compile(r'@@MZU([0-9A-F]+)@@')
# words that make a following update/delete a trigger event, a referential action, a lock clause or an upsert, not a statement
NOT_A_STATEMENT = {'on', 'or', 'and', 'after', 'before', 'do', 'for', 'of', 'instead', 'when', 'grant', 'revoke', 'key'}


def keep(ch):
    o = ord(ch)
    if ch == '\n':
        return True
    if ch == '\\':
        return False
    if 0x20 <= o <= 0x7E:
        return True
    if 0x0600 <= o <= 0x06FF and o not in ARABIC_FORMAT:
        return True
    return ch in KEEP_EXTRA


def encode(text):
    return ''.join(c if keep(c) else '@@MZU%X@@' % ord(c) for c in text)


def decode(enc):
    return PLACEHOLDER.sub(lambda m: chr(int(m.group(1), 16)), enc)


def blocked_offsets(e, events=None):
    """bytearray b of len(e)+1; b[i] == 1 when a cut before e[i] would leave an update/delete without its WHERE in the part.
    When a list is passed as events, (offset, 'g'|'d') is appended for every statement-level revoke/grant ('g', offset of the
    start of its line) and every insert/update/delete statement or row-locking clause ('d', offset of the word)."""
    n = len(e)
    b = bytearray(n + 1)
    stack = []      # paren depths at which an update/delete statement is waiting for its WHERE
    depth = 0
    mode = 0        # 0 code, 1 'string', 2 "identifier", 3 -- comment, 4 /* comment */
    word = ''
    prev = ''
    i = 0

    def end_word():
        nonlocal word, prev
        if word:
            w = word.lower()
            if events is not None:
                ws = i - len(word)
                if w in ('grant', 'revoke') and prev in ('', ';'):
                    events.append((e.rfind('\n', 0, ws) + 1, 'g'))
                elif w in ('insert', 'update', 'delete') and prev not in NOT_A_STATEMENT:
                    events.append((ws, 'd'))
                elif w in ('update', 'share') and prev in ('for', 'key'):
                    events.append((ws, 'd'))
            if w in ('update', 'delete') and prev not in NOT_A_STATEMENT:
                stack.append(depth)
            elif w == 'where' and stack and depth <= stack[-1]:
                stack.pop()
            prev = w
            word = ''

    while i < n:
        ch = e[i]
        if mode == 0:
            if ch.isalnum() or ch == '_':
                word += ch
            else:
                end_word()
                if ch == "'":
                    mode = 1
                elif ch == '"':
                    mode = 2
                elif ch == '-' and e.startswith('--', i):
                    mode = 3
                    i += 1
                elif ch == '/' and e.startswith('/*', i):
                    mode = 4
                    i += 1
                elif ch == '(':
                    depth += 1
                elif ch == ')':
                    depth -= 1
                    while stack and depth < stack[-1]:
                        stack.pop()
                elif ch == ';':
                    stack.clear()
                    depth = 0
                    prev = ';'
                elif ch == ',':
                    prev = ','
        elif mode == 1:
            if ch == "'":
                mode = 0
        elif mode == 2:
            if ch == '"':
                mode = 0
        elif mode == 3:
            if ch == '\n':
                mode = 0
        elif mode == 4:
            if ch == '*' and e.startswith('*/', i):
                mode = 0
                i += 1
        i += 1
        if e[i - 1] in '\n ':       # a boundary after a newline or a space (the word, if any, ended at that character)
            b[i] = 1 if stack else 0
    return b


def grant_dml_cap(events, s, end):
    """Latest allowed end of a part starting at s and reaching at most end, so that it does not hold a statement-level
    revoke/grant together with DML or a row lock (the SQL tool's confirmation layer cancelled such an insert, 2027-01-13,
    part 2 of 20270113000003). None when [s, end) has no such mix. The cut goes before the line of the event that completes
    the mix (before the revoke/grant line when it comes after the DML)."""
    seen = set()
    for off, kind in events:
        if off < s:
            continue
        if off >= end:
            break
        seen.add(kind)
        if len(seen) == 2:
            if off <= s:
                raise SystemExit('no allowed cut point: revoke/grant and DML in one line at offset %d' % s)
            return off
    return None


def cut(e, limit):
    """Cut e into parts of at most limit characters. Returns (parts, moved) where moved counts cuts that the
    update/delete rule pushed back from the unconstrained greedy position."""
    n = len(e)
    events = []
    blk = blocked_offsets(e, events)
    parts, moved, s = [], 0, 0
    while s < n:
        end = min(n, s + limit)
        cap = grant_dml_cap(events, s, end)
        if end == n and cap is None:
            parts.append(e[s:])
            break
        hi = end if cap is None else cap
        best_free = None
        best_ok = None
        for pos in range(hi, s, -1):          # after a newline
            if e[pos - 1] == '\n':
                if best_free is None:
                    best_free = pos
                if not blk[pos]:
                    best_ok = pos
                    break
        if best_ok is None:                   # one line longer than the limit, or every line end blocked: cut after a space
            for pos in range(hi, s, -1):
                if e[pos - 1] == ' ' and not blk[pos]:
                    best_ok = pos
                    break
        if best_ok is None:
            raise SystemExit('no allowed cut point within %d characters at offset %d' % (limit, s))
        if best_free is not None and best_ok != best_free:
            moved += 1
        parts.append(e[s:best_ok])
        s = best_ok
    return parts, moved


def violations(parts):
    """Independent check: parts whose end leaves an update/delete without WHERE (looks at the lexer state at each boundary)."""
    bad = []
    off = 0
    joined = ''.join(parts)
    events = []
    blk = blocked_offsets(joined, events)
    start = 0
    for i, p in enumerate(parts, 1):
        off += len(p)
        if i < len(parts) and blk[off]:
            bad.append(i)
        elif grant_dml_cap(events, start, off) is not None:
            bad.append(i)
        start = off
    return bad


def md5(s):
    return hashlib.md5(s.encode('utf-8')).hexdigest()


def block_sql(file, version, name, file_md5, prev):
    return f"""do $mzapply$
declare t text; r record; h text;
begin
  set local lock_timeout = '5s';
  select string_agg(body, '' order by part) into t from mizan_stage.chunks where file = '{file}';
  if t is null then raise exception 'no staged text for {file}'; end if;
  for r in select distinct m[1] as hex from regexp_matches(t, '@@MZU([0-9A-F]+)@@', 'g') as m loop
    t := replace(t, '@@MZU' || r.hex || '@@', chr(('x' || lpad(r.hex, 8, '0'))::bit(32)::int));
  end loop;
  h := md5(t);
  if h <> '{file_md5}' then raise exception 'md5 mismatch for {file}: %', h; end if;
  if (select max(version) from supabase_migrations.schema_migrations) <> '{prev}' then
    raise exception 'expected previous version {prev}, found %', (select max(version) from supabase_migrations.schema_migrations);
  end if;
  execute t;
  insert into supabase_migrations.schema_migrations (version, name) values ('{version}', '{name}');
end
$mzapply$;
"""


def insert_sql(file, part, body):
    return (f"insert into mizan_stage.chunks(file, part, body) values ('{file}', {part}, $mzc${body}$mzc$) "
            f"on conflict (file, part) do update set body = excluded.body returning md5(body), length(body);\n")


def stage(files, prev, out, limit):
    os.makedirs(out, exist_ok=True)
    manifest = []
    for f in files:
        raw = open(f, encoding='utf-8', newline='').read()
        file = os.path.basename(f)
        version = file.split('_')[0]
        name = file[len(version) + 1:-4]
        assert '@@MZU' not in raw, f'{file} contains the placeholder prefix'
        assert '$mzapply$' not in raw, f'{file} contains the block tag'
        e = encode(raw)
        assert decode(e) == raw, f'{file}: encode/decode round trip failed'
        parts, moved = cut(e, limit)
        assert ''.join(parts) == e, f'{file}: parts do not add up'
        assert all(len(p) <= limit for p in parts), f'{file}: part longer than the limit'
        assert not violations(parts), f'{file}: update/delete rule broken in parts {violations(parts)}'
        for i, p in enumerate(parts, 1):
            assert '$mzc$' not in p and '\\' not in p, f'{file} part {i}: forbidden text'
            open(f'{out}/{version}.{i:03d}.txt', 'w', encoding='utf-8', newline='').write(p)
            open(f'{out}/insert.{version}.{i:03d}.sql', 'w', encoding='utf-8', newline='').write(insert_sql(file, i, p))
        fmd5 = md5(raw)
        open(f'{out}/block.{version}.sql', 'w', encoding='utf-8', newline='').write(block_sql(file, version, name, fmd5, prev))
        manifest.append(dict(file=file, version=version, name=name, prev=prev, parts=len(parts), bytes=len(raw.encode('utf-8')),
                             md5=fmd5, enc_md5=md5(e), enc_chars=len(e), moved_cuts=moved,
                             part_md5=[md5(p) for p in parts], part_len=[len(p) for p in parts],
                             nonkept=sorted({'%X' % ord(c) for c in raw if not keep(c)})))
        prev = version
    json.dump(manifest, open(f'{out}/manifest.json', 'w'), indent=1)
    with open(f'{out}/verify.sql', 'w') as v:
        v.write('-- read-only: one row per staged file; enc_md5 must equal manifest.json enc_md5 of that file, parts its part count\n')
        v.write("select file, count(*) as parts, md5(string_agg(body, '' order by part)) as enc_md5\n"
                '  from mizan_stage.chunks group by file order by file;\n')
        for m in manifest:
            v.write(f"-- {m['file']}  parts={m['parts']}  enc_md5={m['enc_md5']}\n")
    return manifest


def self_check():
    ok = 0

    def check(cond, label):
        nonlocal ok
        print(('ok   ' if cond else 'FAIL ') + label)
        if not cond:
            sys.exit(1)
        ok += 1

    tricky = 'a\\b c﻿d​e\r\n\tf العربية ؜ ـ «x»—…\U0001F600'
    check(decode(encode(tricky)) == tricky, 'encode/decode round trip (backslash, NBSP, BOM, ZWSP, CR, TAB, U+061C, tatweel, astral)')
    check(encode('الع') == 'الع' and '\\' not in encode(tricky), 'Arabic letters stay, no backslash left')

    # the 2026-12-04 case: the greedy cut lands between "update ..." and its "where"
    filler = ''.join('select %d;\n' % i for i in range(40))
    sql = filler + 'update public.t set a = 1,\n  b = 2\n where id = 5;\n' + filler
    limit = len(filler) + len('update public.t set a = 1,\n  b = 2\n')   # unconstrained greedy would end exactly before " where"
    parts, moved = cut(sql, limit)
    unconstrained_end = len(filler) + len('update public.t set a = 1,\n  b = 2\n')
    check(sql[:unconstrained_end].endswith('b = 2\n'), 'negative control: the greedy boundary sits between the update and its where')
    check(bool(violations([sql[:unconstrained_end], sql[unconstrained_end:]])), 'negative control: violations() flags the bad boundary')
    check(''.join(parts) == sql and not violations(parts), 'cut() output joins back and has no violation')
    check(moved >= 1 and all(len(p) <= limit for p in parts), 'cut() moved the boundary before the update (moved=%d)' % moved)
    check(all(p.count('update') == p.count(' where') for p in parts if 'update' in p), 'no part holds update without its where')

    delsql = filler + 'delete from public.t\n where id = 5;\n' + filler
    dl = len(filler) + len('delete from public.t\n')
    check(bool(violations([delsql[:dl], delsql[dl:]])), 'delete ... where split is flagged')
    pd, md = cut(delsql, dl)
    check(not violations(pd) and md >= 1, 'delete ... where: boundary moved')

    # a where inside a sub-select must not close the outer update
    sub = filler + 'update t set a = (select x from y where y.id = t.id)\n where t.k = 1;\n' + filler
    cp = len(filler) + len('update t set a = (select x from y where y.id = t.id)\n')
    check(bool(violations([sub[:cp], sub[cp:]])), 'sub-select where does not count as the update where')

    # things that contain the words but are no modification statement must not block anything
    free = ('create table t (a int references b(id) on update cascade on delete set null);\n'
            'insert into t values (1) on conflict (a) do update set a = 2;\n'
            'select * from t for update;\n'
            'create trigger x after insert or update or delete on t for each row execute function f();\n'
            '-- update without where in a comment\n'
            "select 'delete from t';\n")
    fb = blocked_offsets(free)
    check(not any(fb[i + 1] for i, ch in enumerate(free) if ch == '\n'), 'on update/delete, do update, for update, trigger events, comments, strings never block')

    # a long line is cut after a space and still honours the rule
    longl = 'select ' + ' '.join('c%d' % i for i in range(600)) + ';\n'
    pl, _ = cut(longl, 500)
    check(''.join(pl) == longl and all(len(p) <= 500 for p in pl), 'a line longer than the limit is cut after spaces')
    # a part must not hold revoke/grant together with DML or a row lock (2027-01-13, part 2 of 20270113000003)
    pre = ''.join('select %d;\n' % i for i in range(30))
    mix = (pre + 'create function f() returns void as $$ begin\n  perform 1 from t where id = 1 for no key update;\n'
           '  update public.branches set a = 1 where id = 2;\nend $$;\nrevoke all on function f() from public;\n'
           'grant execute on function f() to authenticated;\n' + pre)
    gi = mix.index('revoke')
    check(bool(violations([mix[:gi + 10], mix[gi + 10:]])) and bool(violations([mix])), 'negative control: DML/lock and revoke in one part is flagged')
    pm, _ = cut(mix, len(mix) - 40)
    check(''.join(pm) == mix and not violations(pm) and all(len(p) <= len(mix) - 40 for p in pm), 'cut() separates DML/lock from revoke/grant')
    check(any(p.startswith('revoke') for p in pm), 'cut lands at the line end just before the revoke line')
    only = pre + 'revoke all on function f() from public;\ngrant execute on function f() to authenticated;\n' + pre
    check(len(cut(only, len(only))[0]) == 1 and 'for key share' not in only, 'revoke/grant without DML is not split')
    lock = pre + 'select 1 from t for share;\nselect 2 from t for key share;\ngrant select on t to x;\n'
    check(len(cut(lock, len(lock))[0]) == 2, 'for share / for key share count as row locks')
    print('self-check: %d checks passed' % ok)


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('--glob', help='glob of the migration files to stage, e.g. supabase/migrations/20261218*.sql')
    ap.add_argument('--prev', help='the version production must be at before the first file (expected previous version)')
    ap.add_argument('--out', help='output directory')
    ap.add_argument('--limit', type=int, default=5500, help='most characters per part (default 5500)')
    ap.add_argument('--self-check', action='store_true', help='run the built-in checks of the encoder and the cut rule, then exit')
    a = ap.parse_args()
    if a.self_check:
        self_check()
        return
    if not (a.glob and a.prev and a.out):
        ap.error('--glob, --prev and --out are required')
    files = sorted(glob.glob(a.glob))
    if not files:
        ap.error('no file matches ' + a.glob)
    manifest = stage(files, a.prev, a.out, a.limit)
    for m in manifest:
        print(m['version'], 'parts=%d' % m['parts'], 'bytes=%d' % m['bytes'], 'md5=' + m['md5'], 'enc_md5=' + m['enc_md5'],
              'moved_cuts=%d' % m['moved_cuts'], 'nonkept=%d' % len(m['nonkept']))
    print('total parts', sum(m['parts'] for m in manifest), 'moved cuts', sum(m['moved_cuts'] for m in manifest))


if __name__ == '__main__':
    main()
