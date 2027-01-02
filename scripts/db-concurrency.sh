#!/usr/bin/env bash
# T003 Task 3: the stock engine under real concurrency (two psql sessions; pgTAP runs in one session and cannot show this).
# Needs a migrated database and LOCAL_DB_URL (the CI local stack). It COMMITS its own fixture company, so run it on a throwaway
# database of its own (CI: the db-concurrency job, apart from the pgTAP job db).
#   1. negative control: two sessions that lock the items [A, B] and [B, A] by hand in that order DO deadlock (40P01);
#   2. private.lock_items with the same two orders: both sessions finish, nothing deadlocks;
#   3. the last piece sold from two sessions at the same moment: no deadlock, the balance ends at -1 and exactly one of the
#      two results carries NEGATIVE_STOCK, and the invariant balance = sum(moves) holds;
#   4. (R18) a move WITHOUT lock_items racing item_upsert(track_batches = true), in both orders: the engine locks the item itself
#      (FOR NO KEY UPDATE), so the move is refused (batch_id/required) or item_upsert is refused (IN_USE has_moves), never both
#      applied. (b) is made deterministic with a fixture trigger that pauses the move after the engine read the item and before it
#      writes anything: without the engine's item lock item_upsert slips in and both are applied (shown red by removing the lock);
#   5. a cost-difference entry racing fiscal_period_close: the move waits for the period lock, then is refused with PERIOD_CLOSED
#      and nothing is written;
#   6. (I-N1) two documents that each insert a row referencing the SAME item (a batch: FOR KEY SHARE on the item) and then call
#      the engine, one without and one with lock_items: both commit, no deadlock (FOR UPDATE on the item row would deadlock them).
#   7. (see below) the opening-balances confidentiality guard under check-then-read races;
#   8. (T003 Task 4) opening stock double submit from two sessions: with one request_id exactly one document is posted and the
#      other session replays it; without a request_id the second session is refused (already_opened); either way one entry,
#      one move, and the inventory ledger equals the stock value.
#   9. (T003 Task EN) allow_negative_stock = false: the last unit sold from two sessions: exactly one sale, the other refused with
#      INSUFFICIENT_STOCK, balance 0 (the check runs under the item lock the engine takes itself).
#  10. (T003 Task 5) stock transfers: (a) two sends of one draft, (b) two receives of one sent transfer, (c) receive vs cancel in both
#      orders, (d) a send vs a sale of the same item with allow_negative_stock = false: one wins, the other is refused
#      (DOCUMENT_NOT_DRAFT / INSUFFICIENT_STOCK), nothing is posted twice, goods_in_transit and the stock ledger tie; (e) one receive
#      request_id used on two different transfers at once: the first receives, the second gets request_id/conflict (never a raw unique
#      violation); (f) (T003 Task AP) one bound approval token spent from two sessions at once: exactly one verify_approval succeeds,
#      the token is consumed and audited once.
#  11. (T003 Task 6) stock counts: (a) two posts of one submitted count, (b) post vs cancel in both orders, (c) a post waiting on a sale
#      that holds the item, made after the counting: the difference does not see it (T014: counted - book), the balance ends at the
#      counted quantity less the sale, (d) two starts of one warehouse on the same item: one wins, the other item_in_open_count, and (g) on disjoint items: both win, (e) a start waiting on an in-flight sale: the snapshot
#      holds the committed balance, (f) one record request_id from two sessions: recorded once, the other replays.
#  12. (T003 Task 7, round 2) stock write-offs: (a) two posts of one draft, (b) one post request_id from two sessions, (c) the last unit
#      posted from two drafts (allow_negative_stock = false), (d) post vs cancel in both orders, (e) two reversals of one posted write-off,
#      (f) a reversal restoring the last unit vs a sale of it, (g) two write-offs of the same two items in opposite line orders with every
#      move paused by a fixture trigger (a real interleaving: it deadlocks without the item locks and the item ordering),
#      (h) (R37 I-1) an edit vs a post of one draft by NON-OWNER members (own session, version n) in both orders: the post wins and posts
#      exactly the version it named (the edit is refused DOCUMENT_NOT_DRAFT), or the edit wins and the post is refused version/stale;
#      (i) the same with a TOKEN: the post wins with the content the approver saw, or the edit wins and the older token is refused
#      (bare INVALID_APPROVER) and stays unused; (R38) a token carries the version the approver saw (reason post-v<n>): issued for version 1 after the edit
#      (X1) or while the edit is uncommitted (X2, an edit that commits late) it is refused on version 2, and so is a token with the unversioned reason post.
#  13. (T003 Task 8) the item import and the catalog writers from two sessions: (a) one import request_id from two sessions: one job, the
#      other session replays it, (b) the same codes without a request_id: the second is refused row by row (duplicate), nothing doubles,
#      (c) an import racing item_upsert for one code (the unique index decides): exactly one item, the loser gets DUPLICATE {field:'code'},
#      (d) two category moves racing into a cycle (A under B, B under A): one wins, the other is refused parent_id/cycle,
#      (e) (R39 I-2) the three-node race: C under B exists, A is moved under C while B is moved under A: the row locks do not meet, only the
#      company-wide category lock stops the second (cycle); shown red by removing the lock (both commit and the tree has a cycle),
#      (f) (R39 m-2) item_upsert into a category racing its deactivation, the item_upsert paused between its check and its insert: the
#      deactivation waits for the row lock the check took and is refused IN_USE has_items (without it the item lands in an inactive category),
#      (g) (R39 round 2, I-A) the item import vs the deactivation of the unit or category it names, in both orders (unit and category).
#  16. (final fix wave, DB I-2) branch scope is judged on the LOCKED row: while the owner moves a draft from branch B2 to the main branch
#      (and holds the row), a B2-only manager posts the write-off and a B2-only storekeeper cancels a write-off draft and a transfer draft.
#      Owner first: the member waits, then is refused BRANCH_OUT_OF_SCOPE and nothing of his is written (the document stays a draft in
#      MAIN). Member first: his post / cancel in B2 wins and the owner's move is refused DOCUMENT_NOT_DRAFT.
#  17. (final fix wave, DB I-1) item_upsert changing an item's base unit vs a write-off save of that item, both orders: the save first (it holds the
#      item FOR KEY SHARE from its read) => item_upsert waits and is refused IN_USE open_documents; item_upsert first (FOR UPDATE) => the save
#      waits, reads the NEW base and refuses 2.5 kilo as fraction_base_qty (shown red by removing the FOR KEY SHARE of the save's item read:
#      the save then stores 2.5 in a whole-only base).
#  18. (final fix wave, M-10 / Task 6 m-1) a count start that is claiming item X (uncommitted) vs a stock_count_record on ANOTHER open
#      count of the same warehouse that creates a lazy line of X: the record waits for the warehouse claim, then is refused
#      item_in_open_count and X is held by one count only; the record re-checks its claim after the insert, so a conflict is never masked
#      by the insert's ON CONFLICT.
#  19. (SV-a, O25 to O28) manual stock vouchers from two sessions: (a) two posts of one draft, (b) one post request_id from two sessions
#      (the second replays), (c) the last unit issued by two drafts with allow_negative_stock = false: one posts, the other INSUFFICIENT_STOCK,
#      (d) post vs cancel in both orders; every case: one entry per posted voucher, the stock moved once, balance = sum(moves) and the gap between
#      the stock value and the inventory ledger unchanged (a voucher posts exactly the engine's amounts).
#  20. (O29 / O30, second commit of SV-a) a warehouse stop racing a posting into the same warehouse: (a) the stop holds the row, an engine receipt (a
#      posting with no open document) arrives: the engine's FOR KEY SHARE waits for the stop, then refuses (warehouse_id/inactive); (b) the receipt
#      first: the stop waits, then IN_USE has_stock; (c) a voucher draft save vs the stop in both orders (the save: warehouse_id/inactive, or the stop: IN_USE open_documents).
#      Never a stopped warehouse with stock, never a draft voucher on a stopped warehouse.
#  21. (T004 Task 2) sales invoices: (a) two posts of one draft (one DOCUMENT_NOT_DRAFT; one entry pair, one move, one number), (b) post vs cancel in
#      both orders, (c) the last unit sold by two drafts with allow_negative_stock = false (one INSUFFICIENT_STOCK, the loser writes nothing), (d) a draft
#      save vs the stop of its warehouse in both orders (open_documents / inactive), (e) branch scope on the locked row: the owner moves a B2 draft to MAIN
#      while the B2 manager posts it, both orders (BRANCH_OUT_OF_SCOPE / DOCUMENT_NOT_DRAFT).
#  23. (T004 Task 4) customer receipts: two receipts naming one invoice (exceeds_open), two naming none (never over-allocated), one request id twice, a receipt vs the cancel of its invoice in both orders; (N6) two receipts naming one non-invoice debit.
#  24. (T004 fix wave 2, E2-I1 / E2-I8) the POS upload: (a) a drawer movement (no item, no terminal row lock: only the advisory lock on the client_uuid can
#      serialise it) sent by two sessions at once: the second waits, then answers 'duplicate'; one movement, no sync_issue (without the advisory lock the
#      second session gets a raw unique violation turned into a false 'rejected' issue); (c) the same with an invoice; (b) two terminals uploading
#      [P1, P2] and [P2, P1] with every invoice insert paused by a fixture trigger (a real interleaving that deadlocks without the batch's up-front item lock):
#      both batches post, nothing deadlocks.
#  25. (T005 Task 4) purchase invoices: (a) two posts of one draft with two request ids: one posts, the other DOCUMENT_NOT_DRAFT; (b) one request id
#      from two sessions of the same user: one posts, the other waits on the request id and replays it (replayed:true); (c) two drafts of one supplier
#      with the same supplier invoice number posted at once: the supplier row lock serializes them, one posts, the other supplier_invoice_no/duplicate.
#      Every case: one entry per posted invoice, the stock received once, balance = sum(moves), the gap stock value - ledger(inventory) unchanged.
#  26. (T005 Task 5) purchase returns: (a) two returns of 3 of the same 5-unit invoice line at once, two request ids: the invoice row lock
#      serializes them, one posts, the other qty/exceeds_invoiced; (b) one request id from two sessions of the same user: one posts, the other waits
#      on the request id and replays it (replayed:true); (c) (review) a supplier credit note (price_credit) on an invoice and a sale of the same
#      item at once, both orders: the item lock queues them, both commit, and the second sees the first (a sale after the credit costs the
#      credited average; a credit after the sale holds the part of the smaller quantity). Every case: one entry per return, the stock left
#      once, balance = sum(moves), the gap stock value - ledger(inventory) unchanged.
#  27. (T005 Task 6, fix round 1 I1) supplier payments: (a) two automatic payments of one supplier at once: the supplier row lock queues them,
#      the invoice is allocated exactly once and the second payment goes on account (never over-allocated); (b) a payment naming an invoice vs
#      the cancel of that invoice, both orders: the payment first makes the cancel IN_USE has_settlements, the cancel first makes the payment
#      not_open; (c) the interleaving that deadlocked before the fix: a session holds the supplier row (as a payment does before allocating)
#      while the cancel arrives; the cancel now waits on the supplier BEFORE locking the invoice, so the payment allocates and the cancel is
#      refused has_settlements (with the old invoice -> supplier order: 40P01). Every case: one entry per posted voucher, the supplier's ledger =
#      posted invoices - posted payments, balance = sum(moves), the ledger gap unchanged.
#  28. (T005 Task 7) HR: (a) the last day of a 1-day leave balance recorded from two sessions on two days: the balance row lock serialises
#      them, one is recorded and the other refused leave/insufficient_balance (used exactly once); (b) one advance request id from two sessions:
#      one advance and one voucher, the second session replays; (c) two advances of one employee at once: both paid (the employee row queues
#      them); (d) (fix round 1, m1) two component sets of one employee at once: the later start wins, the earlier is refused not_latest.
#      Every case: one entry per posted voucher, the employee's 1151 balance = his active advances, every 1151 line names an employee.
#  29. (T005 Task 8) payroll runs from two sessions (lock order: employees -> run -> advances -> installments): (a) an approve holding the
#      employees while attendance for that month arrives: the attendance waits, then is refused day/payroll_approved; (b) attendance and a
#      postponement holding the employee while the approve arrives: the approve waits, then computes the absence and deducts nothing of the
#      postponed installment; (c) two pays of one run at once: one voucher, the other already_paid; (d) two approves of one draft at once: one
#      entry, the other DOCUMENT_NOT_DRAFT; (fix round 1, I1) a fixture trigger pauses a session right after its journal entry is inserted
#      (it holds the branch's journal sequence row): (e) an approve vs the cancel of an advance voucher, (f) a pay vs the cancel of an earlier
#      pay voucher of the same run, each in both orders - both commit (on 7614e90 the cancel-first order deadlocked: the cancel took the
#      sequence row before the advance / run that its trigger locks); (g) (fix round 2, N1) the approve of a correction vs a pay of the
#      corrected run (an overpayment of the employee being paid), both orders - both commit (on fd8f45b the approve-first order
#      deadlocked); the pay absorbs an approved delta, a delta left after the full pay becomes an advance. Every case: one entry per approved run, 2121 = approved net - paid,
#      1151 per employee = the scheduled installments of his active advances, no deadlock.
#  30. (T005 Task 10b, fix round 1 m10) subscription requests from two sessions: (a) two submits of one company at once (different request
#      ids): the company row queues them, one request is pending, the other DUPLICATE pending_exists; (b) two approves of one request at once:
#      one approval, one subscription_events row, one receipt number; the other VALIDATION_FAILED status/not_pending; (c) (T005 Task 10c)
#      two approves of one renewal that uses a company credit: one applied movement, the balance 0 (never below); (d) (10c fix round 1)
#      an approve spending a credit vs the owner's next submit: the submit waits and prices with the balance after it; no deadlock.
#  31. (T007 Task 4, T7-A2) the one correction of a legacy 0% tax's kind from two sessions at once (exempt and zero): the row lock queues
#      them; exactly one commits, the other waits and is refused VALIDATION_FAILED kind/already_corrected; the tax keeps the first kind,
#      one tax_kind_correct audit event; no deadlock.
#  32. one request id from two sessions at once, for every create that takes one: one record, the second answer is the first's replay.
#  33. two colleagues save one draft at once on the version both opened (four draft saves), and two extensions on the end both saw: what a session
#      saw is compared after the lock it waited for, so the second is refused and nothing of the first is replaced.
#  34. (T008-1) cash_checked_post, the warning before a box goes below zero: (a) two payers of one box of 100, 80 each, under entries of two branches
#      (no other lock is common to them): the second waits for the account's lock, then sees the first and is refused with 20 before; (b) the second
#      had confirmed what he was shown (nothing below zero was shown to him): refused all the same, and posts once he confirms the new figure;
#      (c) two entries over the same two boxes, lines in opposite orders, eight times at once: all post, no deadlock; (d) a till's upload of money out
#      of the drawer and a checked payment of the same box at once, both orders: no deadlock, the upload is never refused, and a payment that
#      waited for it sees it.
#  37. (T012) an invoice delivered later: (a) two delivery notes of 6 of a line of 10 at once: one posts, the other qty/exceeds_remaining; (b) one request id
#      from two sessions: one note, the other replays it; (c) the last available units under allow_negative_stock = false, while others are reserved: two
#      sales, immediate and later: one posts, the other INSUFFICIENT_STOCK, and the goods reserved for the first customer are still deliverable; (d) a
#      delivery vs the cancel of the rest, both orders; (e) a delivery vs the cancel of the invoice, both orders; (f) a delivery vs its own reversal, and two
#      reversals of one note. Every case: sold = delivered + cancelled + reserved, balance = sum(moves), V = 1141 - 1143, no gap in the numbers of the notes.
#  38. (T014) a count line and what moves beside it: (a) a save that waits for a sale of the item, and a sale that waits for a save: what was first is in the
#      difference, what was second is not; (b) a save that waits for a till's upload of a sale made before it: seen; (c) a post and a till's upload of a sale made
#      before the counting, both orders: uploaded first it is in the difference, posted first the upload waits, is accepted and raises SALE_BEFORE_COUNT, so it is
#      never lost between the two; (d) a save of [A, B], B being new on the sheet, beside an upload of [B, A], both orders: no deadlock; (e) a save beside a session
#      that wants the item FOR UPDATE, as an item's edit does: no deadlock. Every case: balance = sum(moves).
#  39. (T013) a purchase into two warehouses from two sessions: (a) the second warehouse is stopped beside a save that names it on a line, both orders: what comes
#      second waits and is refused, so no saved purchase names a stopped warehouse; (b) two posts of the same two items, each into the warehouse the other one is
#      not, their lines in opposite orders, twice: all post, no deadlock, the papers' numbers without a gap; (c) the cancel beside a sale from the second
#      warehouse, both orders: a purchase of which something was sold stands with its papers in force, a cancelled one has all its goods and papers back.
#  40. (T013) a purchase received later: (a) two receipt notes of 6 of a line of 10 at once: one posts, the other exceeds_remaining; (b) one request id twice: one
#      note, one answer; (c) a note beside the cancel of its purchase; (d) a note beside the cancel of the note before it, and one note cancelled twice; (e) a note
#      and its cancel beside a sale of the last units; (f) a note beside the post of a count of the item; (g) a note and the post beside the stop of the warehouse;
#      (h) an order edited beside the post of a later purchase of it. Every case: account 1144 = what the lines hold on the way, received = the moves, no deadlock.
#  41. (T013) claims, from two sessions: (a) two claims of 6 of a line of 10; one request id twice; (b) one claim settled twice, whole and in halves; (c) a claim beside a receipt
#      note, both orders; (d) a claim beside the cancel of the one before it, and one claim cancelled twice; (e) an acceptance beside a payment to the supplier (both orders), beside
#      the cancel of the invoice, and beside a goods return of ANOTHER invoice of the branch, both orders, four times: the sequences PRT, journal, CLM are taken in one order;
#      (f) the cancel of a settlement beside a cash refund of its credit note, both orders: never both; (g) a claim beside a sale of the last units that arrived, both orders;
#      (h) goods returned beside the reversal of their receipt note, both orders. Every case: 1144 = the lines, 1156 = the open claims, stock = ledger, no deadlock.
#      (T013 PR 5a, run after 43e, whose expenses they use) on an import: (i) a claim with its freight beside a distribution on the same shipment, both orders: it asks for what was there
#      before it; (j) beside the cancel of the distribution it asks for, both orders: one wins, or it goes without that freight; (k) one request twice, accepted.
#  42. (20270202000005) the first documents of a new year from two tills at one moment: the year is made once, both are posted.
#  43. (T013 PR 4a) import expenses distributed over a shipment: (a) one expense on two shipments at once, whole and in parts, one request id twice, two expenses of one account; (b) a
#      distribution beside the reversal of its expense, both orders; (c) beside a receipt note, a claim, the cancel of the invoice, a sale; (d) one cancelled twice, an edit beside a
#      cancel, two edits of one; (e) beside the close of the period; (f) eight sessions of every document at once. Every case: an expense never beyond its amount, 1144 and 1156 = the
#      lines and claims, each import account = what is left of its expenses, no gap in EXD, no deadlock.
#  44. (T013 PR 4b) an import's expense recorded from the window: (a) the cancel of a supplier's bill beside its distribution, both orders; (b) beside a payment that names it, both orders; (c) one
#      request twice, a bill and a voucher; (d) an account taken out of the import accounts beside a bill on it, both orders; (e) two payments of the last of one bill; (f) a bill beside the close of its
#      period; then eight sessions of all of it at once. Every case: no bill paid above itself, none cancelled under a distribution or a payment, what the list says he is owed = his account, no gap
#      in IEX, no deadlock.
set -uo pipefail
: "${LOCAL_DB_URL:?set LOCAL_DB_URL}"
P=(psql "$LOCAL_DB_URL" -X -q -A -t -v ON_ERROR_STOP=1)
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
# Under GitHub Actions a failed section is also a workflow annotation (the job's annotations are readable where its log is not):
# the section is the message's leading id ("4a: ..." -> "4a"), the message is cut to 1 KB and escaped for workflow commands.
fail() {
  echo "FAIL: $*"
  if [ -n "${GITHUB_ACTIONS:-}" ]; then
    local msg="$*" sec="${*%%:*}"
    [ "${#sec}" -gt 12 ] && sec="section"
    msg="${msg:0:1000}"; msg="${msg//'%'/%25}"; msg="${msg//$'\r'/%0D}"; msg="${msg//$'\n'/%0A}"
    sec="${sec//'%'/%25}"; sec="${sec//:/%3A}"; sec="${sec//,/%2C}"
    echo "::error title=concurrency ${sec}::${msg}"
  fi
  exit 1
}

"${P[@]}" <<'SQL' || fail "fixture"
do $$
declare
  v_o uuid := gen_random_uuid(); r jsonb; v_c uuid; v_b uuid; v_w uuid; v_u uuid; v_p uuid;
begin
  insert into auth.users (id, instance_id, aud, role, email, created_at, updated_at)
  values (v_o, '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'concurrency@x.test', now(), now());
  insert into public.profiles (user_id, full_name) values (v_o, 'concurrency') on conflict (user_id) do nothing;
  perform set_config('request.jwt.claims', jsonb_build_object('sub', v_o::text, 'role', 'authenticated')::text, true);
  r := public.onboarding_create_company(jsonb_build_object('request_id', gen_random_uuid(), 'name', 'Concurrency',
         'branch_name', 'فرع', 'activity_type', 'supermarket'));
  update public.companies set settings = settings - 'allow_negative_stock' where id = (r ->> 'company_id')::uuid;  -- the sections were written for the pre-O37 default (absent = allowed) and set the key where they test it
  perform set_config('request.jwt.claims', '', true);
  v_c := (r ->> 'company_id')::uuid; v_b := (r ->> 'branch_id')::uuid;
  update public.units set allows_fractions = true where company_id = v_c and name_ar in ('حبة', 'كرتونة');  -- O22: the fixtures' quantities are fractional on purpose
  select id into v_w from public.warehouses where company_id = v_c and kind = 'normal';
  select id into v_u from public.units where company_id = v_c and name_ar = 'حبة';
  select id into v_p from public.fiscal_periods
   where company_id = v_c and start_date <= (now() at time zone 'Africa/Khartoum')::date and end_date >= (now() at time zone 'Africa/Khartoum')::date;
  insert into public.items (id, company_id, code, name_ar, base_unit_id) values
    ('00000000-0000-0000-0000-00000000000a', v_c, 'A', 'A', v_u), ('00000000-0000-0000-0000-00000000000b', v_c, 'B', 'B', v_u),
    ('00000000-0000-0000-0000-0000000000a1', v_c, 'R1', 'R1', v_u), ('00000000-0000-0000-0000-0000000000a2', v_c, 'R2', 'R2', v_u),
    ('00000000-0000-0000-0000-0000000000a3', v_c, 'NEG', 'NEG', v_u),
    ('00000000-0000-0000-0000-0000000000a4', v_c, 'D1', 'D1', v_u), ('00000000-0000-0000-0000-0000000000a5', v_c, 'D2', 'D2', v_u);
  perform private.apply_stock_move(v_c, v_b, v_w, '00000000-0000-0000-0000-00000000000a', null, 1, 10, 'purchase_receipt', 'fixture', gen_random_uuid(), null, now());
  perform private.apply_stock_move(v_c, v_b, v_w, '00000000-0000-0000-0000-00000000000b', null, 5, 10, 'purchase_receipt', 'fixture', gen_random_uuid(), null, now());
  perform private.apply_stock_move(v_c, v_b, v_w, '00000000-0000-0000-0000-0000000000a3', null, 10, 100, 'purchase_receipt', 'fixture', gen_random_uuid(), null, now());
  perform private.apply_stock_move(v_c, v_b, v_w, '00000000-0000-0000-0000-0000000000a3', null, -15, null, 'sale', 'fixture', gen_random_uuid(), null, now());
  drop table if exists public.zz_concurrency;
  create table public.zz_concurrency (company uuid, branch uuid, wh uuid, owner uuid, period uuid);
  insert into public.zz_concurrency values (v_c, v_b, v_w, v_o, v_p);
  -- a fixture hook: with the GUC zz.pause = '1' the first cost-row insert of a move sleeps (after the engine read the item,
  -- before it wrote anything)
  create or replace function public.zz_pause() returns trigger language plpgsql as $f$
  begin
    if current_setting('zz.pause', true) = '1' then perform pg_sleep(1.5); end if;
    return new;
  end $f$;
  drop trigger if exists zz_pause on public.item_costs;
  create trigger zz_pause before insert on public.item_costs for each row execute function public.zz_pause();
end $$;
SQL
read -r C B W O PER < <("${P[@]}" -F ' ' -c "select company, branch, wh, owner, period from public.zz_concurrency")
CLAIMS="select set_config('request.jwt.claims', '{\"sub\":\"$O\",\"role\":\"authenticated\"}', true);"
A=00000000-0000-0000-0000-00000000000a
BB=00000000-0000-0000-0000-00000000000b

# ---------------------------------------------------------------- 1. negative control: hand locks in opposite order deadlock
"${P[@]}" -c "begin; select 1 from public.items where id = '$A' for update; select pg_sleep(1.5); select 1 from public.items where id = '$BB' for update; commit;" >"$T/n1.out" 2>"$T/n1.err" & p1=$!
"${P[@]}" -c "begin; select 1 from public.items where id = '$BB' for update; select pg_sleep(1.5); select 1 from public.items where id = '$A' for update; commit;" >"$T/n2.out" 2>"$T/n2.err" & p2=$!
wait $p1; r1=$?; wait $p2; r2=$?
if [ $((r1 + r2)) -eq 0 ] || ! cat "$T/n1.err" "$T/n2.err" | grep -q "deadlock detected"; then
  fail "negative control: expected one of the two opposite-order sessions to die with a deadlock (exit $r1/$r2)"
fi
echo "ok - control: items locked by hand in opposite orders deadlock (as expected)"

# ---------------------------------------------------------------- 2. lock_items: [A,B] and [B,A]
mv_sql() { # item
  echo "select private.apply_stock_move('$C', '$B', '$W', '$1', null, -1, null, 'sale', 'conc', gen_random_uuid(), null, now())::text;"
}
"${P[@]}" -c "begin; select private.lock_items(array['$A', '$BB']::uuid[]); select pg_sleep(1.5); $(mv_sql $A) $(mv_sql $BB) commit;" >"$T/l1.out" 2>"$T/l1.err" & p1=$!
sleep 0.4
"${P[@]}" -c "begin; select private.lock_items(array['$BB', '$A']::uuid[]); select pg_sleep(0.2); $(mv_sql $BB) $(mv_sql $A) commit;" >"$T/l2.out" 2>"$T/l2.err" & p2=$!
wait $p1; r1=$?; wait $p2; r2=$?
[ $r1 -eq 0 ] && [ $r2 -eq 0 ] || fail "lock_items [A,B] / [B,A]: a session failed: $(cat "$T/l1.err" "$T/l2.err")"
echo "ok - lock_items [A,B] and [B,A]: both finished, no deadlock"

# ---------------------------------------------------------------- 3. the last piece from two devices
# item A holds 1 - 1 (session 1 above) - 1 (session 2 above) = -1; reset it to exactly 1 with a receipt of 2 first
"${P[@]}" -c "select private.apply_stock_move('$C', '$B', '$W', '$A', null, 2, 10, 'purchase_receipt', 'fixture', gen_random_uuid(), null, now());" >/dev/null || fail "refill"
before=$("${P[@]}" -c "select coalesce(sum(qty), 0) from public.stock_balances where item_id = '$A'")
[ "$before" = "1.000000" ] || fail "expected a balance of 1 before the race, got $before"
for n in 1 2; do
  "${P[@]}" -c "begin; select private.lock_items(array['$A']::uuid[]); select pg_sleep(1); $(mv_sql $A) commit;" >"$T/s$n.out" 2>"$T/s$n.err" &
  eval "p$n=\$!"
  sleep 0.3
done
wait $p1; r1=$?; wait $p2; r2=$?
[ $r1 -eq 0 ] && [ $r2 -eq 0 ] || fail "last piece: a session failed: $(cat "$T/s1.err" "$T/s2.err")"
after=$("${P[@]}" -c "select sum(qty) from public.stock_balances where item_id = '$A'")
[ "$after" = "-1.000000" ] || fail "last piece: the balance should end at -1, got $after"
neg=$(cat "$T/s1.out" "$T/s2.out" | grep -c NEGATIVE_STOCK || true)
[ "$neg" = "1" ] || fail "last piece: exactly one result should carry NEGATIVE_STOCK, got $neg"
bad=$("${P[@]}" -c "select count(*) from (select item_id, warehouse_id, batch_id, sum(qty) from public.stock_moves group by 1, 2, 3
                     except select item_id, warehouse_id, batch_id, qty from public.stock_balances) x")
[ "$bad" = "0" ] || fail "balance != sum(moves) after the race"
echo "ok - last piece sold from two sessions: balance -1, one NEGATIVE_STOCK warning, no deadlock, balance = sum(moves)"

# ---------------------------------------------------------------- 4. R18: the engine locks the item itself
R1=00000000-0000-0000-0000-0000000000a1
R2=00000000-0000-0000-0000-0000000000a2
mv_in() { echo "select private.apply_stock_move('$C', '$B', '$W', '$1', null, 5, 10, 'purchase_receipt', 'conc', gen_random_uuid(), null, now())::text;"; }
# 4a. item_upsert(track_batches = true) first and slow; a batch-less move (no lock_items) starts behind it
"${P[@]}" -c "begin; $CLAIMS select public.item_upsert('$C', '{\"id\":\"$R1\",\"track_batches\":true}'::jsonb)::text; select pg_sleep(1.5); commit;" >"$T/u1.out" 2>"$T/u1.err" & p1=$!
sleep 0.5
"${P[@]}" -c "begin; $(mv_in $R1) commit;" >"$T/u2.out" 2>"$T/u2.err" & p2=$!
wait $p1; r1=$?; wait $p2; r2=$?
[ $r1 -eq 0 ] || fail "4a: item_upsert failed: $(cat "$T/u1.err")"
[ $r2 -ne 0 ] && grep -q "VALIDATION_FAILED" "$T/u2.err" && grep -q "required" "$T/u2.err" || fail "4a: the batch-less move should be refused with batch_id/required, got: $(cat "$T/u2.out" "$T/u2.err")"
[ "$("${P[@]}" -c "select count(*) from public.stock_moves where item_id = '$R1'")" = "0" ] || fail "4a: a move was written for a batch-tracked item without a batch"
echo "ok - R18 (a): item_upsert(track_batches) first: the move without lock_items is refused (batch_id/required), nothing written"
# 4b. a move first, paused by the fixture hook after the engine read the item and before it wrote anything;
# item_upsert(track_batches = true) starts behind it
"${P[@]}" -c "begin; set local zz.pause = '1'; $(mv_in $R2) commit;" >"$T/v1.out" 2>"$T/v1.err" & p1=$!
sleep 0.5
"${P[@]}" -c "begin; $CLAIMS select public.item_upsert('$C', '{\"id\":\"$R2\",\"track_batches\":true}'::jsonb)::text; commit;" >"$T/v2.out" 2>"$T/v2.err" & p2=$!
wait $p1; r1=$?; wait $p2; r2=$?
[ $r1 -eq 0 ] || fail "4b: the move failed: $(cat "$T/v1.err")"
[ $r2 -ne 0 ] && grep -q "IN_USE" "$T/v2.err" || fail "4b: item_upsert should be refused with IN_USE, got: $(cat "$T/v2.out" "$T/v2.err")"
[ "$("${P[@]}" -c "select track_batches from public.items where id = '$R2'")" = "f" ] || fail "4b: track_batches changed under a move"
echo "ok - R18 (b): a move first: item_upsert(track_batches) is refused (IN_USE has_moves)"

# ---------------------------------------------------------------- 5. a cost-difference entry racing fiscal_period_close
NEG=00000000-0000-0000-0000-0000000000a3
moves_before=$("${P[@]}" -c "select count(*) from public.stock_moves where item_id = '$NEG'")
"${P[@]}" -c "begin; $CLAIMS select public.fiscal_period_close('$C', '$PER')::text; select pg_sleep(1.5); commit;" >"$T/c1.out" 2>"$T/c1.err" & p1=$!
sleep 0.5
"${P[@]}" -c "begin; select private.apply_stock_move('$C', '$B', '$W', '$NEG', null, 10, 130, 'purchase_receipt', 'conc', gen_random_uuid(), null, now())::text; commit;" >"$T/c2.out" 2>"$T/c2.err" & p2=$!
wait $p1; r1=$?; wait $p2; r2=$?
[ $r1 -eq 0 ] || fail "5: fiscal_period_close failed: $(cat "$T/c1.err")"
[ $r2 -ne 0 ] && grep -q "PERIOD_CLOSED" "$T/c2.err" || fail "5: the move should be refused with PERIOD_CLOSED once the period closes, got: $(cat "$T/c2.out" "$T/c2.err")"
[ "$("${P[@]}" -c "select count(*) from public.stock_moves where item_id = '$NEG'")" = "$moves_before" ] || fail "5: a move was written after PERIOD_CLOSED"
[ "$("${P[@]}" -c "select sum(qty) from public.stock_balances where item_id = '$NEG'")" = "-5.000000" ] || fail "5: the balance changed"
echo "ok - period lock: a cost-difference entry waiting behind fiscal_period_close is refused with PERIOD_CLOSED, nothing written"

# ---------------------------------------------------------------- 6. documents that insert an item-referencing row first (I-N1)
D1=00000000-0000-0000-0000-0000000000a4
D2=00000000-0000-0000-0000-0000000000a5
mv_d() { echo "select private.apply_stock_move('$C', '$B', '$W', '$1', null, 5, 10, 'purchase_receipt', 'conc', gen_random_uuid(), null, now())::text;"; }
ins_batch() { echo "insert into public.batches (company_id, item_id, batch_no) values ('$C', '$1', '$2');"; }
# 6a. both without lock_items
"${P[@]}" -c "begin; $(ins_batch $D1 X1) select pg_sleep(1.5); $(mv_d $D1) commit;" >"$T/d1.out" 2>"$T/d1.err" & p1=$!
sleep 0.4
"${P[@]}" -c "begin; $(ins_batch $D1 X2) select pg_sleep(0.3); $(mv_d $D1) commit;" >"$T/d2.out" 2>"$T/d2.err" & p2=$!
wait $p1; r1=$?; wait $p2; r2=$?
[ $r1 -eq 0 ] && [ $r2 -eq 0 ] || fail "6a: two documents that insert a batch of the same item and then call the engine must both commit: $(cat "$T/d1.err" "$T/d2.err")"
[ "$("${P[@]}" -c "select count(*) from public.stock_moves where item_id = '$D1'")" = "2" ] || fail "6a: expected 2 moves"
# 6b. both with lock_items after the insert
"${P[@]}" -c "begin; $(ins_batch $D2 X1) select pg_sleep(1.5); select private.lock_items(array['$D2']::uuid[]); $(mv_d $D2) commit;" >"$T/e1.out" 2>"$T/e1.err" & p1=$!
sleep 0.4
"${P[@]}" -c "begin; $(ins_batch $D2 X2) select pg_sleep(0.3); select private.lock_items(array['$D2']::uuid[]); $(mv_d $D2) commit;" >"$T/e2.out" 2>"$T/e2.err" & p2=$!
wait $p1; r1=$?; wait $p2; r2=$?
[ $r1 -eq 0 ] && [ $r2 -eq 0 ] || fail "6b: same with lock_items: both must commit: $(cat "$T/e1.err" "$T/e2.err")"
[ "$("${P[@]}" -c "select count(*) from public.stock_moves where item_id = '$D2'")" = "2" ] || fail "6b: expected 2 moves"
echo "ok - I-N1: two documents that insert a batch of the same item and then call the engine (with and without lock_items) both commit, no deadlock"

# ---------------------------------------------------------------- 7. (re-review I-N1) cost confidentiality of the opening balances: check-then-read
# A member whose inventory.cost.view was revoked must never get the 3214 balance once a restricted entry (cost line + 3214 line, the
# shape of Task 4's opening stock) is committed. The R21 guard of opening_balances_validate / apply runs first and again right before
# the amount-bearing answer; apply also takes the opening advisory lock before the first guard. Deterministic: a fixture hook makes
# private.round_money (called per opening row, between the first guard and the 3214 reads) sleep when zz.pause_open = 1, and session
# A commits the restricted entry inside that window (7a validate, 7c apply) or while holding the opening lock (7b apply).
"${P[@]}" <<'SQL' || fail "7 fixture"
do $$
declare
  v_tag text; v_o uuid; v_e uuid; r jsonb; v_c uuid; v_b uuid;
begin
  drop table if exists public.zz_open;
  create table public.zz_open (tag text, company uuid, branch uuid, owner uuid, ext uuid);
  foreach v_tag in array array['v', 'b', 'c', 'd'] loop
    v_o := gen_random_uuid(); v_e := gen_random_uuid();
    insert into auth.users (id, instance_id, aud, role, email, created_at, updated_at) values
      (v_o, '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'zzo-' || v_tag || '@x.test', now(), now()),
      (v_e, '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'zze-' || v_tag || '@x.test', now(), now());
    insert into public.profiles (user_id, full_name) values (v_o, 'o'), (v_e, 'e') on conflict (user_id) do nothing;
    perform set_config('request.jwt.claims', jsonb_build_object('sub', v_o::text, 'role', 'authenticated')::text, true);
    r := public.onboarding_create_company(jsonb_build_object('request_id', gen_random_uuid(), 'name', 'Open ' || v_tag, 'branch_name', 'فرع', 'activity_type', 'supermarket'));
    update public.companies set settings = settings - 'allow_negative_stock' where id = (r ->> 'company_id')::uuid;  -- the sections were written for the pre-O37 default (absent = allowed) and set the key where they test it
    v_c := (r ->> 'company_id')::uuid; v_b := (r ->> 'branch_id')::uuid;
    update public.units set allows_fractions = true where company_id = v_c and name_ar in ('حبة', 'كرتونة');  -- O22: the fixtures' quantities are fractional on purpose
    insert into public.company_members (company_id, user_id, role, all_branches, status) values (v_c, v_e, 'external_accountant', true, 'active');
    perform public.role_override_set(v_c, 'external_accountant', 'inventory.cost.view', false);
    perform set_config('request.jwt.claims', '', true);
    insert into public.zz_open values (v_tag, v_c, v_b, v_o, v_e);
  end loop;
  -- the hook: one sleep per opening row while zz.pause_open = 1
  create or replace function private.round_money(p_value numeric, p_scale int default 2) returns numeric
  language plpgsql immutable set search_path = '' as $f$
  begin
    if current_setting('zz.pause_open', true) = '1' then perform pg_sleep(2); end if;
    return round(p_value, p_scale);
  end $f$;
  -- the second hook (7d): the 2nd call of private.is_member in a session that sets zz.pause_guard = 1 sleeps. In the batch form of
  -- opening_balances_validate the 1st call is the first guard and the 2nd is the final guard, so the sleep sits INSIDE the final
  -- guard: its snapshot is taken, the restricted entry commits, then the guard answers from the old snapshot and the call goes on.
  create or replace function private.is_member(p_company uuid) returns boolean
  language plpgsql stable security definer set search_path = '' as $f$
  declare v_n int;
  begin
    if current_setting('zz.pause_guard', true) = '1' then
      v_n := coalesce(nullif(current_setting('zz.ism', true), '')::int, 0) + 1;
      perform set_config('zz.ism', v_n::text, false);
      if v_n = 2 then perform pg_sleep(2); end if;
    end if;
    return exists (select 1 from public.company_members m
                    where m.company_id = p_company and m.user_id = auth.uid() and m.status = 'active');
  end $f$;
end $$;
SQL
open_vars() { read -r OC OB OO OE < <("${P[@]}" -F ' ' -c "select company, branch, owner, ext from public.zz_open where tag = '$1'"); }
RESTRICTED_ENTRY() { # posts Dr 5111 / Cr 3214 (the shape of an opening stock entry) as a committed, restricted entry
  echo "select private.post_journal('$OC', '$OB', (now() at time zone 'Africa/Khartoum')::date, 'opening_stock', gen_random_uuid(), 'x', jsonb_build_array(
    jsonb_build_object('account_id', (select id from public.accounts where company_id = '$OC' and system_key = 'cogs'), 'debit', 515151),
    jsonb_build_object('account_id', (select id from public.accounts where company_id = '$OC' and system_key = 'opening_balance'), 'credit', 515151)))::text;"
}
EXT_CLAIMS() { echo "select set_config('request.jwt.claims', '{\"sub\":\"$OE\",\"role\":\"authenticated\"}', true);"; }
OWN_CLAIMS() { echo "select set_config('request.jwt.claims', '{\"sub\":\"$OO\",\"role\":\"authenticated\"}', true);"; }
BATCH() { echo "'{\"import_id\":\"$1\",\"batch_no\":1,\"batch_count\":1,\"rows\":[{\"account_code\":\"1111\",\"debit\":5}]}'::jsonb"; }

# 7a. validate: the restricted entry commits while opening_rows runs
open_vars v
"${P[@]}" -c "begin; $(OWN_CLAIMS) select pg_sleep(0.6); $(RESTRICTED_ENTRY) commit;" >"$T/f1.out" 2>"$T/f1.err" & p1=$!
"${P[@]}" -c "select set_config('zz.pause_open', '1', false); $(EXT_CLAIMS) select public.opening_balances_validate('$OC', $(BATCH $(cat /proc/sys/kernel/random/uuid)))::text;" >"$T/f2.out" 2>"$T/f2.err" & p2=$!
wait $p1; r1=$?; wait $p2; r2=$?
[ $r1 -eq 0 ] || fail "7a: the owner's restricted entry failed: $(cat "$T/f1.err")"
if [ $r2 -eq 0 ] || ! grep -q cost_restricted "$T/f2.err" || grep -q 515151 "$T/f2.out" "$T/f2.err"; then
  fail "7a: validate must be refused with cost_restricted when the restricted entry commits during the call, got: $(cat "$T/f2.out" "$T/f2.err")"
fi
echo "ok - 7a: validate re-checks the guard before answering: a restricted opening entry that commits mid-call is refused, no figure returned"

# 7b. apply: the restricted entry is committed by a session that holds the opening lock while apply waits for it
open_vars b
"${P[@]}" -c "begin; $(OWN_CLAIMS) select pg_advisory_xact_lock(hashtextextended('opening:$OC', 0)); $(RESTRICTED_ENTRY) select pg_sleep(1.5); commit;" >"$T/g1.out" 2>"$T/g1.err" & p1=$!
sleep 0.5
"${P[@]}" -c "$(EXT_CLAIMS) select public.opening_balances_apply('$OC', $(BATCH $(cat /proc/sys/kernel/random/uuid)))::text;" >"$T/g2.out" 2>"$T/g2.err" & p2=$!
wait $p1; r1=$?; wait $p2; r2=$?
[ $r1 -eq 0 ] || fail "7b: the owner's restricted entry failed: $(cat "$T/g1.err")"
if [ $r2 -eq 0 ] || ! grep -q cost_restricted "$T/g2.err" || grep -q 515151 "$T/g2.out" "$T/g2.err"; then
  fail "7b: apply must be refused with cost_restricted after waiting for the opening lock, got: $(cat "$T/g2.out" "$T/g2.err")"
fi
[ "$("${P[@]}" -c "select count(*) from public.opening_import_batches where company_id = '$OC'")" = "0" ] || fail "7b: a batch (and its result) was stored"
[ "$("${P[@]}" -c "select count(*) from public.journal_entries where company_id = '$OC' and source_type = 'opening'")" = "0" ] || fail "7b: an opening entry was posted"
echo "ok - 7b: apply takes the opening lock before its guard: refused with cost_restricted, nothing stored"

# 7c. apply: the entry commits while apply works (no lock involved): the last guard refuses and rolls everything back
open_vars c
"${P[@]}" -c "begin; $(OWN_CLAIMS) select pg_sleep(0.6); $(RESTRICTED_ENTRY) commit;" >"$T/h1.out" 2>"$T/h1.err" & p1=$!
"${P[@]}" -c "select set_config('zz.pause_open', '1', false); $(EXT_CLAIMS) select public.opening_balances_apply('$OC', $(BATCH $(cat /proc/sys/kernel/random/uuid)))::text;" >"$T/h2.out" 2>"$T/h2.err" & p2=$!
wait $p1; r1=$?; wait $p2; r2=$?
[ $r1 -eq 0 ] || fail "7c: the owner's restricted entry failed: $(cat "$T/h1.err")"
if [ $r2 -eq 0 ] || ! grep -q cost_restricted "$T/h2.err" || grep -q 515151 "$T/h2.out" "$T/h2.err"; then
  fail "7c: apply must be refused with cost_restricted when the restricted entry commits during the call, got: $(cat "$T/h2.out" "$T/h2.err")"
fi
[ "$("${P[@]}" -c "select count(*) from public.opening_import_batches where company_id = '$OC'")" = "0" ] || fail "7c: a batch result was stored"
[ "$("${P[@]}" -c "select count(*) from public.journal_entries where company_id = '$OC' and source_type = 'opening'")" = "0" ] || fail "7c: an opening entry was left behind"
[ "$("${P[@]}" -c "select count(*) from audit.log where company_id = '$OC' and action = 'opening_apply'")" = "0" ] || fail "7c: an opening_apply audit event was left behind"
echo "ok - 7c: apply's last guard refuses and rolls back the posted entry, the stored batch result and the audit event"

# 7d. (re-review 2, I-N1b) validate, batch form: the restricted entry commits INSIDE the final guard (the hook above sleeps in its
# 2nd private.is_member call). Every amount is read into a variable before the guard, so the answer holds the pre-commit figure (0 here)
# and never the restricted one; the call must not read journal_lines in a statement that runs after the guard.
open_vars d
"${P[@]}" -c "begin; $(OWN_CLAIMS) select pg_sleep(0.8); $(RESTRICTED_ENTRY) commit;" >"$T/i1.out" 2>"$T/i1.err" & p1=$!
"${P[@]}" -c "select set_config('zz.pause_guard', '1', false); select set_config('zz.ism', '0', false); $(EXT_CLAIMS) select public.opening_balances_validate('$OC', $(BATCH $(cat /proc/sys/kernel/random/uuid)))::text;" >"$T/i2.out" 2>"$T/i2.err" & p2=$!
wait $p1; r1=$?; wait $p2; r2=$?
[ $r1 -eq 0 ] || fail "7d: the owner's restricted entry failed: $(cat "$T/i1.err")"
if grep -q 515151 "$T/i2.out" "$T/i2.err"; then
  fail "7d: validate (batch form) returned the restricted amount when the entry committed inside its final guard: $(cat "$T/i2.out" "$T/i2.err")"
fi
[ $r2 -eq 0 ] || grep -q cost_restricted "$T/i2.err" || fail "7d: unexpected failure: $(cat "$T/i2.err")"
echo "ok - 7d: validate (batch form) reads every amount before its final guard: a restricted entry that commits inside the guard reaches no answer"

# restore what section 7 replaced (the database is throwaway, but a re-run must start from the shipped code)
"${P[@]}" <<'SQL' || fail "7 restore"
create or replace function private.round_money(p_value numeric, p_scale int default 2) returns numeric
  language sql immutable set search_path = '' as $f$ select round(p_value, p_scale) $f$;
create or replace function private.is_member(p_company uuid) returns boolean
  language sql stable security definer set search_path = '' as $f$
  select exists (
    select 1 from public.company_members m
     where m.company_id = p_company and m.user_id = auth.uid() and m.status = 'active');
$f$;
SQL
echo "ok - 7: the fixture hooks (private.round_money, private.is_member) are restored to the shipped bodies"

# ---------------------------------------------------------------- 8. opening stock: a double click from two sessions
"${P[@]}" <<'SQL' || fail "8 fixture"
do $$
declare
  v_o uuid := gen_random_uuid(); r jsonb; v_c uuid; v_b uuid; v_u uuid;
begin
  insert into auth.users (id, instance_id, aud, role, email, created_at, updated_at)
  values (v_o, '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'zzos@x.test', now(), now());
  insert into public.profiles (user_id, full_name) values (v_o, 'os') on conflict (user_id) do nothing;
  perform set_config('request.jwt.claims', jsonb_build_object('sub', v_o::text, 'role', 'authenticated')::text, true);
  r := public.onboarding_create_company(jsonb_build_object('request_id', gen_random_uuid(), 'name', 'OS', 'branch_name', 'فرع', 'activity_type', 'supermarket'));
  update public.companies set settings = settings - 'allow_negative_stock' where id = (r ->> 'company_id')::uuid;  -- the sections were written for the pre-O37 default (absent = allowed) and set the key where they test it
  perform set_config('request.jwt.claims', '', true);
  v_c := (r ->> 'company_id')::uuid; v_b := (r ->> 'branch_id')::uuid;
  update public.units set allows_fractions = true where company_id = v_c and name_ar in ('حبة', 'كرتونة');  -- O22: the fixtures' quantities are fractional on purpose
  select id into v_u from public.units where company_id = v_c and name_ar = 'حبة';
  insert into public.items (company_id, code, name_ar, base_unit_id) values (v_c, 'OS1', 'OS1', v_u), (v_c, 'OS2', 'OS2', v_u), (v_c, 'OS3', 'OS3', v_u), (v_c, 'OS4', 'OS4', v_u);
  insert into public.item_units (company_id, item_id, unit_id, factor)
    select v_c, i.id, v_u, 1 from public.items i where i.company_id = v_c and i.code in ('OS1', 'OS2', 'OS3', 'OS4');
  drop table if exists public.zz_os;
  create table public.zz_os (company uuid, owner uuid, wh text);
  insert into public.zz_os select v_c, v_o, (select code from public.warehouses where company_id = v_c and kind = 'normal');
end $$;
SQL
read -r SC SO SW < <("${P[@]}" -F ' ' -c "select company, owner, wh from public.zz_os")
SCLAIMS="select set_config('request.jwt.claims', '{\"sub\":\"$SO\",\"role\":\"authenticated\"}', true);"
SROWS="jsonb_build_array(jsonb_build_object('warehouse_code','$SW','item_code','OS1','unit','حبة','qty',7.25,'unit_cost',3.3333), jsonb_build_object('warehouse_code','$SW','item_code','OS2','unit','حبة','qty',3,'unit_cost',1.1))"
SROWS2="jsonb_build_array(jsonb_build_object('warehouse_code','$SW','item_code','OS3','unit','حبة','qty',2.5,'unit_cost',9.99), jsonb_build_object('warehouse_code','$SW','item_code','OS4','unit','حبة','qty',11,'unit_cost',0.37))"
os_ties() { # $1 label, $2 documents (= entries), $3 moves: ledger of inventory = sum of stock values
  [ "$("${P[@]}" -c "select (select coalesce(sum(l.debit - l.credit), 0) from public.journal_lines l join public.accounts a on a.company_id = l.company_id and a.id = l.account_id where l.company_id = '$SC' and a.system_key = 'inventory') = (select coalesce(sum(stock_value_base), 0) from public.item_costs where company_id = '$SC')")" = "t" ] || fail "$1: ledger(inventory) != sum(stock_value_base)"
  [ "$("${P[@]}" -c "select count(*) from public.journal_entries where company_id = '$SC' and source_type = 'opening_stock'")" = "$2" ] || fail "$1: expected $2 opening_stock entries"
  [ "$("${P[@]}" -c "select count(*) from public.stock_moves where company_id = '$SC' and move_type = 'opening'")" = "$3" ] || fail "$1: expected $3 opening moves"
  [ "$("${P[@]}" -c "select count(*) from public.stock_openings where company_id = '$SC'")" = "$2" ] || fail "$1: expected $2 documents"
}
# 8a. the same request_id from two sessions at once: the first holds the opening lock (a sleep after the call), the second replays it
REQ=$(cat /proc/sys/kernel/random/uuid)
"${P[@]}" -c "begin; $SCLAIMS select public.opening_stock_apply('$SC', jsonb_build_object('request_id','$REQ','rows',$SROWS))::text; select pg_sleep(1.5); commit;" >"$T/o1.out" 2>"$T/o1.err" & p1=$!
sleep 0.4
"${P[@]}" -c "begin; $SCLAIMS select public.opening_stock_apply('$SC', jsonb_build_object('request_id','$REQ','rows',$SROWS))::text; commit;" >"$T/o2.out" 2>"$T/o2.err" & p2=$!
wait $p1; r1=$?; wait $p2; r2=$?
[ $r1 -eq 0 ] && [ $r2 -eq 0 ] || fail "8a: a session failed: $(cat "$T/o1.err" "$T/o2.err")"
grep -q '"replayed": true' "$T/o2.out" || fail "8a: the second session should replay the first, got: $(cat "$T/o2.out")"
grep -q replayed "$T/o1.out" && fail "8a: the first session must not be a replay"
os_ties "8a" 1 2
echo "ok - 8a: opening stock, same request_id from two sessions: one document, the other session replays it, the ledger ties"
# 8b. the same rows without a request_id: the second session waits for the opening lock, then sees the keys opened and is refused
"${P[@]}" -c "begin; $SCLAIMS select public.opening_stock_apply('$SC', $SROWS2)::text; select pg_sleep(1.5); commit;" >"$T/q1.out" 2>"$T/q1.err" & p1=$!
sleep 0.4
"${P[@]}" -c "begin; $SCLAIMS select public.opening_stock_apply('$SC', $SROWS2)::text; commit;" >"$T/q2.out" 2>"$T/q2.err" & p2=$!
wait $p1; r1=$?; wait $p2; r2=$?
[ $r1 -ne 0 ] && [ $r2 -ne 0 ] && fail "8b: both sessions failed"
[ $((r1 + r2)) -ne 0 ] || fail "8b: the second submit of the same rows must be refused (already_opened), both succeeded"
cat "$T/q1.err" "$T/q2.err" | grep -q already_opened || fail "8b: the refusal should be already_opened: $(cat "$T/q1.err" "$T/q2.err")"
os_ties "8b" 2 4
echo "ok - 8b: opening stock, same rows from two sessions without a request_id: one is refused (already_opened), nothing posted twice, the ledger ties"
# 8c. undo of the first document against a new apply of the same keys: both take the opening lock first, so the apply waits, then finds the keys free
DOC1=$("${P[@]}" -c "select id from public.stock_openings where company_id = '$SC' order by created_at limit 1")
"${P[@]}" -c "begin; $SCLAIMS select public.opening_stock_undo('$SC', '$DOC1', 'تصحيح')::text; select pg_sleep(1.5); commit;" >"$T/u1.out" 2>"$T/u1.err" & p1=$!
sleep 0.4
"${P[@]}" -c "begin; $SCLAIMS select public.opening_stock_apply('$SC', $SROWS)::text; commit;" >"$T/u2.out" 2>"$T/u2.err" & p2=$!
wait $p1; r1=$?; wait $p2; r2=$?
[ $r1 -eq 0 ] && [ $r2 -eq 0 ] || fail "8c: a session failed: $(cat "$T/u1.err" "$T/u2.err")"
grep -q '"status": "undone"' "$T/u1.out" || fail "8c: the undo should report undone, got: $(cat "$T/u1.out")"
[ "$("${P[@]}" -c "select status from public.stock_openings where id = '$DOC1'")" = "undone" ] || fail "8c: the first document should be undone"
[ "$("${P[@]}" -c "select count(*) from public.stock_openings where company_id = '$SC' and status = 'posted'")" = "2" ] || fail "8c: expected 2 posted documents (the re-opened keys and 8b's)"
[ "$("${P[@]}" -c "select count(*) from public.stock_moves where company_id = '$SC' and move_type = 'opening_reversal'")" = "2" ] || fail "8c: expected 2 reversal moves"
os_ties "8c" 3 6
echo "ok - 8c: opening stock, undo and a re-apply of the same keys from two sessions: the apply waits for the undo, then opens the keys again, the ledger ties"
# 8d. two undos of the same document at once: one succeeds, the other gets DOCUMENT_NOT_DRAFT, the reversal is posted once
DOC3=$("${P[@]}" -c "select id from public.stock_openings where company_id = '$SC' and status = 'posted' order by created_at desc limit 1")
"${P[@]}" -c "begin; $SCLAIMS select public.opening_stock_undo('$SC', '$DOC3', 'a')::text; select pg_sleep(1.5); commit;" >"$T/d1.out" 2>"$T/d1.err" & p1=$!
sleep 0.4
"${P[@]}" -c "begin; $SCLAIMS select public.opening_stock_undo('$SC', '$DOC3', 'b')::text; commit;" >"$T/d2.out" 2>"$T/d2.err" & p2=$!
wait $p1; r1=$?; wait $p2; r2=$?
[ $r1 -eq 0 ] || fail "8d: the first undo failed: $(cat "$T/d1.err")"
[ $r2 -ne 0 ] || fail "8d: the second undo must be refused"
grep -q DOCUMENT_NOT_DRAFT "$T/d2.err" || fail "8d: the refusal should be DOCUMENT_NOT_DRAFT: $(cat "$T/d2.err")"
[ "$("${P[@]}" -c "select count(*) from public.stock_moves where company_id = '$SC' and move_type = 'opening_reversal'")" = "4" ] || fail "8d: expected 4 reversal moves in all, one set per undo"
[ "$("${P[@]}" -c "select count(*) from public.journal_entries where company_id = '$SC' and source_type = 'opening_stock' and status = 'reversed'")" = "2" ] || fail "8d: expected 2 reversed entries"
[ "$("${P[@]}" -c "select undone_reason from public.stock_openings where id = '$DOC3'")" = "a" ] || fail "8d: the first session's reason should be stored"
os_ties "8d" 3 6
echo "ok - 8d: opening stock, two undos of one document at once: one wins, the other gets DOCUMENT_NOT_DRAFT, reversed once, the ledger ties"
# 8e/8f. documents that share an item, undone from two sessions at once (R29): undo of the newer one racing undo of the older one
"${P[@]}" <<SQL || fail "8e fixture"
do \$\$
declare v_u uuid; v_b uuid;
begin
  select id into v_u from public.units where company_id = '$SC' and name_ar = 'حبة';
  select id into v_b from public.branches where company_id = '$SC' order by created_at limit 1;
  insert into public.warehouses (company_id, branch_id, code, name_ar, kind) values ('$SC', v_b, 'W-E2', 'مخزن هـ2', 'normal');
  insert into public.items (company_id, code, name_ar, base_unit_id) values ('$SC', 'OS5', 'OS5', v_u), ('$SC', 'OS6', 'OS6', v_u);
  insert into public.item_units (company_id, item_id, unit_id, factor)
    select '$SC', i.id, v_u, 1 from public.items i where i.company_id = '$SC' and i.code in ('OS5', 'OS6');
end \$\$;
SQL
os_ledger() { # $1 label
  [ "$("${P[@]}" -c "select (select coalesce(sum(l.debit - l.credit), 0) from public.journal_lines l join public.accounts a on a.company_id = l.company_id and a.id = l.account_id where l.company_id = '$SC' and a.system_key = 'inventory') = (select coalesce(sum(stock_value_base), 0) from public.item_costs where company_id = '$SC')")" = "t" ] || fail "$1: ledger(inventory) != sum(stock_value_base)"
  [ "$("${P[@]}" -c "select count(*) from public.item_costs ic where ic.company_id = '$SC' and ((ic.stock_value_base = 0) <> ((select coalesce(sum(sb.qty), 0) from public.stock_balances sb where sb.item_id = ic.item_id) = 0)) ")" = "0" ] || fail "$1: value and quantity disagree about being zero"
}
item_state() { "${P[@]}" -c "select coalesce(ic.avg_cost_base, 0)::numeric(30,10)::text || '/' || coalesce(ic.last_cost_base::numeric(30,10)::text, '-') || '/' || coalesce(ic.stock_value_base, 0)::numeric(20,2)::text || '/' || coalesce((select sum(qty) from public.stock_balances sb where sb.item_id = i.id), 0)::numeric(20,6)::text from public.items i left join public.item_costs ic on ic.item_id = i.id where i.company_id = '$SC' and i.code = '$1'"; }
open_rows() { echo "jsonb_build_array(jsonb_build_object('warehouse_code','$1','item_code','$2','unit','حبة','qty',$3,'unit_cost',$4))"; }
# 8e. OS5: D1 in SW, D2 in W-E2. Both undos start together (barrier): if D1 wins the lock it is refused (later_move) and the undo of D2 succeeds; if D2 wins, D1 then succeeds
E0=$(item_state OS5)
E1=$("${P[@]}" -c "begin; $SCLAIMS select (public.opening_stock_apply('$SC', $(open_rows "$SW" OS5 4.5 7.77)) ->> 'id'); commit;" | grep -E '^[0-9a-f-]{36}$')
E2=$("${P[@]}" -c "begin; $SCLAIMS select (public.opening_stock_apply('$SC', $(open_rows W-E2 OS5 2.25 3.4567)) ->> 'id'); commit;" | grep -E '^[0-9a-f-]{36}$')
[ -n "$E1" ] && [ -n "$E2" ] || fail "8e: the two documents were not created"
# a barrier makes it a real race: a third session holds an advisory lock, both undo sessions queue behind it (shared lock inside their
# transaction), and when it is released they start together and compete for the opening lock
BAR=7101
"${P[@]}" -c "select pg_advisory_lock($BAR); select pg_sleep(1.0); select pg_advisory_unlock($BAR);" >/dev/null 2>&1 & pb=$!
sleep 0.4
"${P[@]}" -c "begin; select pg_advisory_xact_lock_shared($BAR); $SCLAIMS select public.opening_stock_undo('$SC', '$E1', 'a')::text; commit;" >"$T/e1.out" 2>"$T/e1.err" & p1=$!
"${P[@]}" -c "begin; select pg_advisory_xact_lock_shared($BAR); $SCLAIMS select public.opening_stock_undo('$SC', '$E2', 'b')::text; commit;" >"$T/e2.out" 2>"$T/e2.err" & p2=$!
wait $pb
wait $p1; r1=$?; wait $p2; r2=$?
# whichever got the opening lock first: if the undo of D1 went first it was refused (D2 posted); the undo of D2 then succeeded.
# if the undo of D2 went first, the undo of D1 succeeded after it. Both end states are consistent: check which one happened.
S1=$("${P[@]}" -c "select status from public.stock_openings where id = '$E1'"); S2=$("${P[@]}" -c "select status from public.stock_openings where id = '$E2'")
[ "$S2" = "undone" ] || fail "8e: D2 (the newer) must be undone, got $S2 ($(cat "$T/e2.err"))"
if [ "$r1" -ne 0 ]; then
  grep -q not_reversible "$T/e1.err" || fail "8e: the refusal of D1 should be not_reversible: $(cat "$T/e1.err")"
  [ "$S1" = "posted" ] || fail "8e: D1 refused but its status is $S1"
else
  [ "$S1" = "undone" ] || fail "8e: D1 succeeded but its status is $S1"
  [ "$(item_state OS5)" = "$E0" ] || fail "8e: both undone, OS5 should be as before: $(item_state OS5) vs $E0"
fi
os_ledger "8e"
echo "ok - 8e: opening stock, undo of the older and the newer document of one item from two sessions: no deadlock, the older is refused (later_move) or follows the newer, the ledger ties"
# 8f. OS6, the same documents, but the undo of the NEWER one holds the lock first and the undo of the older one waits behind it: both succeed, exactly as before
F0=$(item_state OS6)
F1=$("${P[@]}" -c "begin; $SCLAIMS select (public.opening_stock_apply('$SC', $(open_rows "$SW" OS6 4.5 7.77)) ->> 'id'); commit;" | grep -E '^[0-9a-f-]{36}$')
F2=$("${P[@]}" -c "begin; $SCLAIMS select (public.opening_stock_apply('$SC', $(open_rows W-E2 OS6 2.25 3.4567)) ->> 'id'); commit;" | grep -E '^[0-9a-f-]{36}$')
"${P[@]}" -c "begin; $SCLAIMS select public.opening_stock_undo('$SC', '$F2', 'b')::text; select pg_sleep(1.2); commit;" >"$T/f2.out" 2>"$T/f2.err" & p1=$!
sleep 0.4
"${P[@]}" -c "begin; $SCLAIMS select public.opening_stock_undo('$SC', '$F1', 'a')::text; commit;" >"$T/f1.out" 2>"$T/f1.err" & p2=$!
wait $p1; r1=$?; wait $p2; r2=$?
[ $r1 -eq 0 ] && [ $r2 -eq 0 ] || fail "8f: a session failed: $(cat "$T/f1.err" "$T/f2.err")"
[ "$(item_state OS6)" = "$F0" ] || fail "8f: OS6 should be exactly as before both documents: $(item_state OS6) vs $F0"
[ "$("${P[@]}" -c "select count(*) from public.stock_openings where id in ('$F1', '$F2') and status = 'undone'")" = "2" ] || fail "8f: both documents should be undone"
os_ledger "8f"
echo "ok - 8f: opening stock, undo of the newer document holding the lock and the older one waiting: both succeed, no deadlock, the item is exactly as before, the ledger ties"
# 8g. O12: undo of an opening racing fiscal_year_close of its year, both orders (the year close takes the same opening lock)
"${P[@]}" <<SQL || fail "8g fixture"
do \$\$
declare v_s date; v_u uuid; v_y uuid; k int;
begin
  select id into v_u from public.units where company_id = '$SC' and name_ar = 'حبة';
  select min(start_date) into v_s from public.fiscal_years where company_id = '$SC';
  for k in 1..2 loop
    insert into public.fiscal_years (company_id, start_date, end_date) values ('$SC', (v_s - make_interval(years => k))::date, (v_s - make_interval(years => k - 1))::date - 1) returning id into v_y;
    insert into public.fiscal_periods (company_id, fiscal_year_id, start_date, end_date, status, closed_at)
      select '$SC', v_y, ((v_s - make_interval(years => k))::date + make_interval(months => m))::date,
             ((v_s - make_interval(years => k))::date + make_interval(months => m + 1))::date - 1, 'closed', now() from generate_series(0, 11) m;
  end loop;
  insert into public.items (company_id, code, name_ar, base_unit_id) values ('$SC', 'OS7', 'OS7', v_u), ('$SC', 'OS8', 'OS8', v_u);
  insert into public.item_units (company_id, item_id, unit_id, factor)
    select '$SC', i.id, v_u, 1 from public.items i where i.company_id = '$SC' and i.code in ('OS7', 'OS8');
end \$\$;
SQL
GA=$("${P[@]}" -c "begin; $SCLAIMS select (public.opening_stock_apply('$SC', $(open_rows "$SW" OS7 3.5 2.25)) ->> 'id'); commit;" | grep -E '^[0-9a-f-]{36}$')
GB=$("${P[@]}" -c "begin; $SCLAIMS select (public.opening_stock_apply('$SC', $(open_rows "$SW" OS8 2.5 4.75)) ->> 'id'); commit;" | grep -E '^[0-9a-f-]{36}$')
[ -n "$GA" ] && [ -n "$GB" ] || fail "8g: the documents were not created"
# the fixture moves the documents' dates into the two closed past years (the periods of both years are closed, so the years can be closed)
"${P[@]}" -c "update public.stock_openings o set entry_date = (select (min(start_date) + interval '1 day')::date from public.fiscal_years where company_id = '$SC' and start_date = (select min(start_date) from public.fiscal_years where company_id = '$SC') + interval '1 year') where id = '$GA';
              update public.stock_openings o set entry_date = (select (min(start_date) + interval '1 day')::date from public.fiscal_years where company_id = '$SC') where id = '$GB'" >/dev/null || fail "8g date fixture"
YA=$("${P[@]}" -c "select f.id from public.fiscal_years f join public.stock_openings o on o.id = '$GA' and o.entry_date between f.start_date and f.end_date where f.company_id = '$SC'")
YB=$("${P[@]}" -c "select f.id from public.fiscal_years f join public.stock_openings o on o.id = '$GB' and o.entry_date between f.start_date and f.end_date where f.company_id = '$SC'")
[ -n "$YA" ] && [ -n "$YB" ] && [ "$YA" != "$YB" ] || fail "8g: the two years were not found"
G0=$(item_state OS7)
# order A: the undo holds the opening lock first; the year close waits, then closes the year (the undo had checked an open year).
# R30: the undo posts on the document's entry date, so that period is open for it; the same transaction closes it after the undo
# (what an owner does before closing the year), so the waiting year close finds every period closed
PA=$("${P[@]}" -c "update public.fiscal_periods p set status = 'open', closed_at = null from public.stock_openings o
                   where o.id = '$GA' and p.company_id = '$SC' and o.entry_date between p.start_date and p.end_date returning p.id")
[ -n "$PA" ] || fail "8g: the period of the entry date was not found"
"${P[@]}" -c "begin; $SCLAIMS select public.opening_stock_undo('$SC', '$GA', 'a')::text; select public.fiscal_period_close('$SC', '$PA')::text; select pg_sleep(1.2); commit;" >"$T/g1.out" 2>"$T/g1.err" & p1=$!
sleep 0.4
"${P[@]}" -c "begin; $SCLAIMS select public.fiscal_year_close('$SC', '$YA')::text; commit;" >"$T/g2.out" 2>"$T/g2.err" & p2=$!
wait $p1; r1=$?; wait $p2; r2=$?
[ $r1 -eq 0 ] && [ $r2 -eq 0 ] || fail "8g order A: a session failed: $(cat "$T/g1.err" "$T/g2.err")"
[ "$("${P[@]}" -c "select status from public.stock_openings where id = '$GA'")" = "undone" ] || fail "8g order A: the document should be undone"
[ "$("${P[@]}" -c "select status from public.fiscal_years where id = '$YA'")" = "closed" ] || fail "8g order A: the year should be closed"
# order B: the year close holds the lock first; the undo waits, then finds the year closed and is refused before any write
H0=$(item_state OS8)
"${P[@]}" -c "begin; $SCLAIMS select public.fiscal_year_close('$SC', '$YB')::text; select pg_sleep(1.2); commit;" >"$T/h1.out" 2>"$T/h1.err" & p1=$!
sleep 0.4
"${P[@]}" -c "begin; $SCLAIMS select public.opening_stock_undo('$SC', '$GB', 'b')::text; commit;" >"$T/h2.out" 2>"$T/h2.err" & p2=$!
wait $p1; r1=$?; wait $p2; r2=$?
[ $r1 -eq 0 ] || fail "8g order B: the year close failed: $(cat "$T/h1.err")"
[ $r2 -ne 0 ] || fail "8g order B: the undo must be refused in a closed year"
grep -q year_closed "$T/h2.err" || fail "8g order B: the refusal should be year_closed: $(cat "$T/h2.err")"
[ "$("${P[@]}" -c "select status from public.stock_openings where id = '$GB'")" = "posted" ] || fail "8g order B: the document should still be posted"
[ "$(item_state OS8)" = "$H0" ] || fail "8g order B: OS8 must be unchanged"
os_ledger "8g"
echo "ok - 8g: opening stock, undo vs fiscal_year_close of the document's year in both orders: the undo before the close succeeds, after it is refused (year_closed) with nothing written, the ledger ties"

# ---------------------------------------------------------------- 9. (T003 Task EN, O10) allow_negative_stock = false: the last unit sold from two sessions
# The check runs under the item lock the engine takes itself: session 1 sells the last unit and keeps its transaction open for a
# moment, session 2 (started later, WITHOUT lock_items) queues on the item row and then sees balance 0. Exactly one sale succeeds, the
# other is refused with INSUFFICIENT_STOCK, the balance ends at 0 and nothing of the refused one is written. Then the same with lock_items
# in both, and the setting off again leaves the old behaviour (the second sale goes negative with a warning).
"${P[@]}" <<'SQL' || fail "9 fixture"
do $$
declare v_c uuid; v_u uuid;
begin
  select company into v_c from public.zz_concurrency;
  select id into v_u from public.units where company_id = v_c and name_ar = 'حبة';
  insert into public.items (id, company_id, code, name_ar, base_unit_id) values
    ('00000000-0000-0000-0000-0000000000e1', v_c, 'EN1', 'EN1', v_u), ('00000000-0000-0000-0000-0000000000e2', v_c, 'EN2', 'EN2', v_u),
    ('00000000-0000-0000-0000-0000000000e3', v_c, 'EN3', 'EN3', v_u);
  update public.companies set settings = settings || '{"allow_negative_stock": false}'::jsonb where id = v_c;
end $$;
SQL
E1=00000000-0000-0000-0000-0000000000e1
E2=00000000-0000-0000-0000-0000000000e2
E3=00000000-0000-0000-0000-0000000000e3
en_sale() { echo "select private.apply_stock_move('$C', '$B', '$W', '$1', null, -1, null, 'sale', 'conc', gen_random_uuid(), null, now())::text;"; }
en_fill() { "${P[@]}" -c "select private.apply_stock_move('$C', '$B', '$W', '$1', null, 1, 10, 'purchase_receipt', 'fixture', gen_random_uuid(), null, now());" >/dev/null || fail "9 refill $1"; }
en_check() { # item label: one success, one INSUFFICIENT_STOCK, balance 0, one sale move
  local item=$1 label=$2
  { [ $r1 -eq 0 ] && [ $r2 -ne 0 ]; } || { [ $r1 -ne 0 ] && [ $r2 -eq 0 ]; } || fail "$label: exactly one of the two sales must succeed (exit $r1/$r2): $(cat "$T"/en*.err)"
  cat "$T"/en*.err | grep -q "INSUFFICIENT_STOCK" || fail "$label: the refused sale should say INSUFFICIENT_STOCK: $(cat "$T"/en*.err)"
  [ "$("${P[@]}" -c "select sum(qty) from public.stock_balances where item_id = '$item'")" = "0.000000" ] || fail "$label: the balance should end at 0"
  [ "$("${P[@]}" -c "select count(*) from public.stock_moves where item_id = '$item' and move_type = 'sale'")" = "1" ] || fail "$label: exactly one sale move"
  [ "$("${P[@]}" -c "select count(*) from public.stock_moves where item_id = '$item' and qty < 0 and move_type = 'sale' and source_type = 'conc'")" = "1" ] || fail "$label: the refused sale left a move"
}
# 9a. no lock_items: the engine's own item lock serialises the two sales
en_fill $E1
rm -f "$T"/en*.err "$T"/en*.out
"${P[@]}" -c "begin; $(en_sale $E1) select pg_sleep(1.2); commit;" >"$T/en1.out" 2>"$T/en1.err" & p1=$!
sleep 0.4
"${P[@]}" -c "begin; $(en_sale $E1) commit;" >"$T/en2.out" 2>"$T/en2.err" & p2=$!
wait $p1; r1=$?; wait $p2; r2=$?
en_check $E1 "9a"
# 9b. both with lock_items first
en_fill $E2
rm -f "$T"/en*.err "$T"/en*.out
"${P[@]}" -c "begin; select private.lock_items(array['$E2']::uuid[]); $(en_sale $E2) select pg_sleep(1.2); commit;" >"$T/en1.out" 2>"$T/en1.err" & p1=$!
sleep 0.4
"${P[@]}" -c "begin; select private.lock_items(array['$E2']::uuid[]); $(en_sale $E2) commit;" >"$T/en2.out" 2>"$T/en2.err" & p2=$!
wait $p1; r1=$?; wait $p2; r2=$?
en_check $E2 "9b"
bad=$("${P[@]}" -c "select count(*) from (select item_id, warehouse_id, batch_id, sum(qty) from public.stock_moves group by 1, 2, 3
                     except select item_id, warehouse_id, batch_id, qty from public.stock_balances) x")
[ "$bad" = "0" ] || fail "9: balance != sum(moves) after the races"
# 9c. the setting off again: today's behaviour (both sales go through, the balance ends at -1)
en_fill $E3
"${P[@]}" -c "update public.companies set settings = settings - 'allow_negative_stock' where id = '$C'" >/dev/null || fail "9c setting"
rm -f "$T"/en*.err "$T"/en*.out
"${P[@]}" -c "begin; $(en_sale $E3) select pg_sleep(1.2); commit;" >"$T/en1.out" 2>"$T/en1.err" & p1=$!
sleep 0.4
"${P[@]}" -c "begin; $(en_sale $E3) commit;" >"$T/en2.out" 2>"$T/en2.err" & p2=$!
wait $p1; r1=$?; wait $p2; r2=$?
[ $r1 -eq 0 ] && [ $r2 -eq 0 ] || fail "9c: with the setting absent both sales are allowed: $(cat "$T"/en*.err)"
[ "$("${P[@]}" -c "select sum(qty) from public.stock_balances where item_id = '$E3'")" = "-1.000000" ] || fail "9c: the balance should end at -1"
echo "ok - 9: allow_negative_stock = false, the last unit from two sessions (with and without lock_items): exactly one sale, the other INSUFFICIENT_STOCK, balance 0, nothing written; setting absent: both go through (-1)"

# ---------------------------------------------------------------- 10. (T003 Task 5) stock transfers from two sessions
"${P[@]}" <<'SQL' || fail "10 fixture"
do $$
declare
  v_o uuid := gen_random_uuid(); r jsonb; v_c uuid; v_b uuid; v_b2 uuid; v_w uuid; v_w2 uuid; v_u uuid; i int; v_i uuid;
begin
  insert into auth.users (id, instance_id, aud, role, email, created_at, updated_at)
  values (v_o, '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'zztr@x.test', now(), now());
  insert into public.profiles (user_id, full_name) values (v_o, 'tr') on conflict (user_id) do nothing;
  perform set_config('request.jwt.claims', jsonb_build_object('sub', v_o::text, 'role', 'authenticated')::text, true);
  r := public.onboarding_create_company(jsonb_build_object('request_id', gen_random_uuid(), 'name', 'TR', 'branch_name', 'فرع', 'activity_type', 'supermarket'));
  update public.companies set settings = settings - 'allow_negative_stock' where id = (r ->> 'company_id')::uuid;  -- the sections were written for the pre-O37 default (absent = allowed) and set the key where they test it
  v_c := (r ->> 'company_id')::uuid; v_b := (r ->> 'branch_id')::uuid;
  update public.units set allows_fractions = true where company_id = v_c and name_ar in ('حبة', 'كرتونة');  -- O22: the fixtures' quantities are fractional on purpose
  v_b2 := (public.branch_upsert(v_c, '{"code":"B2","name_ar":"فرع 2"}'::jsonb) ->> 'id')::uuid;
  v_w2 := (public.warehouse_upsert(v_c, jsonb_build_object('branch_id', v_b2, 'code', 'WB2', 'name_ar', 'مخزن 2')) ->> 'id')::uuid;
  perform set_config('request.jwt.claims', '', true);
  select id into v_w from public.warehouses where company_id = v_c and kind = 'normal' and branch_id = v_b;
  select id into v_u from public.units where company_id = v_c and name_ar = 'حبة';
  for i in 1..6 loop
    v_i := gen_random_uuid();
    insert into public.items (id, company_id, code, name_ar, base_unit_id) values (v_i, v_c, 'TR' || i, 'TR' || i, v_u);
    insert into public.item_units (company_id, item_id, unit_id, factor) values (v_c, v_i, v_u, 1);
    perform private.apply_stock_move(v_c, v_b, v_w, v_i, null, 10, 12.3456, 'purchase_receipt', 'fixture', gen_random_uuid(), null, now());
  end loop;
  drop table if exists public.zz_tr;
  create table public.zz_tr (company uuid, owner uuid, w uuid, w2 uuid, b uuid, u uuid);
  insert into public.zz_tr values (v_c, v_o, v_w, v_w2, v_b, v_u);
end $$;
SQL
read -r TC TO TW TW2 TB TU < <("${P[@]}" -F ' ' -c "select company, owner, w, w2, b, u from public.zz_tr")
TCLAIMS="select set_config('request.jwt.claims', '{\"sub\":\"$TO\",\"role\":\"authenticated\"}', true);"
tr_item() { "${P[@]}" -c "select id from public.items where company_id = '$TC' and code = 'TR$1'"; }
tr_draft() { # item no, qty -> transfer id (source W of the first branch, destination WB2 of the second)
  "${P[@]}" -c "begin; $TCLAIMS select (public.stock_transfer_save_draft('$TC', jsonb_build_object('source_warehouse_id','$TW','dest_warehouse_id','$TW2','lines',jsonb_build_array(jsonb_build_object('item_id','$(tr_item $1)','unit_id','$TU','qty',$2)))) ->> 'id'); commit;" | grep -E '^[0-9a-f-]{36}$'
}
tr_call() { echo "begin; $TCLAIMS select $1::text; ${2:+select pg_sleep($2);} commit;"; }
tr_git() { "${P[@]}" -c "select round(coalesce(sum(l.debit - l.credit), 0), 2) from public.journal_lines l join public.accounts a on a.company_id = l.company_id and a.id = l.account_id where l.company_id = '$TC' and a.system_key = 'goods_in_transit'"; }
tr_gap() { "${P[@]}" -c "select round((select coalesce(sum(stock_value_base), 0) from public.item_costs where company_id = '$TC') - (select coalesce(sum(l.debit - l.credit), 0) from public.journal_lines l join public.accounts a on a.company_id = l.company_id and a.id = l.account_id where l.company_id = '$TC' and a.system_key = 'inventory'), 2)"; }
TGAP0=$(tr_gap)   # the fixture receipts post no entries: the gap between the stock value and the ledger must not move
tr_ties() { # goods_in_transit = $1 (what is open), the gap stock value - ledger(inventory) unchanged, balance = sum(moves)
  [ "$(tr_gap)" = "$TGAP0" ] || fail "$2: the gap between stock value and ledger(inventory) moved: $TGAP0 -> $(tr_gap)"
  [ "$(tr_git)" = "$(echo "$1" | awk '{printf "%.2f", $1}')" ] || fail "$2: goods_in_transit should be $1, is $(tr_git)"
  bad=$("${P[@]}" -c "select count(*) from (select item_id, warehouse_id, batch_id, sum(qty) from public.stock_moves where company_id = '$TC' group by 1, 2, 3
                       except select item_id, warehouse_id, batch_id, qty from public.stock_balances where company_id = '$TC') x")
  [ "$bad" = "0" ] || fail "$2: balance != sum(moves)"
}
tr_entries() { "${P[@]}" -c "select count(*) from public.journal_entries e join public.stock_transfers t on t.id = e.source_id where e.company_id = '$TC' and e.source_type = '$1' and t.id = '$2'"; }
tr_one_wins() { # label: exactly one of the two sessions succeeded, the other says $1
  { [ $r1 -eq 0 ] && [ $r2 -ne 0 ]; } || { [ $r1 -ne 0 ] && [ $r2 -eq 0 ]; } || fail "$2: exactly one session must succeed (exit $r1/$r2): $(cat "$T"/t*.err)"
  cat "$T"/t*.err | grep -q "$1" || fail "$2: the refused session should say $1: $(cat "$T"/t*.err)"
}
# 10a. two sends of one draft
X=$(tr_draft 1 4) || fail "10a draft"
rm -f "$T"/t*.err "$T"/t*.out
"${P[@]}" -c "$(tr_call "public.stock_transfer_send('$TC', '$X')" 1.5)" >"$T/t1.out" 2>"$T/t1.err" & p1=$!
sleep 0.4
"${P[@]}" -c "$(tr_call "public.stock_transfer_send('$TC', '$X')")" >"$T/t2.out" 2>"$T/t2.err" & p2=$!
wait $p1; r1=$?; wait $p2; r2=$?
tr_one_wins DOCUMENT_NOT_DRAFT "10a"
[ "$(tr_entries stock_transfer_send $X)" = "1" ] || fail "10a: exactly one send entry"
[ "$("${P[@]}" -c "select count(*) from public.stock_moves where source_id = '$X'")" = "2" ] || fail "10a: exactly two moves (out of the source, into transit)"
[ "$("${P[@]}" -c "select status from public.stock_transfers where id = '$X'")" = "sent" ] || fail "10a: status sent"
tr_ties "$("${P[@]}" -c "select cost_amount from public.stock_transfer_line_costs where transfer_id = '$X'")" "10a"
echo "ok - 10a: two sends of one draft from two sessions: one wins, the other DOCUMENT_NOT_DRAFT, two moves and one entry, the ledger ties"
# 10b. two receives of the sent transfer (full receipt: no approval needed)
LID=$("${P[@]}" -c "select id from public.stock_transfer_lines where transfer_id = '$X'")
RL="jsonb_build_array(jsonb_build_object('line_id','$LID','qty_received',4))"
rm -f "$T"/t*.err "$T"/t*.out
"${P[@]}" -c "$(tr_call "public.stock_transfer_receive('$TC', '$X', $RL)" 1.5)" >"$T/t1.out" 2>"$T/t1.err" & p1=$!
sleep 0.4
"${P[@]}" -c "$(tr_call "public.stock_transfer_receive('$TC', '$X', $RL)")" >"$T/t2.out" 2>"$T/t2.err" & p2=$!
wait $p1; r1=$?; wait $p2; r2=$?
tr_one_wins DOCUMENT_NOT_DRAFT "10b"
[ "$(tr_entries stock_transfer_receive $X)" = "1" ] || fail "10b: exactly one receive entry"
[ "$("${P[@]}" -c "select count(*) from public.stock_moves where source_id = '$X'")" = "4" ] || fail "10b: four moves in all"
tr_ties 0.00 "10b"
echo "ok - 10b: two receives from two sessions: one wins, the other DOCUMENT_NOT_DRAFT, received once, goods_in_transit exactly 0, the ledger ties"
# 10c. receive vs cancel of a sent transfer, in both orders
for order in rc cr; do
  idx=2; [ $order = cr ] && idx=3
  X=$(tr_draft $idx 4) || fail "10c draft"
  "${P[@]}" -c "$(tr_call "public.stock_transfer_send('$TC', '$X')")" >/dev/null 2>"$T/tsend.err" || fail "10c send: $(cat "$T/tsend.err")"
  LID=$("${P[@]}" -c "select id from public.stock_transfer_lines where transfer_id = '$X'")
  RL="jsonb_build_array(jsonb_build_object('line_id','$LID','qty_received',4))"
  RC="public.stock_transfer_receive('$TC', '$X', $RL)"; CC="public.stock_transfer_cancel('$TC', '$X')"
  [ $order = rc ] && { A=$RC; Bq=$CC; } || { A=$CC; Bq=$RC; }
  rm -f "$T"/t*.err "$T"/t*.out
  "${P[@]}" -c "$(tr_call "$A" 1.5)" >"$T/t1.out" 2>"$T/t1.err" & p1=$!
  sleep 0.4
  "${P[@]}" -c "$(tr_call "$Bq")" >"$T/t2.out" 2>"$T/t2.err" & p2=$!
  wait $p1; r1=$?; wait $p2; r2=$?
  tr_one_wins DOCUMENT_NOT_DRAFT "10c-$order"
  st=$("${P[@]}" -c "select status from public.stock_transfers where id = '$X'")
  { [ $order = rc ] && [ "$st" = received ]; } || { [ $order = cr ] && [ "$st" = cancelled ]; } || fail "10c-$order: the first session should win, status is $st"
  tr_ties 0.00 "10c-$order"
done
echo "ok - 10c: receive vs cancel of a sent transfer in both orders: the first wins, the other DOCUMENT_NOT_DRAFT, goods_in_transit exactly 0, the ledger ties"
# 10d. a send vs a sale of the same item with allow_negative_stock = false: the whole stock is sent, so the sale is refused
# (or the sale goes first and the send is refused): exactly one of them, never a negative balance
"${P[@]}" -c "update public.companies set settings = settings || '{\"allow_negative_stock\": false}'::jsonb where id = '$TC'" >/dev/null || fail "10d setting"
TSALE() { echo "begin; select private.apply_stock_move('$TC', '$TB', '$TW', '$(tr_item 4)', null, -1, null, 'sale', 'conc', gen_random_uuid(), null, now())::text; ${1:+select pg_sleep($1);} commit;"; }
X=$(tr_draft 4 10) || fail "10d draft"
rm -f "$T"/t*.err "$T"/t*.out
"${P[@]}" -c "$(tr_call "public.stock_transfer_send('$TC', '$X')" 1.5)" >"$T/t1.out" 2>"$T/t1.err" & p1=$!
sleep 0.4
"${P[@]}" -c "$(TSALE)" >"$T/t2.out" 2>"$T/t2.err" & p2=$!
wait $p1; r1=$?; wait $p2; r2=$?
[ $r1 -eq 0 ] && [ $r2 -ne 0 ] || fail "10d: the send should win and the sale be refused (exit $r1/$r2): $(cat "$T"/t*.err)"
grep -q INSUFFICIENT_STOCK "$T/t2.err" || fail "10d: the sale should say INSUFFICIENT_STOCK: $(cat "$T/t2.err")"
[ "$("${P[@]}" -c "select coalesce(sum(qty), 0) from public.stock_balances where item_id = '$(tr_item 4)' and warehouse_id = '$TW'")" = "0.000000" ] || fail "10d: the source ends at 0"
[ "$("${P[@]}" -c "select count(*) from public.stock_moves where item_id = '$(tr_item 4)' and move_type = 'sale' and source_type = 'conc'")" = "0" ] || fail "10d: the refused sale left a move"
# the other order: the sale holds the item first, the send (waiting on the item lock) finds 9 and is refused with INSUFFICIENT_STOCK
X2=$(tr_draft 5 10) || fail "10d draft 2"
TSALE5() { echo "begin; select private.apply_stock_move('$TC', '$TB', '$TW', '$(tr_item 5)', null, -1, null, 'sale', 'conc', gen_random_uuid(), null, now())::text; select pg_sleep(1.5); commit;"; }
rm -f "$T"/t*.err "$T"/t*.out
"${P[@]}" -c "$(TSALE5)" >"$T/t1.out" 2>"$T/t1.err" & p1=$!
sleep 0.4
"${P[@]}" -c "$(tr_call "public.stock_transfer_send('$TC', '$X2')")" >"$T/t2.out" 2>"$T/t2.err" & p2=$!
wait $p1; r1=$?; wait $p2; r2=$?
[ $r1 -eq 0 ] && [ $r2 -ne 0 ] || fail "10d: the sale should win and the send be refused (exit $r1/$r2): $(cat "$T"/t*.err)"
grep -q INSUFFICIENT_STOCK "$T/t2.err" || fail "10d: the send should say INSUFFICIENT_STOCK: $(cat "$T/t2.err")"
[ "$("${P[@]}" -c "select status from public.stock_transfers where id = '$X2'")" = "draft" ] || fail "10d: the refused send leaves the draft a draft"
[ "$(tr_entries stock_transfer_send $X2)" = "0" ] || fail "10d: the refused send posted an entry"
# (the fixture sale posts no journal entry, so only goods_in_transit and balance = sum(moves) are checked here)
[ "$(tr_git)" = "$("${P[@]}" -c "select round(coalesce(sum(cost_amount), 0), 2) from public.stock_transfer_line_costs where transfer_id = '$X'")" ] || fail "10d: goods_in_transit should hold exactly the open transfer, is $(tr_git)"
[ "$("${P[@]}" -c "select count(*) from (select item_id, warehouse_id, batch_id, sum(qty) from public.stock_moves where company_id = '$TC' group by 1, 2, 3 except select item_id, warehouse_id, batch_id, qty from public.stock_balances where company_id = '$TC') x")" = "0" ] || fail "10d: balance != sum(moves)"
echo "ok - 10d: a send vs a sale with allow_negative_stock = false, in both orders: one wins, the other INSUFFICIENT_STOCK, the refused send leaves a draft, nothing negative, the ledger ties"
# 10e. (fix round 1, m-3) one receive request_id used on two DIFFERENT transfers at the same moment: the project's answer
# (request_id/conflict), never a raw unique violation
XA=$(tr_draft 6 2) || fail "10e draft A"
XB=$(tr_draft 6 3) || fail "10e draft B"
for q in $XA $XB; do "${P[@]}" -c "$(tr_call "public.stock_transfer_send('$TC', '$q')")" >/dev/null 2>"$T/tsend.err" || fail "10e send: $(cat "$T/tsend.err")"; done
RQ=$(cat /proc/sys/kernel/random/uuid)
rl_of() { "${P[@]}" -c "select id from public.stock_transfer_lines where transfer_id = '$1'"; }
LA=$(rl_of $XA); LB=$(rl_of $XB)
rm -f "$T"/t*.err "$T"/t*.out
"${P[@]}" -c "$(tr_call "public.stock_transfer_receive('$TC', '$XA', jsonb_build_object('request_id','$RQ','lines',jsonb_build_array(jsonb_build_object('line_id','$LA','qty_received',2))))" 1.5)" >"$T/t1.out" 2>"$T/t1.err" & p1=$!
sleep 0.4
"${P[@]}" -c "$(tr_call "public.stock_transfer_receive('$TC', '$XB', jsonb_build_object('request_id','$RQ','lines',jsonb_build_array(jsonb_build_object('line_id','$LB','qty_received',3))))")" >"$T/t2.out" 2>"$T/t2.err" & p2=$!
wait $p1; r1=$?; wait $p2; r2=$?
[ $r1 -eq 0 ] && [ $r2 -ne 0 ] || fail "10e: the first session wins, the second is refused (exit $r1/$r2): $(cat "$T"/t*.err)"
grep -q "23505\|duplicate key" "$T/t2.err" && fail "10e: a raw unique violation reached the caller: $(cat "$T/t2.err")"
grep -q "VALIDATION_FAILED" "$T/t2.err" && grep -q "conflict" "$T/t2.err" || fail "10e: the second session should say request_id/conflict: $(cat "$T/t2.err")"
[ "$("${P[@]}" -c "select status from public.stock_transfers where id = '$XB'")" = "sent" ] || fail "10e: the refused transfer stays sent"
echo "ok - 10e: one receive request_id on two transfers at once: the first receives, the second gets request_id/conflict (no raw unique violation), nothing written for it"
# 10f. (T003 Task AP) one BOUND approval token spent from two sessions at the same moment: the token row is locked (FOR UPDATE), so
# exactly one verify_approval succeeds and the other is INVALID_APPROVER; the token is consumed once and the use is audited once
"${P[@]}" -c "update public.company_members set pin_hash = extensions.crypt('4321', extensions.gen_salt('bf')) where company_id = '$TC' and user_id = '$TO'" >/dev/null || fail "10f pin"
APM=$("${P[@]}" -c "select id from public.company_members where company_id = '$TC' and user_id = '$TO'")
APDOC=$(cat /proc/sys/kernel/random/uuid)
APCTX="jsonb_build_object('type','stock_transfer','id','$APDOC','reason','transfer_shortage')"
APTOK=$("${P[@]}" -c "begin; $TCLAIMS select (public.approval_request_v2('$TC', '$APM', '4321', 'inventory.adjust', $APCTX)) ->> 'approval_token'; commit;" | grep -E '^[A-Za-z0-9_-]{43}$') || fail "10f token"
rm -f "$T"/t*.err "$T"/t*.out
"${P[@]}" -c "$(tr_call "private.verify_approval('$TC', jsonb_build_object('token','$APTOK'), 'inventory.adjust', $APCTX)" 1.5)" >"$T/t1.out" 2>"$T/t1.err" & p1=$!
sleep 0.4
"${P[@]}" -c "$(tr_call "private.verify_approval('$TC', jsonb_build_object('token','$APTOK'), 'inventory.adjust', $APCTX)")" >"$T/t2.out" 2>"$T/t2.err" & p2=$!
wait $p1; r1=$?; wait $p2; r2=$?
tr_one_wins INVALID_APPROVER "10f"
[ "$("${P[@]}" -c "select count(*) from private.approval_tokens where company_id = '$TC' and used_at is not null and context ->> 'id' = '$APDOC'")" = "1" ] || fail "10f: the token is consumed exactly once"
[ "$("${P[@]}" -c "select count(*) from audit.log where company_id = '$TC' and action = 'approval_used' and new_data -> 'context' ->> 'id' = '$APDOC'")" = "1" ] || fail "10f: exactly one approval_used event"
echo "ok - 10f: one bound approval token spent from two sessions at once: one wins, the other INVALID_APPROVER, consumed and audited once"

# ---------------------------------------------------------------- 11. (T003 Task 6) stock counts from two sessions
"${P[@]}" <<'SQL' || fail "11 fixture"
do $$
declare v_c uuid; v_b uuid; v_w uuid; v_u uuid; i int; v_i uuid;
begin
  select company, b, w, u into v_c, v_b, v_w, v_u from public.zz_tr;
  for i in 1..8 loop
    v_i := gen_random_uuid();
    insert into public.items (id, company_id, code, name_ar, base_unit_id) values (v_i, v_c, 'CN' || i, 'CN' || i, v_u);
    insert into public.item_units (company_id, item_id, unit_id, factor) values (v_c, v_i, v_u, 1);
    perform private.apply_stock_move(v_c, v_b, v_w, v_i, null, 10, 12.3456, 'purchase_receipt', 'fixture', gen_random_uuid(), null, now());
  end loop;
end $$;
SQL
cn_item() { "${P[@]}" -c "select id from public.items where company_id = '$TC' and code = 'CN$1'"; }
cn_prep() { # item no, counted qty, warehouse (default TW) -> a SUBMITTED count of that item (returns its id)
  local item id wh="${3:-$TW}"
  item=$(cn_item $1)
  id=$("${P[@]}" -c "begin; $TCLAIMS select (public.stock_count_start('$TC', '$wh', jsonb_build_object('item_ids', jsonb_build_array('$item'))) ->> 'id'); commit;" | grep -E '^[0-9a-f-]{36}$') || return 1
  "${P[@]}" -c "begin; $TCLAIMS select public.stock_count_record('$TC', '$id', jsonb_build_array(jsonb_build_object('item_id','$item','counted_qty',$2)))::text; commit;" >/dev/null || return 1
  "${P[@]}" -c "begin; $TCLAIMS select public.stock_count_submit('$TC', '$id')::text; commit;" >/dev/null || return 1
  echo "$id"
}
cn_bal() { "${P[@]}" -c "select coalesce(sum(qty), 0) from public.stock_balances where company_id = '$TC' and warehouse_id = '$TW' and item_id = '$(cn_item $1)'"; }
cn_moves() { "${P[@]}" -c "select count(*) from public.stock_moves where company_id = '$TC' and source_type = 'stock_count' and source_id = '$1'"; }
cn_entries() { "${P[@]}" -c "select count(*) from public.journal_entries where company_id = '$TC' and source_type = 'stock_count' and source_id = '$1'"; }
cn_status() { "${P[@]}" -c "select status from public.stock_counts where id = '$1'"; }
TGAP1=$(tr_gap)   # the fixture receipts post no entries
cn_ties() { # the gap between the stock value and ledger(inventory) did not move (not checked after a fixture sale: it posts no entry), balance = sum(moves)
  [ "${2:-}" = nogap ] || [ "$(tr_gap)" = "$TGAP1" ] || fail "$1: the gap between stock value and ledger(inventory) moved: $TGAP1 -> $(tr_gap)"
  bad=$("${P[@]}" -c "select count(*) from (select item_id, warehouse_id, batch_id, sum(qty) from public.stock_moves where company_id = '$TC' group by 1, 2, 3
                       except select item_id, warehouse_id, batch_id, qty from public.stock_balances where company_id = '$TC') x")
  [ "$bad" = "0" ] || fail "$1: balance != sum(moves)"
}
# 11a. two posts of one submitted count
X=$(cn_prep 1 8) || fail "11a prep"
rm -f "$T"/t*.err "$T"/t*.out
"${P[@]}" -c "$(tr_call "public.stock_count_post('$TC', '$X')" 1.5)" >"$T/t1.out" 2>"$T/t1.err" & p1=$!
sleep 0.4
"${P[@]}" -c "$(tr_call "public.stock_count_post('$TC', '$X')")" >"$T/t2.out" 2>"$T/t2.err" & p2=$!
wait $p1; r1=$?; wait $p2; r2=$?
tr_one_wins DOCUMENT_NOT_DRAFT "11a"
[ "$(cn_moves $X)" = "1" ] || fail "11a: exactly one count_adjust move"
[ "$(cn_entries $X)" = "1" ] || fail "11a: exactly one entry"
[ "$(cn_bal 1)" = "8.000000" ] || fail "11a: the balance is the counted 8, is $(cn_bal 1)"
[ "$(cn_status $X)" = "posted" ] || fail "11a: status posted"
cn_ties "11a"
echo "ok - 11a: two posts of one count from two sessions: one wins, the other DOCUMENT_NOT_DRAFT, one move, one entry, balance = counted, the ledger ties"
# 11b. post vs cancel, in both orders
for order in pc cp; do
  idx=2; [ $order = cp ] && idx=3
  X=$(cn_prep $idx 7) || fail "11b prep"
  PC="public.stock_count_post('$TC', '$X')"; CC="public.stock_count_cancel('$TC', '$X')"
  [ $order = pc ] && { A=$PC; Bq=$CC; } || { A=$CC; Bq=$PC; }
  rm -f "$T"/t*.err "$T"/t*.out
  "${P[@]}" -c "$(tr_call "$A" 1.5)" >"$T/t1.out" 2>"$T/t1.err" & p1=$!
  sleep 0.4
  "${P[@]}" -c "$(tr_call "$Bq")" >"$T/t2.out" 2>"$T/t2.err" & p2=$!
  wait $p1; r1=$?; wait $p2; r2=$?
  tr_one_wins DOCUMENT_NOT_DRAFT "11b-$order"
  st=$(cn_status $X)
  { [ $order = pc ] && [ "$st" = posted ] && [ "$(cn_moves $X)" = "1" ] && [ "$(cn_bal $idx)" = "7.000000" ]; } \
    || { [ $order = cp ] && [ "$st" = cancelled ] && [ "$(cn_moves $X)" = "0" ] && [ "$(cn_bal $idx)" = "10.000000" ]; } \
    || fail "11b-$order: the first session should win and leave a consistent state (status $st, moves $(cn_moves $X), balance $(cn_bal $idx))"
  cn_ties "11b-$order"
done
echo "ok - 11b: post vs cancel in both orders: the first wins, the other DOCUMENT_NOT_DRAFT, a cancel moves nothing, the ledger ties"
# 11c. a post that waits for a sale holding the item: the sale was made after the line was counted, so it leaves the balance and the difference does not see it (T014;
# before 20270127000001 the difference took the sale in: +1 and a balance of 8)
X=$(cn_prep 4 8) || fail "11c prep"          # book 10 at the start, counted 8
SALE4() { echo "begin; select private.apply_stock_move('$TC', '$TB', '$TW', '$(cn_item 4)', null, -3, null, 'sale', 'conc', gen_random_uuid(), null, now())::text; select pg_sleep(1.5); commit;"; }
rm -f "$T"/t*.err "$T"/t*.out
"${P[@]}" -c "$(SALE4)" >"$T/t1.out" 2>"$T/t1.err" & p1=$!
sleep 0.4
"${P[@]}" -c "$(tr_call "public.stock_count_post('$TC', '$X')")" >"$T/t2.out" 2>"$T/t2.err" & p2=$!
wait $p1; r1=$?; wait $p2; r2=$?
[ $r1 -eq 0 ] && [ $r2 -eq 0 ] || fail "11c: both sessions should succeed (exit $r1/$r2): $(cat "$T"/t*.err)"
[ "$(cn_bal 4)" = "5.000000" ] || fail "11c: the balance must be the counted 8 less the 3 sold after it, is $(cn_bal 4)"
[ "$("${P[@]}" -c "select diff_qty from public.stock_count_lines where count_id = '$X'")" = "-2.000000" ] || fail "11c: the difference is 8 - 10 = -2"
[ "$("${P[@]}" -c "select moves_after_qty from public.stock_count_lines where count_id = '$X'")" = "0.000000" ] || fail "11c: nothing moved up to the counting"
cn_ties "11c" nogap
echo "ok - 11c: a post waiting for an in-flight sale: the sale came after the counting, the difference is -2 and the balance 8 - 3"
# 11d. (fix round 1, I-1) two starts of one warehouse with OVERLAPPING scopes (the same item): one wins, the other item_in_open_count
STARTI() { echo "begin; $TCLAIMS select (public.stock_count_start('$TC', '$TW', jsonb_build_object('item_ids', jsonb_build_array('$(cn_item $1)'))) ->> 'id')::text; ${2:+select pg_sleep($2);} commit;"; }
rm -f "$T"/t*.err "$T"/t*.out
"${P[@]}" -c "$(STARTI 7 1.5)" >"$T/t1.out" 2>"$T/t1.err" & p1=$!
sleep 0.4
"${P[@]}" -c "$(STARTI 7)" >"$T/t2.out" 2>"$T/t2.err" & p2=$!
wait $p1; r1=$?; wait $p2; r2=$?
tr_one_wins item_in_open_count "11d"
[ "$("${P[@]}" -c "select count(*) from public.stock_counts where company_id = '$TC' and warehouse_id = '$TW' and status = 'in_progress' and scope -> 'item_ids' ? '$(cn_item 7)'")" = "1" ] || fail "11d: exactly one open count of the item"
[ "$("${P[@]}" -c "select count(*) from public.stock_count_open_items where company_id = '$TC' and warehouse_id = '$TW' and item_id = '$(cn_item 7)'")" = "1" ] || fail "11d: the item is held once"
"${P[@]}" -c "update public.stock_counts set status = 'cancelled', cancelled_at = now() where company_id = '$TC' and warehouse_id = '$TW' and status = 'in_progress' and scope -> 'item_ids' ? '$(cn_item 7)'; delete from public.stock_count_open_items where company_id = '$TC' and item_id = '$(cn_item 7)'" >/dev/null || fail "11d cleanup"
echo "ok - 11d: two starts of one warehouse on the same item from two sessions: one wins, the other scope/item_in_open_count, the item is held once"
# 11g. (fix round 1, I-1) two starts of one warehouse with DISJOINT scopes at the same moment: both win (parallel counts)
rm -f "$T"/t*.err "$T"/t*.out
"${P[@]}" -c "$(STARTI 7 1.5)" >"$T/t1.out" 2>"$T/t1.err" & p1=$!
sleep 0.4
"${P[@]}" -c "$(STARTI 8)" >"$T/t2.out" 2>"$T/t2.err" & p2=$!
wait $p1; r1=$?; wait $p2; r2=$?
[ $r1 -eq 0 ] && [ $r2 -eq 0 ] || fail "11g: both disjoint starts should succeed (exit $r1/$r2): $(cat "$T"/t*.err)"
[ "$("${P[@]}" -c "select count(*) from public.stock_counts where company_id = '$TC' and warehouse_id = '$TW' and status = 'in_progress' and (scope -> 'item_ids' ? '$(cn_item 7)' or scope -> 'item_ids' ? '$(cn_item 8)')")" = "2" ] || fail "11g: two open counts"
"${P[@]}" -c "update public.stock_counts set status = 'cancelled', cancelled_at = now() where company_id = '$TC' and warehouse_id = '$TW' and status = 'in_progress' and (scope -> 'item_ids' ? '$(cn_item 7)' or scope -> 'item_ids' ? '$(cn_item 8)'); delete from public.stock_count_open_items where company_id = '$TC' and item_id in ('$(cn_item 7)', '$(cn_item 8)')" >/dev/null || fail "11g cleanup"
echo "ok - 11g: two starts of one warehouse on disjoint items at the same moment: both win, two parallel open counts"
# 11e. a start waiting for an in-flight sale: the snapshot holds the committed balance
SALE5() { echo "begin; select private.apply_stock_move('$TC', '$TB', '$TW', '$(cn_item 5)', null, -2, null, 'sale', 'conc', gen_random_uuid(), null, now())::text; select pg_sleep(1.5); commit;"; }
rm -f "$T"/t*.err "$T"/t*.out
"${P[@]}" -c "$(SALE5)" >"$T/t1.out" 2>"$T/t1.err" & p1=$!
sleep 0.4
X=$("${P[@]}" -c "begin; $TCLAIMS select (public.stock_count_start('$TC', '$TW', jsonb_build_object('item_ids', jsonb_build_array('$(cn_item 5)'))) ->> 'id'); commit;" | grep -E '^[0-9a-f-]{36}$') || fail "11e start: $(cat "$T/t1.err")"
wait $p1; r1=$?
[ $r1 -eq 0 ] || fail "11e: the sale should succeed: $(cat "$T/t1.err")"
[ "$("${P[@]}" -c "select book_qty_at_start from public.stock_count_lines where count_id = '$X'")" = "8.000000" ] || fail "11e: the snapshot must hold the committed balance 8 (the sale came first), is $("${P[@]}" -c "select book_qty_at_start from public.stock_count_lines where count_id = '$X'")"
"${P[@]}" -c "begin; $TCLAIMS select public.stock_count_cancel('$TC', '$X')::text; commit;" >/dev/null || fail "11e cancel"
echo "ok - 11e: a start waiting for an in-flight sale: the snapshot holds the committed balance (8), the sale is not counted twice"
# 11f. one record request_id from two sessions: recorded once, the other replays (or waits and replays)
X=$("${P[@]}" -c "begin; $TCLAIMS select (public.stock_count_start('$TC', '$TW', jsonb_build_object('item_ids', jsonb_build_array('$(cn_item 6)'))) ->> 'id'); commit;" | grep -E '^[0-9a-f-]{36}$') || fail "11f start"
RQ6=$(cat /proc/sys/kernel/random/uuid)
REC6="public.stock_count_record('$TC', '$X', jsonb_build_object('request_id','$RQ6','lines',jsonb_build_array(jsonb_build_object('item_id','$(cn_item 6)','counted_qty',9))))"
rm -f "$T"/t*.err "$T"/t*.out
"${P[@]}" -c "$(tr_call "$REC6" 1.5)" >"$T/t1.out" 2>"$T/t1.err" & p1=$!
sleep 0.4
"${P[@]}" -c "$(tr_call "$REC6")" >"$T/t2.out" 2>"$T/t2.err" & p2=$!
wait $p1; r1=$?; wait $p2; r2=$?
[ $r1 -eq 0 ] && [ $r2 -eq 0 ] || fail "11f: both sessions should succeed (one records, one replays): $(cat "$T"/t*.err)"
grep -q '"replayed": true' "$T/t2.out" || grep -q 'replayed' "$T/t2.out" || fail "11f: the second session should replay: $(cat "$T/t2.out")"
[ "$("${P[@]}" -c "select count(*) from public.stock_count_record_requests where company_id = '$TC' and request_id = '$RQ6'")" = "1" ] || fail "11f: one request row"
"${P[@]}" -c "begin; $TCLAIMS select public.stock_count_cancel('$TC', '$X')::text; commit;" >/dev/null || fail "11f cancel"
echo "ok - 11f: one record request_id from two sessions: recorded once, the other replays, one request row"

# ---------------------------------------------------------------- 12. (T003 Task 7, round 2) stock write-offs: draft / post / cancel / reverse from two sessions
# The fixture owner drafts, posts and reverses (the owner exception, so no second member is needed); a write-off is a draft that is posted.
"${P[@]}" <<'SQL' || fail "12 fixture"
do $$
declare v_c uuid; v_b uuid; v_w uuid; v_u uuid; i int; v_i uuid;
begin
  select company, b, w, u into v_c, v_b, v_w, v_u from public.zz_tr;
  for i in 1..6 loop
    v_i := gen_random_uuid();
    insert into public.items (id, company_id, code, name_ar, base_unit_id) values (v_i, v_c, 'AJ' || i, 'AJ' || i, v_u);
    insert into public.item_units (company_id, item_id, unit_id, factor) values (v_c, v_i, v_u, 1);
    perform private.apply_stock_move(v_c, v_b, v_w, v_i, null, case when i in (2, 5) then 1 else 10 end, 12.3456, 'purchase_receipt', 'fixture', gen_random_uuid(), null, now());
  end loop;
end $$;
SQL
aj_item() { "${P[@]}" -c "select id from public.items where company_id = '$TC' and code = 'AJ$1'"; }
aj_line() { echo "jsonb_build_object('item_id','$(aj_item $1)','unit_id','$TU','qty',$2)"; }
aj_draft() { # item qty [item qty] -> the draft's id (saved by the owner)
  local lines="$(aj_line $1 $2)"
  [ -n "${3:-}" ] && lines="$lines, $(aj_line $3 $4)"
  "${P[@]}" -c "begin; $TCLAIMS select (public.stock_adjustment_save_draft('$TC', jsonb_build_object('warehouse_id','$TW','reason','lost','lines',jsonb_build_array($lines))) ->> 'id'); commit;" | grep -E '^[0-9a-f-]{36}$'
}
aj_rq() { if [ -n "${1:-}" ]; then echo "'$1'::uuid"; else echo "null::uuid"; fi; }
aj_post() { echo "public.stock_adjustment_post('$TC', '$1', jsonb_build_object('version', (select version from public.stock_adjustments where company_id = '$TC' and id = '$1')), $(aj_rq "${2:-}"))"; }   # draft id [request id] (the owner's own session names the version it reads)
aj_rev() { echo "public.stock_adjustment_reverse('$TC', '$1', 'تراجع', null, $(aj_rq "${2:-}"))"; }            # posted id [request id]
aj_cancel() { echo "public.stock_adjustment_cancel('$TC', '$1')"; }
aj_bal() { "${P[@]}" -c "select coalesce(sum(qty), 0) from public.stock_balances where company_id = '$TC' and warehouse_id = '$TW' and item_id = '$(aj_item $1)'"; }
aj_status() { "${P[@]}" -c "select status from public.stock_adjustments where company_id = '$TC' and id = '$1'"; }
aj_entries() { "${P[@]}" -c "select count(*) from public.journal_entries where company_id = '$TC' and source_type = 'stock_adjustment' and source_id = '$1'"; }
aj_reversals() { "${P[@]}" -c "select count(*) from public.stock_adjustments where company_id = '$TC' and reverses_id = '$1'"; }
aj_rentries() { "${P[@]}" -c "select count(*) from public.journal_entries e join public.stock_adjustments r on r.id = e.source_id where e.company_id = '$TC' and e.source_type = 'stock_adjustment_reversal' and r.reverses_id = '$1'"; }
TGAP2=$(tr_gap)
aj_ties() { # the gap between stock value and ledger(inventory) did not move (write-offs and reversals post exactly the engine's amounts), balance = sum(moves)
  [ "$(tr_gap)" = "$TGAP2" ] || fail "$1: the gap between stock value and ledger(inventory) moved: $TGAP2 -> $(tr_gap)"
  bad=$("${P[@]}" -c "select count(*) from (select item_id, warehouse_id, batch_id, sum(qty) from public.stock_moves where company_id = '$TC' group by 1, 2, 3
                       except select item_id, warehouse_id, batch_id, qty from public.stock_balances where company_id = '$TC') x")
  [ "$bad" = "0" ] || fail "$1: balance != sum(moves)"
}
# 12a. two posts of one draft: one wins, the other DOCUMENT_NOT_DRAFT; one entry, the stock left once
D=$(aj_draft 1 3) || fail "12a draft"
rm -f "$T"/t*.err "$T"/t*.out
"${P[@]}" -c "$(tr_call "$(aj_post $D)" 1.5)" >"$T/t1.out" 2>"$T/t1.err" & p1=$!
sleep 0.4
"${P[@]}" -c "$(tr_call "$(aj_post $D)")" >"$T/t2.out" 2>"$T/t2.err" & p2=$!
wait $p1; r1=$?; wait $p2; r2=$?
tr_one_wins DOCUMENT_NOT_DRAFT "12a"
[ "$(aj_status $D)" = "posted" ] && [ "$(aj_entries $D)" = "1" ] || fail "12a: posted once, one entry"
[ "$(aj_bal 1)" = "7.000000" ] || fail "12a: the stock left once (10 - 3 = 7), is $(aj_bal 1)"
aj_ties "12a"
echo "ok - 12a: two posts of one draft from two sessions: one wins, the other DOCUMENT_NOT_DRAFT, one entry, the stock left once, the ledger ties"
# 12b. one post request_id from two sessions: one posts, the other replays
D=$(aj_draft 1 2) || fail "12b draft"
RQ12=$(cat /proc/sys/kernel/random/uuid)
rm -f "$T"/t*.err "$T"/t*.out
"${P[@]}" -c "$(tr_call "$(aj_post $D $RQ12)" 1.5)" >"$T/t1.out" 2>"$T/t1.err" & p1=$!
sleep 0.4
"${P[@]}" -c "$(tr_call "$(aj_post $D $RQ12)")" >"$T/t2.out" 2>"$T/t2.err" & p2=$!
wait $p1; r1=$?; wait $p2; r2=$?
[ $r1 -eq 0 ] && [ $r2 -eq 0 ] || fail "12b: both sessions should succeed (one posts, one replays): $(cat "$T"/t*.err)"
grep -q 'replayed' "$T/t2.out" || fail "12b: the second session should replay: $(cat "$T/t2.out")"
[ "$(aj_entries $D)" = "1" ] && [ "$(aj_bal 1)" = "5.000000" ] || fail "12b: one entry, the stock left once (7 - 2 = 5), is $(aj_bal 1)"
aj_ties "12b"
echo "ok - 12b: one post request_id from two sessions: one posts, the other replays, one entry, the stock left once, the ledger ties"
# 12c. allow_negative_stock = false: two drafts of the last unit posted from two sessions: one wins, the other INSUFFICIENT_STOCK, nothing written for it
"${P[@]}" -c "update public.companies set settings = settings || '{\"allow_negative_stock\": false}'::jsonb where id = '$TC'" >/dev/null || fail "12c setting"
D1=$(aj_draft 2 1) || fail "12c draft 1"; D2=$(aj_draft 2 1) || fail "12c draft 2"
rm -f "$T"/t*.err "$T"/t*.out
"${P[@]}" -c "$(tr_call "$(aj_post $D1)" 1.5)" >"$T/t1.out" 2>"$T/t1.err" & p1=$!
sleep 0.4
"${P[@]}" -c "$(tr_call "$(aj_post $D2)")" >"$T/t2.out" 2>"$T/t2.err" & p2=$!
wait $p1; r1=$?; wait $p2; r2=$?
tr_one_wins INSUFFICIENT_STOCK "12c"
[ "$(aj_status $D1)" = "posted" ] && [ "$(aj_status $D2)" = "draft" ] || fail "12c: the first posted, the second is still a draft"
[ "$(aj_bal 2)" = "0.000000" ] && [ "$(aj_entries $D1)$(aj_entries $D2)" = "10" ] || fail "12c: balance 0, one entry (the refused post left none)"
aj_ties "12c"
echo "ok - 12c: allow_negative_stock = false, two drafts of the last unit posted from two sessions: one wins, the other INSUFFICIENT_STOCK, it stays a draft, balance 0"
# 12d. post vs cancel of one draft, in both orders: one wins, the other DOCUMENT_NOT_DRAFT
"${P[@]}" -c "update public.companies set settings = settings - 'allow_negative_stock' where id = '$TC'" >/dev/null || fail "12d setting off"
D=$(aj_draft 3 1) || fail "12d draft"
rm -f "$T"/t*.err "$T"/t*.out
"${P[@]}" -c "$(tr_call "$(aj_post $D)" 1.5)" >"$T/t1.out" 2>"$T/t1.err" & p1=$!
sleep 0.4
"${P[@]}" -c "$(tr_call "$(aj_cancel $D)")" >"$T/t2.out" 2>"$T/t2.err" & p2=$!
wait $p1; r1=$?; wait $p2; r2=$?
tr_one_wins DOCUMENT_NOT_DRAFT "12d post first"
[ "$(aj_status $D)" = "posted" ] && [ "$(aj_bal 3)" = "9.000000" ] || fail "12d: the post won (balance 9), status $(aj_status $D)"
D=$(aj_draft 3 1) || fail "12d draft 2"
rm -f "$T"/t*.err "$T"/t*.out
"${P[@]}" -c "$(tr_call "$(aj_cancel $D)" 1.5)" >"$T/t1.out" 2>"$T/t1.err" & p1=$!
sleep 0.4
"${P[@]}" -c "$(tr_call "$(aj_post $D)")" >"$T/t2.out" 2>"$T/t2.err" & p2=$!
wait $p1; r1=$?; wait $p2; r2=$?
tr_one_wins DOCUMENT_NOT_DRAFT "12d cancel first"
[ "$(aj_status $D)" = "cancelled" ] && [ "$(aj_bal 3)" = "9.000000" ] && [ "$(aj_entries $D)" = "0" ] || fail "12d: the cancel won, no stock effect"
aj_ties "12d"
echo "ok - 12d: post vs cancel of one draft in both orders: one wins, the other DOCUMENT_NOT_DRAFT, a cancelled draft moves nothing"
# 12e. two reversals of one posted write-off: one wins, the other DOCUMENT_NOT_DRAFT; one reversal document, one mirror entry, the stock restored once
D=$(aj_draft 4 2) || fail "12e draft"
"${P[@]}" -c "begin; $TCLAIMS select $(aj_post $D)::text; commit;" >/dev/null || fail "12e post"
[ "$(aj_bal 4)" = "8.000000" ] || fail "12e: balance 8 after the write-off"
rm -f "$T"/t*.err "$T"/t*.out
"${P[@]}" -c "$(tr_call "$(aj_rev $D)" 1.5)" >"$T/t1.out" 2>"$T/t1.err" & p1=$!
sleep 0.4
"${P[@]}" -c "$(tr_call "$(aj_rev $D)")" >"$T/t2.out" 2>"$T/t2.err" & p2=$!
wait $p1; r1=$?; wait $p2; r2=$?
tr_one_wins DOCUMENT_NOT_DRAFT "12e"
[ "$(aj_status $D)" = "reversed" ] && [ "$(aj_reversals $D)" = "1" ] && [ "$(aj_rentries $D)" = "1" ] || fail "12e: reversed once, one reversal document, one mirror entry"
[ "$(aj_bal 4)" = "10.000000" ] || fail "12e: the stock is restored once (10), is $(aj_bal 4)"
aj_ties "12e"
echo "ok - 12e: two reversals of one posted write-off from two sessions: one wins, the other DOCUMENT_NOT_DRAFT, one reversal, the stock restored once, the ledger ties"
# 12f. allow_negative_stock = false: a reversal restoring the last unit vs a sale of it: the sale WAITS for the item lock and then succeeds on the restored stock
"${P[@]}" -c "update public.companies set settings = settings || '{\"allow_negative_stock\": false}'::jsonb where id = '$TC'" >/dev/null || fail "12f setting"
D=$(aj_draft 5 1) || fail "12f draft"
"${P[@]}" -c "begin; $TCLAIMS select $(aj_post $D)::text; commit;" >/dev/null || fail "12f post"
[ "$(aj_bal 5)" = "0.000000" ] || fail "12f: balance 0 after the write-off"
SALE5="private.apply_stock_move('$TC', '$TB', '$TW', '$(aj_item 5)', null, -1, null, 'sale', 'conc', gen_random_uuid(), null, now())"
rm -f "$T"/t*.err "$T"/t*.out
"${P[@]}" -c "$(tr_call "$(aj_rev $D)" 1.5)" >"$T/t1.out" 2>"$T/t1.err" & p1=$!
sleep 0.4
"${P[@]}" -c "begin; select $SALE5::text; commit;" >"$T/t2.out" 2>"$T/t2.err" & p2=$!
wait $p1; r1=$?; wait $p2; r2=$?
[ $r1 -eq 0 ] && [ $r2 -eq 0 ] || fail "12f: the reversal and the sale should both succeed (the sale waits for the restored stock): $(cat "$T"/t*.err)"
[ "$(aj_bal 5)" = "0.000000" ] && [ "$(aj_status $D)" = "reversed" ] || fail "12f: balance 0 (1 restored, 1 sold), reversed"
"${P[@]}" -c "update public.companies set settings = settings - 'allow_negative_stock' where id = '$TC'" >/dev/null || fail "12f setting off"
TGAP2=$(tr_gap)    # the fixture sale posts no entry: take the gap again
echo "ok - 12f: a reversal restoring the last unit vs a sale of it (strict stock): the sale waits for the item lock, then succeeds, balance 0"
# 12g. two write-offs of the same two items with their lines in OPPOSITE order, each move paused (fixture trigger): both commit, no deadlock.
# The race is real: a writer that processed its lines in line order without locking the items first would take item A then B while the
# other takes B then A, and one session would die with 40P01 (shown red by removing lock_items and the item ordering of the post).
"${P[@]}" <<SQL || fail "12g trigger"
create or replace function public.zz_slow_move() returns trigger language plpgsql as \$f\$ begin perform pg_sleep(1.2); return new; end \$f\$;
create trigger zz_slow_move before insert on public.stock_moves for each row
  when (new.source_type = 'stock_adjustment' and new.item_id in ('$(aj_item 3)', '$(aj_item 4)')) execute function public.zz_slow_move();
SQL
D1=$(aj_draft 3 1 4 1) || fail "12g draft 1"; D2=$(aj_draft 4 1 3 1) || fail "12g draft 2"
B3=$(aj_bal 3); B4=$(aj_bal 4)
rm -f "$T"/t*.err "$T"/t*.out
"${P[@]}" -c "$(tr_call "$(aj_post $D1)")" >"$T/t1.out" 2>"$T/t1.err" & p1=$!
sleep 0.4
"${P[@]}" -c "$(tr_call "$(aj_post $D2)")" >"$T/t2.out" 2>"$T/t2.err" & p2=$!
wait $p1; r1=$?; wait $p2; r2=$?
"${P[@]}" -c "drop trigger zz_slow_move on public.stock_moves; drop function public.zz_slow_move()" >/dev/null || fail "12g trigger cleanup"
[ $r1 -eq 0 ] && [ $r2 -eq 0 ] || fail "12g: both write-offs should succeed, no deadlock: $(cat "$T"/t*.err)"
[ "$(aj_status $D1)$(aj_status $D2)" = "postedposted" ] || fail "12g: both posted"
[ "$(aj_bal 3)" = "$(echo "$B3" | awk '{printf "%.6f", $1 - 2}')" ] && [ "$(aj_bal 4)" = "$(echo "$B4" | awk '{printf "%.6f", $1 - 2}')" ] || fail "12g: each item lost 2, are $(aj_bal 3) / $(aj_bal 4)"
aj_ties "12g"
echo "ok - 12g: two write-offs of the same two items in opposite line orders, every move paused: both commit, no deadlock, the ledger ties"
# 12h / 12i: NON-OWNER members (a storekeeper S who drafts, a manager M with a PIN who approves): edit vs post of one draft
"${P[@]}" <<'SQL' || fail "12h fixture"
do $$
declare v_c uuid; v_s uuid := gen_random_uuid(); v_m uuid := gen_random_uuid(); v_sm uuid; v_mm uuid;
begin
  select company into v_c from public.zz_tr;
  insert into auth.users (id, instance_id, aud, role, email, created_at, updated_at) values
    (v_s, '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'zzajs@x.test', now(), now()),
    (v_m, '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'zzajm@x.test', now(), now());
  insert into public.profiles (user_id, full_name) values (v_s, 'zzajs'), (v_m, 'zzajm') on conflict (user_id) do nothing;
  insert into public.company_members (company_id, user_id, role, all_branches, status) values (v_c, v_s, 'storekeeper', true, 'active') returning id into v_sm;
  insert into public.company_members (company_id, user_id, role, all_branches, status, pin_hash)
    values (v_c, v_m, 'branch_manager', true, 'active', extensions.crypt('4321', extensions.gen_salt('bf'))) returning id into v_mm;
  drop table if exists public.zz_aj;
  create table public.zz_aj (s_u uuid, s_m uuid, m_u uuid, m_m uuid);
  insert into public.zz_aj values (v_s, v_sm, v_m, v_mm);
end $$;
SQL
read -r SU SM MU MM < <("${P[@]}" -F ' ' -c "select s_u, s_m, m_u, m_m from public.zz_aj")
aj_call() { echo "begin; select set_config('request.jwt.claims', '{\"sub\":\"$1\",\"role\":\"authenticated\"}', true); select $2::text; ${3:+select pg_sleep($3);} commit;"; }   # user expr [sleep]
aj_sdraft() { # item qty -> a draft saved by the storekeeper
  "${P[@]}" -c "$(aj_call "$SU" "(public.stock_adjustment_save_draft('$TC', jsonb_build_object('warehouse_id','$TW','reason','lost','lines',jsonb_build_array($(aj_line $1 $2)))) ->> 'id')")" | grep -E '^[0-9a-f-]{36}$'
}
aj_edit() { echo "public.stock_adjustment_save_draft('$TC', jsonb_build_object('id','$1','warehouse_id','$TW','reason','lost','lines',jsonb_build_array($(aj_line $2 $3))))"; }   # draft item qty
aj_ver() { "${P[@]}" -c "select version from public.stock_adjustments where company_id = '$TC' and id = '$1'"; }
aj_qty() { "${P[@]}" -c "select qty from public.stock_adjustment_lines where company_id = '$TC' and adjustment_id = '$1'"; }
aj_token() { # draft [version] -> a bound post token issued by M for S, for the version the PIN dialog DISPLAYS (default: the current one): reason post-v<n> (R38)
  local v="${2:-$(aj_ver $1)}"
  "${P[@]}" -c "$(aj_call "$SU" "(public.approval_request_v2('$TC', '$MM', '4321', 'inventory.adjust', jsonb_build_object('type','stock_write_off','id','$1','reason','post-v$v')) ->> 'approval_token')")" | grep -E '^[A-Za-z0-9_-]{43}$'
}
aj_two() { # session 1 holds its locks until session 2 waits for it, or has ended without waiting: $1 = user1, $2 = expr1, $3 = user2, $4 = expr2
  local n=0
  rm -f "$T"/t*.err "$T"/t*.out "$T/aj_in" "$T/aj_held"; mkfifo "$T/aj_in"
  "${P[@]}" <"$T/aj_in" >"$T/t1.out" 2>"$T/t1.err" & p1=$!
  exec 7>"$T/aj_in"
  printf '%s\n' "begin; select set_config('request.jwt.claims', '{\"sub\":\"$1\",\"role\":\"authenticated\"}', true); select $2::text;" "\\! touch '$T/aj_held'" >&7
  while [ ! -e "$T/aj_held" ] && kill -0 $p1 2>/dev/null; do sleep 0.02; done          # refused: it has ended, and session 2 finds nothing in its way
  PGAPPNAME=zz_aj_second "${P[@]}" -c "$(aj_call "$3" "$4")" >"$T/t2.out" 2>"$T/t2.err" & p2=$!
  while kill -0 $p2 2>/dev/null && [ -e "$T/aj_held" ]; do
    [ -n "$("${P[@]}" -c "select 1 from pg_stat_activity a where a.application_name = 'zz_aj_second' and exists (select 1 from pg_locks l where l.pid = a.pid and not l.granted) and cardinality(pg_blocking_pids(a.pid)) > 0")" ] && { AJ_WAITED=$((AJ_WAITED + 1)); break; }
    n=$((n + 1)); [ $n -lt 1500 ] || fail "aj_two: session 2 neither waits nor ends"
    sleep 0.02
  done
  [ -e "$T/aj_held" ] && echo 'commit;' >&7
  exec 7>&-
  wait $p1; r1=$?; wait $p2; r2=$?
  AJ_PAIRS=$((AJ_PAIRS + 1))
}
AJ_PAIRS=0; AJ_WAITED=0
B6=$(aj_bal 6)
# 12h-A: M posts version 1 (holds the row lock), S's edit waits and is refused: the post made exactly the content M named
D=$(aj_sdraft 6 1) || fail "12h draft A"
aj_two "$MU" "public.stock_adjustment_post('$TC', '$D', jsonb_build_object('version', $(aj_ver $D)))" "$SU" "$(aj_edit $D 6 2)"
tr_one_wins DOCUMENT_NOT_DRAFT "12h-A"
[ $r1 -eq 0 ] && [ "$(aj_status $D)" = "posted" ] && [ "$(aj_qty $D)" = "1.000000" ] && [ "$(aj_ver $D)" = "1" ] || fail "12h-A: the post won with version 1 (qty 1), status $(aj_status $D) qty $(aj_qty $D)"
[ "$(aj_bal 6)" = "$(echo "$B6" | awk '{printf "%.6f", $1 - 1}')" ] || fail "12h-A: exactly the named content (1) left, is $(aj_bal 6) from $B6"
# 12h-B: S's edit goes first (holds the row lock), M's post of version 1 waits and finds version 2: version/stale, nothing written
D=$(aj_sdraft 6 1) || fail "12h draft B"; V0=$(aj_ver $D); B6=$(aj_bal 6)
aj_two "$SU" "$(aj_edit $D 6 2)" "$MU" "public.stock_adjustment_post('$TC', '$D', jsonb_build_object('version', $V0))"
tr_one_wins stale "12h-B"
[ $r1 -eq 0 ] && [ "$(aj_status $D)" = "draft" ] && [ "$(aj_ver $D)" = "2" ] && [ "$(aj_qty $D)" = "2.000000" ] || fail "12h-B: the edit won (draft, version 2, qty 2)"
[ "$(aj_bal 6)" = "$B6" ] && [ "$(aj_entries $D)" = "0" ] || fail "12h-B: nothing was written by the refused post"
aj_ties "12h"
echo "ok - 12h: an edit vs a post (non-owner members, own session, version named) in both orders: the post posts exactly the version it named, or is refused version/stale; nothing is written by the loser"
# 12i-A: S posts with M's token (holds the row lock), S's second session edits: the edit waits and is refused
D=$(aj_sdraft 6 1) || fail "12i draft A"; TK=$(aj_token $D) || fail "12i token A"; B6=$(aj_bal 6)
aj_two "$SU" "public.stock_adjustment_post('$TC', '$D', jsonb_build_object('token', '$TK'))" "$SU" "$(aj_edit $D 6 2)"
tr_one_wins DOCUMENT_NOT_DRAFT "12i-A"
[ $r1 -eq 0 ] && [ "$(aj_status $D)" = "posted" ] && [ "$(aj_qty $D)" = "1.000000" ] || fail "12i-A: the token post won with the content the approver saw (qty 1)"
[ "$(aj_bal 6)" = "$(echo "$B6" | awk '{printf "%.6f", $1 - 1}')" ] || fail "12i-A: exactly 1 left the stock"
# 12i-B: the edit goes first, the post with the token issued for the version BEFORE it is refused (bare INVALID_APPROVER) and the token stays unused
D=$(aj_sdraft 6 1) || fail "12i draft B"; TK=$(aj_token $D) || fail "12i token B"; B6=$(aj_bal 6)
aj_two "$SU" "$(aj_edit $D 6 2)" "$SU" "public.stock_adjustment_post('$TC', '$D', jsonb_build_object('token', '$TK'))"
tr_one_wins INVALID_APPROVER "12i-B"
[ $r1 -eq 0 ] && [ "$(aj_status $D)" = "draft" ] && [ "$(aj_ver $D)" = "2" ] || fail "12i-B: the edit won (draft, version 2)"
[ "$(aj_bal 6)" = "$B6" ] && [ "$(aj_entries $D)" = "0" ] || fail "12i-B: nothing was written by the refused post"
[ "$("${P[@]}" -c "select count(*) from private.approval_tokens where company_id = '$TC' and context ->> 'id' = '$D' and used_at is not null")" = "0" ] || fail "12i-B: the stale token must stay unused"
# 12i-X1: tab A shows version 1, tab B saved version 2, the PIN is entered for the version shown (1) AFTER the edit committed: refused, token unused
D=$(aj_sdraft 6 1) || fail "12i draft X1"; B6=$(aj_bal 6)
"${P[@]}" -c "$(aj_call "$SU" "$(aj_edit $D 6 4.5)")" >/dev/null 2>"$T/t3.err" || fail "12i-X1 edit: $(cat "$T/t3.err")"
TKX=$(aj_token $D 1) || fail "12i token X1"
"${P[@]}" -c "$(aj_call "$SU" "public.stock_adjustment_post('$TC', '$D', jsonb_build_object('token', '$TKX', 'version', 1))")" >/dev/null 2>"$T/t3.err" && fail "12i-X1: a token for version 1 must not post version 2"
grep -q INVALID_APPROVER "$T/t3.err" || fail "12i-X1: INVALID_APPROVER expected: $(cat "$T/t3.err")"
[ "$(aj_status $D)" = "draft" ] && [ "$(aj_bal 6)" = "$B6" ] || fail "12i-X1: nothing written"
[ "$("${P[@]}" -c "select count(*) from private.approval_tokens where company_id = '$TC' and context ->> 'id' = '$D' and used_at is not null")" = "0" ] || fail "12i-X1: the token stays unused"
# 12i-X2: an edit takes its timestamp and COMMITS LATE; the approver looks at the old content (version 1) and his token is issued in between: after the commit the post is refused
D=$(aj_sdraft 6 1) || fail "12i draft X2"; B6=$(aj_bal 6)
rm -f "$T"/t*.err "$T"/t*.out
"${P[@]}" -c "$(aj_call "$SU" "$(aj_edit $D 6 3.25)" 2.5)" >"$T/t1.out" 2>"$T/t1.err" & p1=$!
sleep 0.8
TKX2=$(aj_token $D 1) || fail "12i token X2"     # issued while the edit is uncommitted: the approver still sees version 1
wait $p1 || fail "12i-X2 edit: $(cat "$T/t1.err")"
[ "$(aj_ver $D)" = "2" ] || fail "12i-X2: the edit committed (version 2)"
"${P[@]}" -c "$(aj_call "$SU" "public.stock_adjustment_post('$TC', '$D', jsonb_build_object('token', '$TKX2'))")" >/dev/null 2>"$T/t3.err" && fail "12i-X2: the token issued for version 1 must not post version 2"
grep -q INVALID_APPROVER "$T/t3.err" || fail "12i-X2: INVALID_APPROVER expected: $(cat "$T/t3.err")"
[ "$(aj_status $D)" = "draft" ] && [ "$(aj_bal 6)" = "$B6" ] || fail "12i-X2: nothing written"
# a token with the old reason post (no version) does not match either
TKL=$("${P[@]}" -c "$(aj_call "$SU" "(public.approval_request_v2('$TC', '$MM', '4321', 'inventory.adjust', jsonb_build_object('type','stock_write_off','id','$D','reason','post')) ->> 'approval_token')")" | grep -E '^[A-Za-z0-9_-]{43}$') || fail "12i token legacy"
"${P[@]}" -c "$(aj_call "$SU" "public.stock_adjustment_post('$TC', '$D', jsonb_build_object('token', '$TKL'))")" >/dev/null 2>"$T/t3.err" && fail "12i: a token with reason post (no version) must not post"
grep -q INVALID_APPROVER "$T/t3.err" || fail "12i: INVALID_APPROVER expected for the unversioned token"
B6=$(aj_bal 6)
# and a fresh token (the current version) posts the edited content
D=$(aj_sdraft 6 1) || fail "12i draft B3"
"${P[@]}" -c "$(aj_call "$SU" "$(aj_edit $D 6 2)")" >/dev/null 2>&1 || fail "12i edit B3"
B6=$(aj_bal 6)
TK=$(aj_token $D) || fail "12i token B2"
"${P[@]}" -c "$(aj_call "$SU" "public.stock_adjustment_post('$TC', '$D', jsonb_build_object('token', '$TK'))")" >/dev/null 2>"$T/t3.err" || fail "12i-B: the new token posts: $(cat "$T/t3.err")"
[ "$(aj_status $D)" = "posted" ] && [ "$(aj_bal 6)" = "$(echo "$B6" | awk '{printf "%.6f", $1 - 2}')" ] || fail "12i-B: the edited content (2) left the stock"
aj_ties "12i"
echo "ok - 12i: an edit vs a post with a TOKEN (non-owner members) in both orders: the token post makes the content the approver saw, or the older token is refused INVALID_APPROVER and unused; a new token posts the edit"

# ---------------------------------------------------------------- 13. (T003 Task 8) item import and category moves from two sessions
"${P[@]}" <<'SQL' || fail "13 fixture"
do $$
declare
  v_o uuid := gen_random_uuid(); r jsonb; v_c uuid; v_u uuid;
begin
  insert into auth.users (id, instance_id, aud, role, email, created_at, updated_at)
  values (v_o, '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'zzimp@x.test', now(), now());
  insert into public.profiles (user_id, full_name) values (v_o, 'imp') on conflict (user_id) do nothing;
  perform set_config('request.jwt.claims', jsonb_build_object('sub', v_o::text, 'role', 'authenticated')::text, true);
  r := public.onboarding_create_company(jsonb_build_object('request_id', gen_random_uuid(), 'name', 'IMP', 'branch_name', 'فرع', 'activity_type', 'supermarket'));
  update public.companies set settings = settings - 'allow_negative_stock' where id = (r ->> 'company_id')::uuid;  -- the sections were written for the pre-O37 default (absent = allowed) and set the key where they test it
  perform set_config('request.jwt.claims', '', true);
  v_c := (r ->> 'company_id')::uuid;
  update public.units set allows_fractions = true where company_id = v_c and name_ar in ('حبة', 'كرتونة');  -- O22: the fixtures' quantities are fractional on purpose
  select id into v_u from public.units where company_id = v_c and name_ar = 'حبة';
  drop table if exists public.zz_imp;
  create table public.zz_imp (company uuid, owner uuid, unit uuid);
  insert into public.zz_imp values (v_c, v_o, v_u);
end $$;
SQL
read -r IC IO IU < <("${P[@]}" -F ' ' -c "select company, owner, unit from public.zz_imp")
ICLAIMS="select set_config('request.jwt.claims', '{\"sub\":\"$IO\",\"role\":\"authenticated\"}', true);"
IROWS1="jsonb_build_array(jsonb_build_object('code','IM1','name_ar','صنف 1','base_unit','حبة'), jsonb_build_object('code','IM2','name_ar','صنف 2','base_unit','حبة','barcodes','7000001'))"
IROWS2="jsonb_build_array(jsonb_build_object('code','IM3','name_ar','صنف 3','base_unit','حبة'), jsonb_build_object('code','IM4','name_ar','صنف 4','base_unit','حبة'))"
imp_items() { "${P[@]}" -c "select count(*) from public.items where company_id = '$IC'"; }
imp_jobs() { "${P[@]}" -c "select count(*) from public.import_jobs where company_id = '$IC'"; }
# 13a. one request_id from two sessions: the first holds the import lock (a sleep after the call), the second replays its result
REQ=$(cat /proc/sys/kernel/random/uuid)
"${P[@]}" -c "begin; $ICLAIMS select public.import_items_apply('$IC', jsonb_build_object('request_id','$REQ','rows',$IROWS1))::text; select pg_sleep(1.5); commit;" >"$T/i1.out" 2>"$T/i1.err" & p1=$!
sleep 0.4
"${P[@]}" -c "begin; $ICLAIMS select public.import_items_apply('$IC', jsonb_build_object('request_id','$REQ','rows',$IROWS1))::text; commit;" >"$T/i2.out" 2>"$T/i2.err" & p2=$!
wait $p1; r1=$?; wait $p2; r2=$?
[ $r1 -eq 0 ] && [ $r2 -eq 0 ] || fail "13a: a session failed: $(cat "$T/i1.err" "$T/i2.err")"
grep -q '"replayed": true' "$T/i2.out" || fail "13a: the second session should replay the first, got: $(cat "$T/i2.out")"
grep -q replayed "$T/i1.out" && fail "13a: the first session must not be a replay"
[ "$(imp_items)" = "2" ] && [ "$(imp_jobs)" = "1" ] || fail "13a: expected 2 items and 1 job, got $(imp_items) / $(imp_jobs)"
echo "ok - 13a: item import, same request_id from two sessions: one job, the other session replays it"
# 13b. the same rows without a request_id: the second waits for the lock, then finds the codes taken (duplicate, row by row)
"${P[@]}" -c "begin; $ICLAIMS select public.import_items_apply('$IC', $IROWS2)::text; select pg_sleep(1.5); commit;" >"$T/j1.out" 2>"$T/j1.err" & p1=$!
sleep 0.4
"${P[@]}" -c "begin; $ICLAIMS select public.import_items_apply('$IC', $IROWS2)::text; commit;" >"$T/j2.out" 2>"$T/j2.err" & p2=$!
wait $p1; r1=$?; wait $p2; r2=$?
[ $r1 -eq 0 ] && [ $r2 -ne 0 ] || fail "13b: the first must apply and the second be refused (exit $r1/$r2): $(cat "$T/j1.err" "$T/j2.err")"
grep -q VALIDATION_FAILED "$T/j2.err" && grep -q duplicate "$T/j2.err" || fail "13b: the refusal should be VALIDATION_FAILED with duplicate rows: $(cat "$T/j2.err")"
[ "$(imp_items)" = "4" ] && [ "$(imp_jobs)" = "2" ] || fail "13b: expected 4 items and 2 jobs, got $(imp_items) / $(imp_jobs)"
echo "ok - 13b: item import, same rows from two sessions without a request_id: one applies, the other is refused (duplicate), nothing doubles"
# 13c. an import racing item_upsert for one code: the unique index decides, exactly one item, the loser is DUPLICATE
IUPS="public.item_upsert('$IC', jsonb_build_object('code','IM5','name_ar','x','base_unit_id','$IU','units',jsonb_build_array(jsonb_build_object('unit_id','$IU','factor',1))))"
"${P[@]}" -c "begin; $ICLAIMS select public.import_items_apply('$IC', jsonb_build_array(jsonb_build_object('code','IM5','name_ar','y','base_unit','حبة')))::text; select pg_sleep(1.5); commit;" >"$T/k1.out" 2>"$T/k1.err" & p1=$!
sleep 0.4
"${P[@]}" -c "begin; $ICLAIMS select $IUPS::text; commit;" >"$T/k2.out" 2>"$T/k2.err" & p2=$!
wait $p1; r1=$?; wait $p2; r2=$?
[ $r1 -eq 0 ] && [ $r2 -ne 0 ] || fail "13c: the import (first) must win and item_upsert lose (exit $r1/$r2): $(cat "$T/k1.err" "$T/k2.err")"
grep -q DUPLICATE "$T/k2.err" || fail "13c: the loser should be DUPLICATE: $(cat "$T/k2.err")"
[ "$("${P[@]}" -c "select count(*) from public.items where company_id = '$IC' and lower(code) = 'im5'")" = "1" ] || fail "13c: exactly one item IM5"
echo "ok - 13c: item import vs item_upsert of one code: exactly one item, the loser gets DUPLICATE"
# 13d. two category moves racing into a cycle: one wins, the other is refused parent_id/cycle (the writers take one lock)
CA=$("${P[@]}" -c "$ICLAIMS select public.item_category_upsert('$IC', '{\"name_ar\":\"CA\"}'::jsonb) ->> 'id'" | grep -E '^[0-9a-f-]{36}$')
CB=$("${P[@]}" -c "$ICLAIMS select public.item_category_upsert('$IC', '{\"name_ar\":\"CB\"}'::jsonb) ->> 'id'" | grep -E '^[0-9a-f-]{36}$')
[ -n "$CA" ] && [ -n "$CB" ] || fail "13d: categories"
"${P[@]}" -c "begin; $ICLAIMS select public.item_category_upsert('$IC', jsonb_build_object('id','$CA','parent_id','$CB'))::text; select pg_sleep(1.5); commit;" >"$T/c1.out" 2>"$T/c1.err" & p1=$!
sleep 0.4
"${P[@]}" -c "begin; $ICLAIMS select public.item_category_upsert('$IC', jsonb_build_object('id','$CB','parent_id','$CA'))::text; commit;" >"$T/c2.out" 2>"$T/c2.err" & p2=$!
wait $p1; r1=$?; wait $p2; r2=$?
[ $r1 -eq 0 ] && [ $r2 -ne 0 ] || fail "13d: the first move must win and the second be refused (exit $r1/$r2): $(cat "$T/c1.err" "$T/c2.err")"
grep -q cycle "$T/c2.err" || fail "13d: the loser should be parent_id/cycle: $(cat "$T/c2.err")"
[ "$("${P[@]}" -c "select count(*) from public.item_categories where company_id = '$IC' and parent_id is not null")" = "1" ] || fail "13d: exactly one of the two has a parent"
echo "ok - 13d: two category moves into a cycle: one wins, the other is refused (cycle)"
# 13e. (R39 I-2) the THREE-node race: C is under B; one session moves A under C while another moves B under A. Each move alone is fine, both
# together close the loop A -> C -> B -> A. The two row locks do not meet (no row is written by both), only the company-wide category lock
# makes the second session see the first one's move and refuse parent_id/cycle. (13d alone does not guard that lock: the row locks serialise it.)
EA=$("${P[@]}" -c "$ICLAIMS select public.item_category_upsert('$IC', '{\"name_ar\":\"EA\"}'::jsonb) ->> 'id'" | grep -E '^[0-9a-f-]{36}$')
EB=$("${P[@]}" -c "$ICLAIMS select public.item_category_upsert('$IC', '{\"name_ar\":\"EB\"}'::jsonb) ->> 'id'" | grep -E '^[0-9a-f-]{36}$')
EC=$("${P[@]}" -c "$ICLAIMS select public.item_category_upsert('$IC', jsonb_build_object('name_ar','EC','parent_id','$EB')) ->> 'id'" | grep -E '^[0-9a-f-]{36}$')
[ -n "$EA" ] && [ -n "$EB" ] && [ -n "$EC" ] || fail "13e: categories"
"${P[@]}" -c "begin; $ICLAIMS select public.item_category_upsert('$IC', jsonb_build_object('id','$EA','parent_id','$EC'))::text; select pg_sleep(1.5); commit;" >"$T/e1.out" 2>"$T/e1.err" & p1=$!
sleep 0.4
"${P[@]}" -c "begin; $ICLAIMS select public.item_category_upsert('$IC', jsonb_build_object('id','$EB','parent_id','$EA'))::text; commit;" >"$T/e2.out" 2>"$T/e2.err" & p2=$!
wait $p1; r1=$?; wait $p2; r2=$?
[ $r1 -eq 0 ] && [ $r2 -ne 0 ] || fail "13e: the first move must win and the second be refused (exit $r1/$r2): $(cat "$T/e1.err" "$T/e2.err")"
grep -q cycle "$T/e2.err" || fail "13e: the loser should be parent_id/cycle: $(cat "$T/e2.err")"
[ "$("${P[@]}" -c "with recursive d as (select id from public.item_categories where id = '$EA' union select c.id from public.item_categories c join d on c.parent_id = d.id) select count(*) from d where id = '$EA' and exists (select 1 from public.item_categories x where x.id = '$EA' and x.parent_id is not null and x.parent_id in (select id from d where id <> '$EA')) ")" = "0" ] || fail "13e: the tree has a cycle"
[ "$("${P[@]}" -c "select count(*) from public.item_categories where id in ('$EA','$EB') and parent_id is not null")" = "1" ] || fail "13e: exactly one of A and B was moved"
echo "ok - 13e: three categories (C under B; A under C and B under A at once): one move wins, the other is refused (cycle), the tree stays a tree"
# 13f. (R39 m-2) item_upsert vs the deactivation of the category it references: the item_upsert reads is_active FOR SHARE, then (paused by a fixture
# trigger before the insert) writes. The deactivation (row FOR UPDATE) waits for it and then finds the active item: IN_USE has_items. Without the
# share lock the deactivation commits during the pause and the item lands in an inactive category (shown red by removing the lock).
"${P[@]}" <<'SQL' || fail "13f fixture"
create or replace function public.zz_pause_item() returns trigger language plpgsql as $f$
begin
  if current_setting('zz.pause_item', true) = '1' then perform pg_sleep(1.5); end if;
  return new;
end $f$;
drop trigger if exists zz_pause_item on public.items;
create trigger zz_pause_item before insert on public.items for each row execute function public.zz_pause_item();
SQL
FK=$("${P[@]}" -c "$ICLAIMS select public.item_category_upsert('$IC', '{\"name_ar\":\"FK\"}'::jsonb) ->> 'id'" | grep -E '^[0-9a-f-]{36}$')
[ -n "$FK" ] || fail "13f: category"
IUPS6="public.item_upsert('$IC', jsonb_build_object('code','IM6','name_ar','x','base_unit_id','$IU','category_id','$FK','units',jsonb_build_array(jsonb_build_object('unit_id','$IU','factor',1))))"
"${P[@]}" -c "begin; $ICLAIMS select set_config('zz.pause_item', '1', true); select $IUPS6::text; commit;" >"$T/f1.out" 2>"$T/f1.err" & p1=$!
sleep 0.5
"${P[@]}" -c "begin; $ICLAIMS select public.item_category_upsert('$IC', jsonb_build_object('id','$FK','is_active',false))::text; commit;" >"$T/f2.out" 2>"$T/f2.err" & p2=$!
wait $p1; r1=$?; wait $p2; r2=$?
"${P[@]}" -c "drop trigger if exists zz_pause_item on public.items; drop function if exists public.zz_pause_item();"
[ $r1 -eq 0 ] && [ $r2 -ne 0 ] || fail "13f: the item_upsert must win and the deactivation be refused (exit $r1/$r2): $(cat "$T/f1.err" "$T/f2.err")"
grep -q IN_USE "$T/f2.err" && grep -q has_items "$T/f2.err" || fail "13f: the deactivation should be IN_USE has_items: $(cat "$T/f2.err")"
[ "$("${P[@]}" -c "select is_active from public.item_categories where id = '$FK'")" = "t" ] || fail "13f: the category must still be active"
[ "$("${P[@]}" -c "select count(*) from public.items where company_id = '$IC' and code = 'IM6' and category_id = '$FK'")" = "1" ] || fail "13f: the item must exist in the category"
echo "ok - 13f: item_upsert into a category vs its deactivation: the deactivation waits for the item and is refused (IN_USE has_items), no active item in an inactive category"
# 13g. (R39 round 2, I-A) the IMPORT vs the deactivation of the unit or category it names, in both orders. The import locks the rows it
# references FOR SHARE after its row checks, and counts the inactive ones ABOVE the lock (a filter inside the locked subquery is pushed below
# the lock by the planner, so no active row is ever locked and neither order is protected: shown red against that text).
#  (1) the deactivation holds the row first: the import waits for it, then sees `inactive` and writes nothing;
#  (2) the import is paused before its first item insert, the deactivation arrives: it waits, then finds the item (IN_USE has_items).
"${P[@]}" <<'SQL' || fail "13g fixture"
create or replace function public.zz_pause_item() returns trigger language plpgsql as $f$
begin
  if current_setting('zz.pause_item', true) = '1' then perform pg_sleep(1.5); end if;
  return new;
end $f$;
drop trigger if exists zz_pause_item on public.items;
create trigger zz_pause_item before insert on public.items for each row execute function public.zz_pause_item();
SQL
# G13_ALL=1 reports every failing case instead of stopping at the first (used to show all four red against the old text)
g13f() { if [ -n "${G13_ALL:-}" ]; then echo "RED: $1"; else fail "$1"; fi; }
g13() {   # $1 = u | c, $2 = 1 | 2 (the order), $3 = name
  local kind=$1 ord=$2 nm=$3 ref id code="IG$1$2" row deact
  "${P[@]}" -c "delete from private.rate_hits where key like 'c:$IC:%'" >/dev/null
  if [ "$kind" = u ]; then
    id=$("${P[@]}" -c "$ICLAIMS select public.unit_upsert('$IC', jsonb_build_object('name_ar','$nm')) ->> 'id'" | grep -E '^[0-9a-f-]{36}$')
    row="jsonb_build_object('code','$code','name_ar','x','base_unit','$nm')"
    deact="public.unit_upsert('$IC', jsonb_build_object('id','$id','is_active',false))"
  else
    id=$("${P[@]}" -c "$ICLAIMS select public.item_category_upsert('$IC', jsonb_build_object('name_ar','$nm')) ->> 'id'" | grep -E '^[0-9a-f-]{36}$')
    row="jsonb_build_object('code','$code','name_ar','x','base_unit','حبة','category','$nm')"
    deact="public.item_category_upsert('$IC', jsonb_build_object('id','$id','is_active',false))"
  fi
  [ -n "$id" ] || { g13f "13g($kind$ord): fixture row"; return 0; }
  local imp="public.import_items_apply('$IC', jsonb_build_array($row))"
  rm -f "$T"/g1.* "$T"/g2.*
  if [ "$ord" = 1 ]; then
    "${P[@]}" -c "begin; $ICLAIMS select $deact::text; select pg_sleep(1.5); commit;" >"$T/g1.out" 2>"$T/g1.err" & p1=$!
    sleep 0.4
    "${P[@]}" -c "begin; $ICLAIMS select $imp::text; commit;" >"$T/g2.out" 2>"$T/g2.err" & p2=$!
    wait $p1; r1=$?; wait $p2; r2=$?
    [ $r1 -eq 0 ] && [ $r2 -ne 0 ] || { g13f "13g($kind$ord): the deactivation (first) must win and the import be refused (exit $r1/$r2): $(cat "$T/g1.err" "$T/g2.err")"; return 0; }
    grep -q inactive "$T/g2.err" || { g13f "13g($kind$ord): the import should be refused rows/inactive: $(cat "$T/g2.err")"; return 0; }
    [ "$("${P[@]}" -c "select count(*) from public.items where company_id = '$IC' and code = '$code'")" = "0" ] || { g13f "13g($kind$ord): no item may be written"; return 0; }
  else
    "${P[@]}" -c "begin; $ICLAIMS select set_config('zz.pause_item', '1', true); select $imp::text; commit;" >"$T/g1.out" 2>"$T/g1.err" & p1=$!
    sleep 0.6
    "${P[@]}" -c "begin; $ICLAIMS select $deact::text; commit;" >"$T/g2.out" 2>"$T/g2.err" & p2=$!
    wait $p1; r1=$?; wait $p2; r2=$?
    [ $r1 -eq 0 ] && [ $r2 -ne 0 ] || { g13f "13g($kind$ord): the import (first) must win and the deactivation be refused (exit $r1/$r2): $(cat "$T/g1.err" "$T/g2.err")"; return 0; }
    grep -q IN_USE "$T/g2.err" && grep -q has_items "$T/g2.err" || { g13f "13g($kind$ord): the deactivation should be IN_USE has_items: $(cat "$T/g2.err")"; return 0; }
    [ "$("${P[@]}" -c "select count(*) from public.items where company_id = '$IC' and code = '$code'")" = "1" ] || { g13f "13g($kind$ord): the item exists"; return 0; }
  fi
  # never an active item on an inactive unit or category
  [ "$("${P[@]}" -c "select count(*) from public.items i where i.company_id = '$IC' and i.is_active and (exists (select 1 from public.units u where u.id = i.base_unit_id and not u.is_active) or exists (select 1 from public.item_categories c where c.id = i.category_id and not c.is_active))")" = "0" ] || { g13f "13g($kind$ord): an active item references an inactive unit or category"; return 0; }
}
g13 u 1 G1U; g13 u 2 G2U; g13 c 1 G3C; g13 c 2 G4C
"${P[@]}" -c "drop trigger if exists zz_pause_item on public.items; drop function if exists public.zz_pause_item();"
echo "ok - 13g: item import vs the deactivation of a unit and of a category, both orders: the import is refused (inactive) or the deactivation is refused (IN_USE has_items); no active item on an inactive row"

# ---------------------------------------------------------------- 14. (T003 9c, O22/R52, review m-3) a unit's allows_fractions turned off while a save adds a fraction
# The quantity paths take the unit row FOR SHARE (private.qty_fraction_check) before they accept a fraction; item_upsert takes the BASE unit row
# FOR SHARE before it accepts a non-integer factor; unit_upsert takes the row FOR UPDATE and only then looks for open fractions and for such
# factors. Both orders, for each pair: exactly one wins and the other gives the project's answer; never a fraction on a whole-only unit.
read -r FV FY < <("${P[@]}" -F ' ' -c "begin; $TCLAIMS
  select (public.unit_upsert('$TC', '{\"name_ar\":\"علبة ك\",\"allows_fractions\":true}'::jsonb) ->> 'id'),
         (public.unit_upsert('$TC', '{\"name_ar\":\"صندوق ك\",\"allows_fractions\":true}'::jsonb) ->> 'id');
  commit;" | grep -E '^[0-9a-f-]{36} ') || fail "14 fixture units"
FI=$("${P[@]}" -c "begin; $TCLAIMS select public.item_upsert('$TC', jsonb_build_object('code','FR1','name_ar','FR1','kind','stock','base_unit_id','$TU','price_currency','SDG','track_batches',false,'is_weighed',false,
       'units', jsonb_build_array(jsonb_build_object('unit_id','$TU','factor',1), jsonb_build_object('unit_id','$FV','factor',2)))) ->> 'id'; commit;" | grep -E '^[0-9a-f-]{36}$') || fail "14 fixture item"
fr_save() { echo "public.stock_transfer_save_draft('$TC', jsonb_build_object('source_warehouse_id','$TW','dest_warehouse_id','$TW2','lines',jsonb_build_array(jsonb_build_object('item_id','$FI','unit_id','$FV','qty',1.5))))"; }
fr_off() { echo "public.unit_upsert('$TC', jsonb_build_object('id','$1','allows_fractions',false))"; }
fr_item() { echo "public.item_upsert('$TC', jsonb_build_object('code','$1','name_ar','$1','kind','stock','base_unit_id','$FY','price_currency','SDG','track_batches',false,'is_weighed',false,
            'units', jsonb_build_array(jsonb_build_object('unit_id','$FY','factor',1), jsonb_build_object('unit_id','$TU','factor',0.5))))"; }
fr_race() { # label, first call, second call, the winner (1|2), what the loser says
  rm -f "$T"/t*.err "$T"/t*.out
  "${P[@]}" -c "$(tr_call "$2" 1.5)" >"$T/t1.out" 2>"$T/t1.err" & p1=$!
  sleep 0.4
  "${P[@]}" -c "$(tr_call "$3")" >"$T/t2.out" 2>"$T/t2.err" & p2=$!
  wait $p1; r1=$?; wait $p2; r2=$?
  { [ $r1 -eq 0 ] && [ $r2 -ne 0 ]; } || fail "$1: the first session must win and the second be refused (exit $r1/$r2): $(cat "$T"/t*.err)"
  grep -q "$4" "$T/t2.err" || fail "$1: the second should say $4: $(cat "$T/t2.err")"
}
# 14a. a save of 1.5 in the unit first (holding it), then off: off waits and finds the open draft
fr_race "14a" "$(fr_save)" "$(fr_off "$FV")" 1 fractions_in_use
"${P[@]}" -c "update public.stock_transfers set status = 'cancelled', cancelled_at = now() where company_id = '$TC' and id in (select transfer_id from public.stock_transfer_lines where unit_id = '$FV')" >/dev/null
# 14b. off first (holding the row), then the save: the save waits and finds the flag off
fr_race "14b" "$(fr_off "$FV")" "$(fr_save)" 1 fraction_not_allowed
[ "$("${P[@]}" -c "select count(*) from public.stock_transfer_lines l join public.stock_transfers t on t.id = l.transfer_id where l.unit_id = '$FV' and t.status in ('draft','sent') and l.qty <> trunc(l.qty)")" = "0" ] || fail "14b: an open fraction on a whole-only unit"
# 14c. an item with a factor of 0.5 on base Y first, then Y off: off waits and finds the item (fractional_factors)
fr_race "14c" "$(fr_item FR2)" "$(fr_off "$FY")" 1 fractional_factors
"${P[@]}" -c "delete from public.item_units where item_id = (select id from public.items where company_id = '$TC' and code = 'FR2'); delete from public.items where company_id = '$TC' and code = 'FR2'" >/dev/null
# 14d. Y off first, then the item: the item waits and finds the base whole-only (fraction_base)
fr_race "14d" "$(fr_off "$FY")" "$(fr_item FR3)" 1 fraction_base
[ "$("${P[@]}" -c "select count(*) from public.items i join public.item_units iu on iu.item_id = i.id join public.units u on u.id = i.base_unit_id where i.company_id = '$TC' and iu.factor <> trunc(iu.factor) and not u.allows_fractions")" = "0" ] || fail "14d: a fractional factor on a whole-only base"
echo "ok - 14: allows_fractions turned off vs a save adding a fraction and vs an item adding a fractional factor, both orders: one wins, the other fractions_in_use / fraction_not_allowed / fractional_factors / fraction_base; never a fraction on a whole-only unit"

# ---------------------------------------------------------------- 15. (T003 9c, R54) a base unit's fractions turned off while a save adds a fractional BASE quantity
# A line of 0.5 kilo of a piece-based item is half a piece. The save takes the BASE unit row FOR SHARE before it accepts that (the flag is
# what allows it); unit_upsert takes it FOR UPDATE and then looks for open lines whose base quantity is fractional. Both orders.
read -r GP GK < <("${P[@]}" -F ' ' -c "begin; $TCLAIMS
  select (public.unit_upsert('$TC', '{\"name_ar\":\"قطعة ك\",\"allows_fractions\":true}'::jsonb) ->> 'id'),
         (select id from public.units where company_id = '$TC' and name_ar = 'كيلو');
  commit;" | grep -E '^[0-9a-f-]{36} ') || fail "15 fixture units"
GI=$("${P[@]}" -c "begin; $TCLAIMS select public.item_upsert('$TC', jsonb_build_object('code','GR1','name_ar','GR1','kind','stock','base_unit_id','$GP','price_currency','SDG','track_batches',false,'is_weighed',false,
       'units', jsonb_build_array(jsonb_build_object('unit_id','$GP','factor',1), jsonb_build_object('unit_id','$GK','factor',1)))) ->> 'id'; commit;" | grep -E '^[0-9a-f-]{36}$') || fail "15 fixture item"
gr_save() { echo "public.stock_transfer_save_draft('$TC', jsonb_build_object('source_warehouse_id','$TW','dest_warehouse_id','$TW2','lines',jsonb_build_array(jsonb_build_object('item_id','$GI','unit_id','$GK','qty',0.5))))"; }
# 15a. the save first (holding the base row), then off: off waits and finds the open draft's half piece
fr_race "15a" "$(gr_save)" "$(fr_off "$GP")" 1 fractions_in_use
"${P[@]}" -c "update public.stock_transfers set status = 'cancelled', cancelled_at = now() where company_id = '$TC' and id in (select transfer_id from public.stock_transfer_lines where item_id = '$GI')" >/dev/null
# 15b. off first (holding the row), then the save: the save waits and finds the base whole-only
fr_race "15b" "$(fr_off "$GP")" "$(gr_save)" 1 fraction_base_qty
[ "$("${P[@]}" -c "select count(*) from public.stock_transfer_lines l join public.stock_transfers t on t.id = l.transfer_id where l.item_id = '$GI' and t.status in ('draft','sent') and l.base_qty <> trunc(l.base_qty)")" = "0" ] || fail "15b: an open fractional base quantity on a whole-only base"
echo "ok - 15: a base unit's fractions turned off vs a save adding a fractional base quantity, both orders: one wins, the other fractions_in_use / fraction_base_qty"

# ---------------------------------------------------------------- 16. (final fix wave, DB I-2) branch scope on the locked row
"${P[@]}" <<'SQL' || fail "16 fixture"
do $$
declare v_c uuid; v_b2 uuid; v_k uuid := gen_random_uuid(); v_s uuid := gen_random_uuid(); v_mk uuid; v_ms uuid;
begin
  select company into v_c from public.zz_tr;
  select id into v_b2 from public.branches where company_id = v_c and code = 'B2';
  insert into auth.users (id, instance_id, aud, role, email, created_at, updated_at) values
    (v_k, '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'zzscm@x.test', now(), now()),
    (v_s, '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'zzscs@x.test', now(), now());
  insert into public.profiles (user_id, full_name) values (v_k, 'zzscm'), (v_s, 'zzscs') on conflict (user_id) do nothing;
  insert into public.company_members (company_id, user_id, role, all_branches, status) values (v_c, v_k, 'branch_manager', false, 'active') returning id into v_mk;
  insert into public.company_members (company_id, user_id, role, all_branches, status) values (v_c, v_s, 'storekeeper', false, 'active') returning id into v_ms;
  insert into public.member_branches (company_id, member_id, branch_id) values (v_c, v_mk, v_b2), (v_c, v_ms, v_b2);
  drop table if exists public.zz_sc;
  create table public.zz_sc (k_u uuid, s_u uuid);
  insert into public.zz_sc values (v_k, v_s);
end $$;
SQL
read -r SCK SCS < <("${P[@]}" -F ' ' -c "select k_u, s_u from public.zz_sc")
sc_wdraft() { # a write-off draft of AJ6 x1 in WB2 (branch B2), saved by the owner
  "${P[@]}" -c "begin; $TCLAIMS select (public.stock_adjustment_save_draft('$TC', jsonb_build_object('warehouse_id','$TW2','reason','lost','lines',jsonb_build_array($(aj_line 6 1)))) ->> 'id'); commit;" | grep -E '^[0-9a-f-]{36}$'
}
sc_wmove() { echo "public.stock_adjustment_save_draft('$TC', jsonb_build_object('id','$1','warehouse_id','$TW','reason','lost','lines',jsonb_build_array($(aj_line 6 1))))"; }   # the same draft moved to W (main)
sc_wpost() { echo "public.stock_adjustment_post('$TC', '$1', jsonb_build_object('version', $2))"; }
sc_wbranch() { "${P[@]}" -c "select b.code from public.stock_adjustments a join public.branches b on b.id = a.branch_id where a.company_id = '$TC' and a.id = '$1'"; }
sc_tdraft() { # a transfer draft TR6 x1 from WB2 (branch B2) to W, saved by the owner
  "${P[@]}" -c "begin; $TCLAIMS select (public.stock_transfer_save_draft('$TC', jsonb_build_object('source_warehouse_id','$TW2','dest_warehouse_id','$TW','lines',jsonb_build_array(jsonb_build_object('item_id','$(tr_item 6)','unit_id','$TU','qty',1)))) ->> 'id'); commit;" | grep -E '^[0-9a-f-]{36}$'
}
sc_tmove() { echo "public.stock_transfer_save_draft('$TC', jsonb_build_object('id','$1','source_warehouse_id','$TW','dest_warehouse_id','$TW2','lines',jsonb_build_array(jsonb_build_object('item_id','$(tr_item 6)','unit_id','$TU','qty',1))))"; }   # moved: source W (main)
sc_tstatus() { "${P[@]}" -c "select t.status || ':' || b.code from public.stock_transfers t join public.branches b on b.id = t.source_branch_id where t.company_id = '$TC' and t.id = '$1'"; }
B6=$(aj_bal 6)
# 16a. owner moves the write-off draft to MAIN (holding the row); the B2 manager's post of the moved version waits, then BRANCH_OUT_OF_SCOPE
D=$(sc_wdraft) || fail "16a draft"
aj_two "$TO" "$(sc_wmove $D)" "$SCK" "$(sc_wpost $D 2)"
tr_one_wins BRANCH_OUT_OF_SCOPE "16a"
[ $r1 -eq 0 ] && [ "$(aj_status $D)" = "draft" ] && [ "$(sc_wbranch $D)" = "MAIN" ] && [ "$(aj_entries $D)" = "0" ] && [ "$(aj_bal 6)" = "$B6" ] \
  || fail "16a: the write-off stays a draft in MAIN, nothing posted (status $(aj_status $D), branch $(sc_wbranch $D))"
# 16b. the other order: the B2 manager posts first (in B2), the owner's move waits and is refused DOCUMENT_NOT_DRAFT
D=$(sc_wdraft) || fail "16b draft"
aj_two "$SCK" "$(sc_wpost $D 1)" "$TO" "$(sc_wmove $D)"
tr_one_wins DOCUMENT_NOT_DRAFT "16b"
[ $r1 -eq 0 ] && [ "$(aj_status $D)" = "posted" ] && [ "$(sc_wbranch $D)" = "B2" ] || fail "16b: the post in B2 won (status $(aj_status $D), branch $(sc_wbranch $D))"
[ "$(aj_bal 6)" = "$B6" ] || fail "16b: nothing left MAIN (the write-off was in WB2)"
aj_ties "16b"
echo "ok - 16a/b: a write-off post by a B2-only manager vs the owner moving the draft to MAIN, both orders: refused BRANCH_OUT_OF_SCOPE on the moved row (draft stays in MAIN), or the post in B2 wins and the move is refused DOCUMENT_NOT_DRAFT"
# 16c. write-off cancel by a B2-only storekeeper vs the move, both orders
D=$(sc_wdraft) || fail "16c draft"
aj_two "$TO" "$(sc_wmove $D)" "$SCS" "public.stock_adjustment_cancel('$TC', '$D')"
tr_one_wins BRANCH_OUT_OF_SCOPE "16c owner first"
[ "$(aj_status $D)" = "draft" ] && [ "$(sc_wbranch $D)" = "MAIN" ] || fail "16c: the moved draft is not cancelled (status $(aj_status $D))"
D=$(sc_wdraft) || fail "16c draft 2"
aj_two "$SCS" "public.stock_adjustment_cancel('$TC', '$D')" "$TO" "$(sc_wmove $D)"
tr_one_wins DOCUMENT_NOT_DRAFT "16c storekeeper first"
[ "$(aj_status $D)" = "cancelled" ] && [ "$(sc_wbranch $D)" = "B2" ] || fail "16c: the cancel in B2 won (status $(aj_status $D))"
echo "ok - 16c: a write-off cancel by a B2-only storekeeper vs the owner moving the draft to MAIN, both orders: refused BRANCH_OUT_OF_SCOPE on the moved row, or the cancel in B2 wins"
# 16d. transfer cancel by a B2-only storekeeper vs the owner moving the draft's source to MAIN, both orders
X=$(sc_tdraft) || fail "16d draft"
aj_two "$TO" "$(sc_tmove $X)" "$SCS" "public.stock_transfer_cancel('$TC', '$X')"
tr_one_wins BRANCH_OUT_OF_SCOPE "16d owner first"
[ "$(sc_tstatus $X)" = "draft:MAIN" ] || fail "16d: the moved transfer draft is not cancelled ($(sc_tstatus $X))"
X=$(sc_tdraft) || fail "16d draft 2"
aj_two "$SCS" "public.stock_transfer_cancel('$TC', '$X')" "$TO" "$(sc_tmove $X)"
tr_one_wins DOCUMENT_NOT_DRAFT "16d storekeeper first"
[ "$(sc_tstatus $X)" = "cancelled:B2" ] || fail "16d: the cancel in B2 won ($(sc_tstatus $X))"
echo "ok - 16d: a transfer cancel by a B2-only storekeeper vs the owner moving the draft's source to MAIN, both orders: refused BRANCH_OUT_OF_SCOPE on the moved row, or the cancel in B2 wins"
# ---------------------------------------------------------------- 17. (final fix wave, DB I-1) base unit change vs a save of the item
"${P[@]}" <<'SQL' || fail "17 fixture"
do $$
declare v_c uuid; v_o uuid; v_box uuid; v_kg uuid; i int;
begin
  select company, owner into v_c, v_o from public.zz_tr;
  perform set_config('request.jwt.claims', jsonb_build_object('sub', v_o::text, 'role', 'authenticated')::text, true);
  v_box := (public.unit_upsert(v_c, '{"name_ar":"صندوق تزامن","allows_fractions":false}'::jsonb) ->> 'id')::uuid;
  select id into v_kg from public.units where company_id = v_c and name_ar = 'كيلو';
  for i in 1..2 loop
    perform public.item_upsert(v_c, jsonb_build_object('code', 'BX' || i, 'name_ar', 'BX' || i, 'kind', 'stock', 'base_unit_id', v_kg,
      'units', jsonb_build_array(jsonb_build_object('unit_id', v_kg, 'factor', 1), jsonb_build_object('unit_id', v_box, 'factor', 1))));
  end loop;
  perform set_config('request.jwt.claims', '', true);
  drop table if exists public.zz_bx;
  create table public.zz_bx (box uuid, kg uuid);
  insert into public.zz_bx values (v_box, v_kg);
end $$;
SQL
read -r BXB BXK < <("${P[@]}" -F ' ' -c "select box, kg from public.zz_bx")
bx_item() { "${P[@]}" -c "select id from public.items where company_id = '$TC' and code = 'BX$1'"; }
bx_save() { echo "public.stock_adjustment_save_draft('$TC', jsonb_build_object('warehouse_id','$TW','reason','lost','lines',jsonb_build_array(jsonb_build_object('item_id','$(bx_item $1)','unit_id','$BXK','qty',2.5))))"; }
bx_rebase() { echo "public.item_upsert('$TC', jsonb_build_object('id','$(bx_item $1)','base_unit_id','$BXB','units',jsonb_build_array(jsonb_build_object('unit_id','$BXB','factor',1),jsonb_build_object('unit_id','$BXK','factor',1))))"; }
bx_base() { "${P[@]}" -c "select u.name_ar from public.items i join public.units u on u.id = i.base_unit_id where i.company_id = '$TC' and i.code = 'BX$1'"; }
bx_lines() { "${P[@]}" -c "select count(*) from public.stock_adjustment_lines where company_id = '$TC' and item_id = '$(bx_item $1)'"; }
# 17a. the save first: item_upsert waits, then sees the open draft
aj_two "$TO" "$(bx_save 1)" "$TO" "$(bx_rebase 1)"
tr_one_wins open_documents "17a"
[ $r1 -eq 0 ] && [ "$(bx_base 1)" = "كيلو" ] && [ "$(bx_lines 1)" = "1" ] || fail "17a: the save won, the item keeps its kilo base (base $(bx_base 1))"
# 17b. item_upsert first: the save waits, reads the new whole-only base and refuses 2.5 kilo (= 2.5 boxes)
aj_two "$TO" "$(bx_rebase 2)" "$TO" "$(bx_save 2)"
tr_one_wins fraction_base_qty "17b"
[ $r1 -eq 0 ] && [ "$(bx_base 2)" = "صندوق تزامن" ] && [ "$(bx_lines 2)" = "0" ] || fail "17b: the base change won, no line in the old base (base $(bx_base 2), lines $(bx_lines 2))"
echo "ok - 17: a base-unit change vs a write-off save of the item, both orders: the save wins and item_upsert is refused open_documents, or item_upsert wins and the save reads the new base (fraction_base_qty); never a quantity stored in the old base"
# ---------------------------------------------------------------- 18. (final fix wave, M-10) a start claiming X vs a record creating X's lazy line on another count
"${P[@]}" <<'SQL' || fail "18 fixture"
do $$
declare v_c uuid; v_o uuid; v_b uuid; v_u uuid; v_wh uuid; v_1 uuid := gen_random_uuid(); v_2 uuid := gen_random_uuid();
begin
  select company, owner, b, u into v_c, v_o, v_b, v_u from public.zz_tr;
  perform set_config('request.jwt.claims', jsonb_build_object('sub', v_o::text, 'role', 'authenticated')::text, true);
  v_wh := (public.warehouse_upsert(v_c, jsonb_build_object('branch_id', v_b, 'code', 'WCH', 'name_ar', 'مخزن الجرد المتزامن')) ->> 'id')::uuid;
  perform set_config('request.jwt.claims', '', true);
  insert into public.items (id, company_id, code, name_ar, base_unit_id) values (v_1, v_c, 'CNH1', 'CNH1', v_u), (v_2, v_c, 'CNH2', 'CNH2', v_u);
  insert into public.item_units (company_id, item_id, unit_id, factor) values (v_c, v_1, v_u, 1), (v_c, v_2, v_u, 1);
  perform private.apply_stock_move(v_c, v_b, v_wh, v_1, null, 5, 2, 'purchase_receipt', 'fixture', gen_random_uuid(), null, now());
  drop table if exists public.zz_ch;
  create table public.zz_ch (wh uuid, i1 uuid, i2 uuid);
  insert into public.zz_ch values (v_wh, v_1, v_2);
end $$;
SQL
read -r CHW CH1 CH2 < <("${P[@]}" -F ' ' -c "select wh, i1, i2 from public.zz_ch")
# count B: the whole warehouse (its sheet holds CNH1 only: CNH2 has no stock yet)
CHB=$("${P[@]}" -c "begin; $TCLAIMS select (public.stock_count_start('$TC', '$CHW', '{}'::jsonb) ->> 'id'); commit;" | grep -E '^[0-9a-f-]{36}$') || fail "18 count B"
"${P[@]}" -c "select private.apply_stock_move('$TC', '$TB', '$CHW', '$CH2', null, 3, 2, 'purchase_receipt', 'fixture', gen_random_uuid(), null, now())" >/dev/null || fail "18 receipt"
aj_two "$TO" "(public.stock_count_start('$TC', '$CHW', jsonb_build_object('item_ids', jsonb_build_array('$CH2'))) ->> 'id')" \
       "$TO" "public.stock_count_record('$TC', '$CHB', jsonb_build_array(jsonb_build_object('item_id','$CH2','counted_qty',3)))"
tr_one_wins item_in_open_count "18"
[ $r1 -eq 0 ] || fail "18: the start (count A) should win"
CHA=$(grep -E '^[0-9a-f-]{36}$' "$T/t1.out" | head -1)
[ "$("${P[@]}" -c "select count(*) from public.stock_count_open_items where company_id = '$TC' and warehouse_id = '$CHW' and item_id = '$CH2'")" = "1" ] \
  && [ "$("${P[@]}" -c "select count_id from public.stock_count_open_items where company_id = '$TC' and warehouse_id = '$CHW' and item_id = '$CH2'")" = "$CHA" ] \
  && [ "$("${P[@]}" -c "select count(*) from public.stock_count_lines where count_id = '$CHB' and item_id = '$CH2'")" = "0" ] \
  || fail "18: CNH2 is held by count A only, and count B has no line of it"
"${P[@]}" -c "begin; $TCLAIMS select public.stock_count_cancel('$TC', '$CHA')::text; select public.stock_count_cancel('$TC', '$CHB')::text; commit;" >/dev/null || fail "18 cleanup"
echo "ok - 18: a start claiming X vs a record creating X's lazy line on another open count: the record is refused item_in_open_count, X is held by one count"

# ---------------------------------------------------------------- 19. (SV-a, O25 to O28) manual stock vouchers from two sessions
"${P[@]}" <<'SQL' || fail "19 fixture"
do $$
declare v_c uuid; v_b uuid; v_w uuid; v_u uuid; i int; v_i uuid;
begin
  select company, b, w, u into v_c, v_b, v_w, v_u from public.zz_tr;
  for i in 1..4 loop
    v_i := gen_random_uuid();
    insert into public.items (id, company_id, code, name_ar, base_unit_id) values (v_i, v_c, 'SV' || i, 'SV' || i, v_u);
    insert into public.item_units (company_id, item_id, unit_id, factor) values (v_c, v_i, v_u, 1);
    perform private.apply_stock_move(v_c, v_b, v_w, v_i, null, case when i = 3 then 1 else 10 end, 12.3456, 'purchase_receipt', 'fixture', gen_random_uuid(), null, now());
  end loop;
end $$;
SQL
sv_item() { "${P[@]}" -c "select id from public.items where company_id = '$TC' and code = 'SV$1'"; }
SVR=$("${P[@]}" -c "select id from public.stock_voucher_reasons where company_id = '$TC' and direction = 'issue' and name_ar = 'أخرى'")
[ -n "$SVR" ] || fail "19: the seeded issue reason is missing"
sv_line() { echo "jsonb_build_object('item_id','$(sv_item $1)','unit_id','$TU','qty',$2)"; }
sv_draft() { # item qty -> the draft's id (saved by the owner)
  "${P[@]}" -c "begin; $TCLAIMS select (public.stock_voucher_save_draft('$TC', jsonb_build_object('direction','issue','warehouse_id','$TW','reason_id','$SVR','lines',jsonb_build_array($(sv_line $1 $2)))) ->> 'id'); commit;" | grep -E '^[0-9a-f-]{36}$'
}
sv_post_e() { echo "public.stock_voucher_post('$TC', '$1', $(aj_rq "${2:-}"))"; }
sv_status() { "${P[@]}" -c "select status from public.stock_vouchers where company_id = '$TC' and id = '$1'"; }
sv_entries() { "${P[@]}" -c "select count(*) from public.journal_entries where company_id = '$TC' and source_type = 'stock_voucher' and source_id = '$1'"; }
sv_bal() { "${P[@]}" -c "select coalesce(sum(qty), 0) from public.stock_balances where company_id = '$TC' and warehouse_id = '$TW' and item_id = '$(sv_item $1)'"; }
TGAP3=$(tr_gap)
sv_ties() { # the gap stock value - ledger(inventory) did not move, balance = sum(moves)
  [ "$(tr_gap)" = "$TGAP3" ] || fail "$1: the gap between stock value and ledger(inventory) moved: $TGAP3 -> $(tr_gap)"
  bad=$("${P[@]}" -c "select count(*) from (select item_id, warehouse_id, batch_id, sum(qty) from public.stock_moves where company_id = '$TC' group by 1, 2, 3
                       except select item_id, warehouse_id, batch_id, qty from public.stock_balances where company_id = '$TC') x")
  [ "$bad" = "0" ] || fail "$1: balance != sum(moves)"
}
# 19a. two posts of one draft
V=$(sv_draft 1 3) || fail "19a draft"
aj_two "$TO" "$(sv_post_e $V)" "$TO" "$(sv_post_e $V)"
tr_one_wins DOCUMENT_NOT_DRAFT "19a"
[ "$(sv_status $V)" = "posted" ] && [ "$(sv_entries $V)" = "1" ] && [ "$(sv_bal 1)" = "7.000000" ] \
  && [ "$("${P[@]}" -c "select count(*) from public.stock_moves where company_id = '$TC' and source_type = 'stock_voucher' and source_id = '$V'")" = "1" ] \
  || fail "19a: one entry, one move, the stock left once (status $(sv_status $V), balance $(sv_bal 1))"
sv_ties "19a"
# 19b. one request id from two sessions: the second waits for the document row, then replays the stored result
V=$(sv_draft 2 4) || fail "19b draft"
RQ=$(cat /proc/sys/kernel/random/uuid)
aj_two "$TO" "$(sv_post_e $V $RQ)" "$TO" "$(sv_post_e $V $RQ)"
[ $r1 -eq 0 ] && [ $r2 -eq 0 ] || fail "19b: both sessions must succeed (the second replays): $(cat "$T"/t*.err)"
grep -q '"replayed": true\|"replayed":true' "$T/t2.out" || fail "19b: the second session should be a replay: $(cat "$T/t2.out")"
[ "$(sv_entries $V)" = "1" ] && [ "$(sv_bal 2)" = "6.000000" ] || fail "19b: one entry, the stock left once (balance $(sv_bal 2))"
sv_ties "19b"
# 19c. the last unit issued by two drafts with allow_negative_stock = false
"${P[@]}" -c "update public.companies set settings = settings || '{\"allow_negative_stock\": false}'::jsonb where id = '$TC'" >/dev/null || fail "19c setting"
V1=$(sv_draft 3 1) || fail "19c draft 1"; V2=$(sv_draft 3 1) || fail "19c draft 2"
aj_two "$TO" "$(sv_post_e $V1)" "$TO" "$(sv_post_e $V2)"
tr_one_wins INSUFFICIENT_STOCK "19c"
[ "$(sv_bal 3)" = "0.000000" ] && [ "$(( $(sv_entries $V1) + $(sv_entries $V2) ))" = "1" ] || fail "19c: balance 0 and one entry (balance $(sv_bal 3))"
sv_ties "19c"
"${P[@]}" -c "update public.companies set settings = settings - 'allow_negative_stock' where id = '$TC'" >/dev/null || fail "19c setting reset"
# 19d. post vs cancel of one draft, both orders
V=$(sv_draft 4 2) || fail "19d draft"
aj_two "$TO" "$(sv_post_e $V)" "$TO" "public.stock_voucher_cancel('$TC', '$V')"
tr_one_wins DOCUMENT_NOT_DRAFT "19d post first"
[ "$(sv_status $V)" = "posted" ] && [ "$(sv_entries $V)" = "1" ] && [ "$(sv_bal 4)" = "8.000000" ] || fail "19d: the post won (status $(sv_status $V), balance $(sv_bal 4))"
V=$(sv_draft 4 2) || fail "19d draft 2"
aj_two "$TO" "public.stock_voucher_cancel('$TC', '$V')" "$TO" "$(sv_post_e $V)"
tr_one_wins DOCUMENT_NOT_DRAFT "19d cancel first"
[ "$(sv_status $V)" = "cancelled" ] && [ "$(sv_entries $V)" = "0" ] && [ "$(sv_bal 4)" = "8.000000" ] || fail "19d: the cancel won, nothing moved (status $(sv_status $V), balance $(sv_bal 4))"
sv_ties "19d"
echo "ok - 19: manual vouchers from two sessions: two posts (one DOCUMENT_NOT_DRAFT), one request id (the second replays), the last unit from two drafts with allow_negative_stock = false (one INSUFFICIENT_STOCK), post vs cancel in both orders; one entry per posted voucher, stock moved once, the ledger gap unchanged"

# 19e. the last unit leaves by a voucher issue and by a write-off post (the nearest other outgoing document) at once, allow_negative_stock = false
"${P[@]}" -c "do \$\$ declare v_i uuid := gen_random_uuid(); begin
  insert into public.items (id, company_id, code, name_ar, base_unit_id) values (v_i, '$TC', 'SV5', 'SV5', '$TU');
  insert into public.item_units (company_id, item_id, unit_id, factor) values ('$TC', v_i, '$TU', 1);
  perform private.apply_stock_move('$TC', '$TB', '$TW', v_i, null, 1, 12.3456, 'purchase_receipt', 'fixture', gen_random_uuid(), null, now());
end \$\$;" >/dev/null || fail "19e fixture"
TGAP3=$(tr_gap)   # the fixture receipt posts no entry: take the gap again
"${P[@]}" -c "update public.companies set settings = settings || '{\"allow_negative_stock\": false}'::jsonb where id = '$TC'" >/dev/null || fail "19e setting"
V=$(sv_draft 5 1) || fail "19e voucher draft"
AD=$("${P[@]}" -c "begin; $TCLAIMS select (public.stock_adjustment_save_draft('$TC', jsonb_build_object('warehouse_id','$TW','reason','lost','lines',jsonb_build_array($(sv_line 5 1)))) ->> 'id'); commit;" | grep -E '^[0-9a-f-]{36}$') || fail "19e write-off draft"
aj_two "$TO" "$(sv_post_e $V)" "$TO" "$(aj_post $AD)"
tr_one_wins INSUFFICIENT_STOCK "19e voucher first"
[ "$(sv_bal 5)" = "0.000000" ] || fail "19e: balance 0 (is $(sv_bal 5))"
sv_ties "19e voucher first"
"${P[@]}" -c "select private.apply_stock_move('$TC', '$TB', '$TW', '$(sv_item 5)', null, 1, 12.3456, 'purchase_receipt', 'fixture', gen_random_uuid(), null, now())" >/dev/null || fail "19e refill"
TGAP3=$(tr_gap)
V=$(sv_draft 5 1) || fail "19e voucher draft 2"
AD=$("${P[@]}" -c "begin; $TCLAIMS select (public.stock_adjustment_save_draft('$TC', jsonb_build_object('warehouse_id','$TW','reason','lost','lines',jsonb_build_array($(sv_line 5 1)))) ->> 'id'); commit;" | grep -E '^[0-9a-f-]{36}$') || fail "19e write-off draft 2"
aj_two "$TO" "$(aj_post $AD)" "$TO" "$(sv_post_e $V)"
tr_one_wins INSUFFICIENT_STOCK "19e write-off first"
[ "$(sv_bal 5)" = "0.000000" ] || fail "19e: balance 0 after the second order (is $(sv_bal 5))"
sv_ties "19e write-off first"
"${P[@]}" -c "update public.companies set settings = settings - 'allow_negative_stock' where id = '$TC'" >/dev/null || fail "19e setting reset"
echo "ok - 19e: the last unit by a voucher issue and a write-off post at once (allow_negative_stock = false), both orders: one posts, the other INSUFFICIENT_STOCK, ledger tied"
# ---------------------------------------------------------------- 20. (O29) a warehouse stop vs a posting into the same warehouse
SVRR=$("${P[@]}" -c "select id from public.stock_voucher_reasons where company_id = '$TC' and direction = 'receipt' and name_ar = 'فائض وتسوية'")
[ -n "$SVRR" ] || fail "20: the seeded receipt reason is missing"
ws_new() { # code -> a new empty normal warehouse of the main branch, made by the owner
  "${P[@]}" -c "begin; $TCLAIMS select (public.warehouse_upsert('$TC', jsonb_build_object('branch_id','$TB','code','$1','name_ar','مخزن $1')) ->> 'id'); commit;" | grep -E '^[0-9a-f-]{36}$'
}
ws_stop() { echo "public.warehouse_upsert('$TC', jsonb_build_object('id','$1','is_active',false))"; }
ws_rsave() { echo "public.stock_voucher_save_draft('$TC', jsonb_build_object('direction','receipt','warehouse_id','$1','reason_id','$SVRR','lines',jsonb_build_array($(sv_line 1 2))))"; }
ws_state() { "${P[@]}" -c "select is_active::text || ':' || coalesce((select sum(abs(qty))::text from public.stock_balances where company_id = '$TC' and warehouse_id = '$1'), '0') from public.warehouses where id = '$1'"; }
ws_drafts() { "${P[@]}" -c "select count(*) from public.stock_vouchers where company_id = '$TC' and warehouse_id = '$1' and status = 'draft'"; }
# 20a/20b use a posting that has no open document to be seen by the stop: a raw engine receipt (what a purchase receipt, an opening or a customer
# return does: the document commits in the same transaction as the move). A voucher or a transfer is an OPEN document until it commits, so a stop
# is refused (open_documents) before the race can start; that case is 20c.
ws_move() { echo "private.apply_stock_move('$TC', '$TB', '$1', '$(sv_item 1)', null, 2, 10, 'purchase_receipt', 'conc', gen_random_uuid(), null, now())"; }
# 20a. the stop holds the row, the receipt arrives 0.4 s later: refused for the stopped warehouse, nothing written
WS=$(ws_new WS20A) || fail "20a warehouse"
aj_two "$TO" "$(ws_stop $WS)" "$TO" "$(ws_move $WS)"
tr_one_wins inactive "20a"
[ $r1 -eq 0 ] && [ "$(ws_state $WS)" = "false:0" ] || fail "20a: the stop won, the warehouse is stopped with no stock (state $(ws_state $WS))"
# 20b. the receipt first (holding its locks), the stop 0.4 s later: refused, the warehouse holds the stock
WS=$(ws_new WS20B) || fail "20b warehouse"
aj_two "$TO" "$(ws_move $WS)" "$TO" "$(ws_stop $WS)"
tr_one_wins has_stock "20b"
[ $r1 -eq 0 ] && [ "$(ws_state $WS)" = "true:2.000000" ] || fail "20b: the receipt won, the warehouse stays active with 2 (state $(ws_state $WS))"
# 20c. a draft voucher save vs the stop, both orders
WS=$(ws_new WS20C) || fail "20c warehouse"
aj_two "$TO" "$(ws_rsave $WS)" "$TO" "$(ws_stop $WS)"
tr_one_wins open_documents "20c save first"
[ $r1 -eq 0 ] && [ "$(ws_state $WS)" = "true:0" ] && [ "$(ws_drafts $WS)" = "1" ] || fail "20c: the save won, the warehouse stays active with one draft (state $(ws_state $WS), drafts $(ws_drafts $WS))"
WS=$(ws_new WS20D) || fail "20c warehouse 2"
aj_two "$TO" "$(ws_stop $WS)" "$TO" "$(ws_rsave $WS)"
tr_one_wins inactive "20c stop first"
[ $r1 -eq 0 ] && [ "$(ws_state $WS)" = "false:0" ] && [ "$(ws_drafts $WS)" = "0" ] || fail "20c: the stop won and no draft was saved (state $(ws_state $WS), drafts $(ws_drafts $WS))"
bad=$("${P[@]}" -c "select count(*) from public.warehouses w where w.company_id = '$TC' and not w.is_active and exists (select 1 from public.stock_balances b where b.company_id = w.company_id and b.warehouse_id = w.id and b.qty <> 0)")
[ "$bad" = "0" ] || fail "20: a stopped warehouse holds stock"
bad=$("${P[@]}" -c "select count(*) from (select item_id, warehouse_id, batch_id, sum(qty) from public.stock_moves where company_id = '$TC' group by 1, 2, 3
                     except select item_id, warehouse_id, batch_id, qty from public.stock_balances where company_id = '$TC') x")
[ "$bad" = "0" ] || fail "20: balance != sum(moves)"
echo "ok - 20: a warehouse stop vs an engine receipt (both orders) and vs a voucher draft save (both orders): the loser is refused (inactive / has_stock / open_documents), never a stopped warehouse with stock"

# ---------------------------------------------------------------- 21. (T004 Task 2) sales invoices from two sessions
"${P[@]}" <<'SQL' || fail "21 fixture"
do $$
declare v_c uuid; v_b uuid; v_w uuid; v_u uuid; v_b2 uuid; v_o uuid; i int; v_i uuid;
begin
  select company, b, w, u, owner into v_c, v_b, v_w, v_u, v_o from public.zz_tr;
  select id into v_b2 from public.branches where company_id = v_c and code = 'B2';
  for i in 1..4 loop
    v_i := gen_random_uuid();
    insert into public.items (id, company_id, code, name_ar, base_unit_id) values (v_i, v_c, 'SI' || i, 'SI' || i, v_u);
    insert into public.item_units (company_id, item_id, unit_id, factor) values (v_c, v_i, v_u, 1);
    perform private.apply_stock_move(v_c, v_b, v_w, v_i, null, case when i = 3 then 1 else 10 end, 12.3456, 'purchase_receipt', 'fixture', gen_random_uuid(), null, now());
  end loop;
  perform set_config('request.jwt.claims', jsonb_build_object('sub', v_o::text, 'role', 'authenticated')::text, true);
  perform public.cash_account_upsert(v_c, jsonb_build_object('kind', 'cash', 'branch_id', v_b2, 'name', 'خزينة ب2'));   -- branch B2 can take cash
  perform set_config('request.jwt.claims', '', true);
end $$;
SQL
si_item() { "${P[@]}" -c "select id from public.items where company_id = '$TC' and code = 'SI$1'"; }
si_save() { echo "public.sales_invoice_save_draft('$TC', jsonb_build_object('warehouse_id','$2','lines',jsonb_build_array(jsonb_build_object('item_id','$(si_item $1)','qty',$3,'unit_price',10)),'payments',jsonb_build_array(jsonb_build_object('method','cash','amount',$3 * 10,'currency','SDG'))))"; }   # item wh qty
si_draft() { # item qty [warehouse] -> a draft saved by the owner
  "${P[@]}" -c "begin; $TCLAIMS select ($(si_save $1 ${3:-$TW} $2) ->> 'id'); commit;" | grep -E '^[0-9a-f-]{36}$'
}
si_post_e() { echo "public.sales_invoice_post('$TC', '$1')"; }
si_cancel_e() { echo "public.sales_invoice_cancel('$TC', '$1', 'سبب')"; }
si_status() { "${P[@]}" -c "select status from public.sales_invoices where company_id = '$TC' and id = '$1'"; }
si_entries() { "${P[@]}" -c "select count(*) from public.journal_entries where company_id = '$TC' and source_type like 'sales_invoice%' and source_id = '$1'"; }
si_reversals() { "${P[@]}" -c "select count(*) from public.journal_entries e where e.company_id = '$TC' and e.source_type = 'reversal' and e.source_id in (select id from public.journal_entries x where x.company_id = '$TC' and x.source_type like 'sales_invoice%' and x.source_id = '$1')"; }
si_bal() { "${P[@]}" -c "select coalesce(sum(qty), 0) from public.stock_balances where company_id = '$TC' and warehouse_id = '$TW' and item_id = '$(si_item $1)'"; }
si_posted() { "${P[@]}" -c "select count(*) from public.sales_invoices where company_id = '$TC' and status in ('posted', 'cancelled') and number is not null"; }
TGAP4=$(tr_gap)
si_ties() { # the gap stock value - ledger(inventory) did not move, balance = sum(moves), no number gap
  [ "$(tr_gap)" = "$TGAP4" ] || fail "$1: the gap between stock value and ledger(inventory) moved: $TGAP4 -> $(tr_gap)"
  bad=$("${P[@]}" -c "select count(*) from (select item_id, warehouse_id, batch_id, sum(qty) from public.stock_moves where company_id = '$TC' group by 1, 2, 3
                       except select item_id, warehouse_id, batch_id, qty from public.stock_balances where company_id = '$TC') x")
  [ "$bad" = "0" ] || fail "$1: balance != sum(moves)"
  gap=$("${P[@]}" -c "select count(*) from public.sales_invoices where company_id = '$TC' and number is not null having max(right(number, 6)::int) <> count(*)")
  [ -z "$gap" ] || fail "$1: the invoice numbers have a gap"
}
# 21a. two posts of one draft: one DOCUMENT_NOT_DRAFT; one revenue entry, one cost entry, the stock left once, one number
V=$(si_draft 1 3) || fail "21a draft"
aj_two "$TO" "$(si_post_e $V)" "$TO" "$(si_post_e $V)"
tr_one_wins DOCUMENT_NOT_DRAFT "21a"
[ "$(si_status $V)" = "posted" ] && [ "$(si_entries $V)" = "2" ] && [ "$(si_bal 1)" = "7.000000" ] && [ "$(si_posted)" = "1" ] \
  && [ "$("${P[@]}" -c "select count(*) from public.stock_moves where company_id = '$TC' and source_type = 'sales_invoice' and source_id = '$V'")" = "1" ] \
  || fail "21a: two entries (revenue + cost), one move, the stock left once, one number (status $(si_status $V), entries $(si_entries $V), balance $(si_bal 1))"
si_ties "21a"
# 21b. post then cancel (the cancel waits for the document row, then cancels the POSTED invoice: both succeed); cancel then post (the post is refused)
V=$(si_draft 2 4) || fail "21b draft"
aj_two "$TO" "$(si_post_e $V)" "$TO" "$(si_cancel_e $V)"
[ $r1 -eq 0 ] && [ $r2 -eq 0 ] || fail "21b: post then cancel: both must succeed: $(cat "$T"/t*.err)"
[ "$(si_status $V)" = "cancelled" ] && [ "$(si_entries $V)" = "2" ] && [ "$(si_reversals $V)" = "2" ] && [ "$(si_bal 2)" = "10.000000" ] \
  || fail "21b: cancelled, both entries reversed, the stock back (status $(si_status $V), reversals $(si_reversals $V), balance $(si_bal 2))"
V=$(si_draft 2 4) || fail "21b draft 2"
aj_two "$TO" "$(si_cancel_e $V)" "$TO" "$(si_post_e $V)"
tr_one_wins DOCUMENT_NOT_DRAFT "21b cancel first"
[ "$(si_status $V)" = "cancelled" ] && [ "$(si_entries $V)" = "0" ] && [ "$(si_bal 2)" = "10.000000" ] || fail "21b: the cancel won, nothing posted (status $(si_status $V), balance $(si_bal 2))"
si_ties "21b"
# 21c. the last unit sold by two drafts with allow_negative_stock = false: one INSUFFICIENT_STOCK, nothing of the loser is written
"${P[@]}" -c "update public.companies set settings = settings || '{\"allow_negative_stock\": false}'::jsonb where id = '$TC'" >/dev/null || fail "21c setting"
V1=$(si_draft 3 1) || fail "21c draft 1"; V2=$(si_draft 3 1) || fail "21c draft 2"
aj_two "$TO" "$(si_post_e $V1)" "$TO" "$(si_post_e $V2)"
tr_one_wins INSUFFICIENT_STOCK "21c"
[ "$(si_bal 3)" = "0.000000" ] && [ "$(( $(si_entries $V1) + $(si_entries $V2) ))" = "2" ] \
  && [ "$(( $(si_status $V1 | grep -c '^posted$') + $(si_status $V2 | grep -c '^posted$') ))" = "1" ] || fail "21c: balance 0, one invoice posted (two entries), the other still a draft (balance $(si_bal 3))"
si_ties "21c"
"${P[@]}" -c "update public.companies set settings = settings - 'allow_negative_stock' where id = '$TC'" >/dev/null || fail "21c setting reset"
# 21d. a draft invoice save vs the stop of its warehouse, both orders (the draft is an open document)
WS=$(ws_new WS21A) || fail "21d warehouse"
aj_two "$TO" "$(si_save 1 $WS 1)" "$TO" "$(ws_stop $WS)"
tr_one_wins open_documents "21d save first"
[ $r1 -eq 0 ] && [ "$(ws_state $WS)" = "true:0" ] || fail "21d: the save won, the warehouse stays active (state $(ws_state $WS))"
WS=$(ws_new WS21B) || fail "21d warehouse 2"
aj_two "$TO" "$(ws_stop $WS)" "$TO" "$(si_save 1 $WS 1)"
tr_one_wins inactive "21d stop first"
[ $r1 -eq 0 ] && [ "$(ws_state $WS)" = "false:0" ] && [ "$("${P[@]}" -c "select count(*) from public.sales_invoices where company_id = '$TC' and warehouse_id = '$WS'")" = "0" ] \
  || fail "21d: the stop won and no draft was saved (state $(ws_state $WS))"
# 21e. branch scope on the locked row: the owner moves a draft of branch B2 to MAIN while the B2 manager posts it
B2=$("${P[@]}" -c "select id from public.branches where company_id = '$TC' and code = 'B2'")
D=$(si_draft 4 1 $TW2) || fail "21e draft"
aj_two "$TO" "$(si_save 4 $TW 1 | sed "s/jsonb_build_object('warehouse_id'/jsonb_build_object('id','$D','warehouse_id'/")" "$SCK" "$(si_post_e $D)"
tr_one_wins BRANCH_OUT_OF_SCOPE "21e move first"
[ $r1 -eq 0 ] && [ "$(si_status $D)" = "draft" ] && [ "$(si_entries $D)" = "0" ] \
  || fail "21e: the draft stays a draft in MAIN, nothing posted (status $(si_status $D), entries $(si_entries $D))"
D=$(si_draft 4 1 $TW2) || fail "21e draft 2"
aj_two "$SCK" "$(si_post_e $D)" "$TO" "$(si_save 4 $TW 1 | sed "s/jsonb_build_object('warehouse_id'/jsonb_build_object('id','$D','warehouse_id'/")"
tr_one_wins DOCUMENT_NOT_DRAFT "21e post first"
[ $r1 -eq 0 ] && [ "$(si_status $D)" = "posted" ] && [ "$(si_entries $D)" -ge 1 ] || fail "21e: the post in B2 won (status $(si_status $D))"
echo "ok - 21: sales invoices from two sessions: two posts (one DOCUMENT_NOT_DRAFT), post vs cancel in both orders, the last unit from two drafts with allow_negative_stock = false (one INSUFFICIENT_STOCK, the loser writes nothing), a draft save vs the stop of its warehouse (both orders), a branch move vs a post by the old branch's manager (both orders); one entry pair per posted invoice, stock moved once, no number gap, the ledger gap unchanged"

# ---------------------------------------------------------------- 22. (T004 Task 3) sales returns from two sessions
sr_sell() { # item qty -> a POSTED invoice of the owner
  local v; v=$(si_draft "$1" "$2") || return 1
  "${P[@]}" -c "begin; $TCLAIMS select ($(si_post_e "$v")); commit;" >/dev/null || return 1
  echo "$v"
}
sr_line() { "${P[@]}" -c "select id from public.sales_invoice_lines where invoice_id = '$1' order by line_no limit 1"; }
sr_e() { # invoice line qty request_id -> the return call (cash refund at 10 a unit)
  echo "public.sales_return_post('$TC', jsonb_build_object('request_id','$4','invoice_id','$1','lines',jsonb_build_array(jsonb_build_object('original_line_id','$2','qty',$3)),'payments',jsonb_build_array(jsonb_build_object('method','cash','amount',$3 * 10,'currency','SDG'))))"
}
sr_count() { "${P[@]}" -c "select count(*) from public.sales_returns where company_id = '$TC' and original_invoice_id = '$1'"; }
sr_qty() { "${P[@]}" -c "select coalesce(sum(l.qty), 0) from public.sales_return_lines l join public.sales_returns r on r.id = l.return_id where r.company_id = '$TC' and r.original_invoice_id = '$1'"; }
sr_uuid() { cat /proc/sys/kernel/random/uuid; }
sr_ties() { # as si_ties, but the numbers of the invoices are checked per branch (each branch has its own sequence, 21e posted one in B2)
  [ "$(tr_gap)" = "$TGAP4" ] || fail "$1: the gap between stock value and ledger(inventory) moved: $TGAP4 -> $(tr_gap)"
  bad=$("${P[@]}" -c "select count(*) from (select item_id, warehouse_id, batch_id, sum(qty) from public.stock_moves where company_id = '$TC' group by 1, 2, 3
                       except select item_id, warehouse_id, batch_id, qty from public.stock_balances where company_id = '$TC') x")
  [ "$bad" = "0" ] || fail "$1: balance != sum(moves)"
  gap=$("${P[@]}" -c "select count(*) from (select branch_id from public.sales_invoices where company_id = '$TC' and number is not null group by branch_id having max(right(number, 6)::int) <> count(*)) x")
  [ "$gap" = "0" ] || fail "$1: the invoice numbers have a gap"
  gap=$("${P[@]}" -c "select count(*) from (select branch_id from public.sales_returns where company_id = '$TC' group by branch_id having max(right(number, 6)::int) <> count(*)) x")
  [ "$gap" = "0" ] || fail "$1: the return numbers have a gap"
}
# 22a. two returns of 3 of a line sold 5 (different request ids): one wins, the other says exceeds_returnable; 3 back in stock, one return, one revenue and one cost entry
B1=$(si_bal 1)
V=$(sr_sell 1 5) || fail "22a sale"; L=$(sr_line "$V")
aj_two "$TO" "$(sr_e $V $L 3 $(sr_uuid))" "$TO" "$(sr_e $V $L 3 $(sr_uuid))"
tr_one_wins exceeds_returnable "22a"
[ "$(sr_count $V)" = "1" ] && [ "$(sr_qty $V)" = "3.000000" ] && [ "$(si_bal 1)" = "$(echo "$B1" | awk '{printf "%.6f", $1 - 5 + 3}')" ] \
  && [ "$("${P[@]}" -c "select count(*) from public.journal_entries e join public.sales_returns r on r.id = e.source_id where e.company_id = '$TC' and r.original_invoice_id = '$V' and e.source_type in ('sales_return', 'sales_return_cogs')")" = "2" ] \
  || fail "22a: one return of 3, the stock back once, two entries (count $(sr_count $V), qty $(sr_qty $V), balance $(si_bal 1) from $B1)"
sr_ties "22a"
# 22b. one request id from two sessions of one user: both succeed, one return (the second replays), the stock came back once
V=$(sr_sell 2 4) || fail "22b sale"; L=$(sr_line "$V"); B2=$(si_bal 2); R=$(sr_uuid)
aj_two "$TO" "$(sr_e $V $L 1 $R)" "$TO" "$(sr_e $V $L 1 $R)"
[ $r1 -eq 0 ] && [ $r2 -eq 0 ] || fail "22b: the same request twice: both succeed (the second replays): $(cat "$T"/t*.err)"
[ "$(sr_count $V)" = "1" ] && [ "$(sr_qty $V)" = "1.000000" ] && [ "$(si_bal 2)" = "$(echo "$B2" | awk '{printf "%.6f", $1 + 1}')" ] \
  && [ "$(cat "$T"/t*.out | grep -c replayed)" = "1" ] || fail "22b: one return, the stock back once, exactly one session replayed (count $(sr_count $V), qty $(sr_qty $V))"
sr_ties "22b"
# 22c. a return vs the cancel of its invoice, both orders: the return first makes the cancel IN_USE has_returns; the cancel first makes the return not_posted
V=$(sr_sell 2 2) || fail "22c sale"; L=$(sr_line "$V")
aj_two "$TO" "$(sr_e $V $L 1 $(sr_uuid))" "$TO" "$(si_cancel_e $V)"
tr_one_wins has_returns "22c return first"
[ "$(si_status $V)" = "posted" ] && [ "$(sr_count $V)" = "1" ] || fail "22c: the return won, the invoice stays posted (status $(si_status $V))"
V=$(sr_sell 2 2) || fail "22c sale 2"; L=$(sr_line "$V")
aj_two "$TO" "$(si_cancel_e $V)" "$TO" "$(sr_e $V $L 1 $(sr_uuid))"
tr_one_wins not_posted "22c cancel first"
[ "$(si_status $V)" = "cancelled" ] && [ "$(sr_count $V)" = "0" ] || fail "22c: the cancel won, no return (status $(si_status $V), returns $(sr_count $V))"
sr_ties "22c"
echo "ok - 22: sales returns from two sessions: two returns of one line (one exceeds_returnable, the stock back once, one entry pair), one request id twice (one return, one replay), a return vs the cancel of its invoice in both orders (has_returns / not_posted); balance = sum(moves), the ledger gap unchanged"

# ---------------------------------------------------------------- 23. (T004 Task 4) customer receipts from two sessions
# customer CR (SDG, no limit) and the main branch's SDG cash box; rc_inv posts a credit invoice of 100 (item SI2, 10 x 10) for CR
RC_CUST=$("${P[@]}" -c "begin; $TCLAIMS select (public.customer_upsert('$TC', '{\"name\":\"عميل التحصيل\",\"currency\":\"SDG\"}'::jsonb) ->> 'id'); commit;" | grep -E '^[0-9a-f-]{36}$') || fail "23 customer"
RC_BOX=$("${P[@]}" -c "select id from public.cash_accounts where company_id = '$TC' and branch_id = '$TB' and kind = 'cash' and currency = 'SDG' order by created_at limit 1") || fail "23 box"
rc_inv() { # -> a posted credit invoice of 100
  local v; v=$("${P[@]}" -c "begin; $TCLAIMS select (public.sales_invoice_save_draft('$TC', jsonb_build_object('warehouse_id','$TW','customer_id','$RC_CUST','lines',jsonb_build_array(jsonb_build_object('item_id','$(si_item 2)','qty',10,'unit_price',10)),'payments',jsonb_build_array(jsonb_build_object('method','credit','amount',100,'currency','SDG')))) ->> 'id'); commit;" | grep -E '^[0-9a-f-]{36}$') || return 1
  "${P[@]}" -c "begin; $TCLAIMS select ($(si_post_e "$v")); commit;" >/dev/null || return 1
  echo "$v"
}
rc_e() { # request_id amount [invoice]  (with an invoice: explicit allocation of the whole amount)
  echo "public.customer_receipt_post('$TC', jsonb_build_object('request_id','$1','customer_id','$RC_CUST','cash_account_id','$RC_BOX','amount',$2,'currency','SDG'${3:+,'allocations',jsonb_build_array(jsonb_build_object('invoice_id','$3','amount',$2))}))"
}
rc_alloc() { "${P[@]}" -c "select coalesce(sum(a.amount), 0) from public.voucher_allocations a join public.vouchers v on v.id = a.voucher_id where a.company_id = '$TC' and a.document_id = '$1' and v.status = 'posted'"; }
rc_count() { "${P[@]}" -c "select count(*) from public.vouchers where company_id = '$TC' and type = 'receipt' and party_id = '$RC_CUST' and status = 'posted'"; }
rc_bal() { "${P[@]}" -c "select coalesce(sum(debit - credit), 0) from public.journal_lines where company_id = '$TC' and party_type = 'customer' and party_id = '$RC_CUST'"; }
# 23a. two receipts of 100 naming the same invoice of 100: one wins, the other says exceeds_open; allocated exactly 100, one receipt
V=$(rc_inv) || fail "23a invoice"; B0=$(rc_bal)
aj_two "$TO" "$(rc_e $(sr_uuid) 100 $V)" "$TO" "$(rc_e $(sr_uuid) 100 $V)"
tr_one_wins exceeds_open "23a"
[ "$(rc_alloc $V)" = "100.0000" ] && [ "$(rc_count)" = "1" ] || fail "23a: allocated exactly 100 by one receipt (allocated $(rc_alloc $V), receipts $(rc_count))"
# 23b. two receipts of 100 naming no invoice: both succeed; the second queues behind the customer lock, finds nothing open and is a payment on account; never over-allocated
V=$(rc_inv) || fail "23b invoice"; N0=$(rc_count)
aj_two "$TO" "$(rc_e $(sr_uuid) 100)" "$TO" "$(rc_e $(sr_uuid) 100)"
[ $r1 -eq 0 ] && [ $r2 -eq 0 ] || fail "23b: both receipts succeed: $(cat "$T"/t*.err)"
[ "$(rc_alloc $V)" = "100.0000" ] && [ "$(( $(rc_count) - N0 ))" = "2" ] || fail "23b: two receipts, the invoice allocated exactly 100 (allocated $(rc_alloc $V))"
# 23c. one request id from two sessions: both succeed, one receipt, exactly one replay
V=$(rc_inv) || fail "23c invoice"; N0=$(rc_count); R=$(sr_uuid)
aj_two "$TO" "$(rc_e $R 100 $V)" "$TO" "$(rc_e $R 100 $V)"
[ $r1 -eq 0 ] && [ $r2 -eq 0 ] || fail "23c: the same request twice: both succeed: $(cat "$T"/t*.err)"
[ "$(( $(rc_count) - N0 ))" = "1" ] && [ "$(rc_alloc $V)" = "100.0000" ] && [ "$(cat "$T"/t*.out | grep -c replayed)" = "1" ] || fail "23c: one receipt, exactly one session replayed (receipts $(( $(rc_count) - N0 )))"
# 23d. a receipt vs the cancel of its invoice, both orders: the receipt first makes the cancel IN_USE has_settlements; the cancel first makes the receipt not_open
V=$(rc_inv) || fail "23d invoice"
aj_two "$TO" "$(rc_e $(sr_uuid) 100 $V)" "$TO" "$(si_cancel_e $V)"
tr_one_wins has_settlements "23d receipt first"
[ "$(si_status $V)" = "posted" ] && [ "$(rc_alloc $V)" = "100.0000" ] || fail "23d: the receipt won, the invoice stays posted"
V=$(rc_inv) || fail "23d invoice 2"
aj_two "$TO" "$(si_cancel_e $V)" "$TO" "$(rc_e $(sr_uuid) 100 $V)"
tr_one_wins not_open "23d cancel first"
[ "$(si_status $V)" = "cancelled" ] && [ "$(rc_alloc $V)" = "0" ] || fail "23d: the cancel won, nothing allocated (status $(si_status $V), allocated $(rc_alloc $V))"
# the books: the customer's ledger is the sum of what stands (invoices 3 x 100 posted, receipts 100 + 200 + 100 + 100), and the invoice numbers have no gap
[ "$(rc_bal)" = "$("${P[@]}" -c "select (select coalesce(sum(balance_due), 0) from public.sales_invoices where company_id = '$TC' and customer_id = '$RC_CUST' and status = 'posted') - (select coalesce(sum(amount), 0) from public.vouchers where company_id = '$TC' and party_id = '$RC_CUST' and status = 'posted' and type = 'receipt')")" ] \
  || fail "23: the customer's ledger equals posted invoices minus posted receipts (ledger $(rc_bal))"
sr_ties "23"
# 23e. (N6) two receipts naming one non-invoice debit of a fresh customer (a refund voucher of 100 paid to him): one wins, the other says
# exceeds_open (the customer row lock queues them; the second sees the debit owed 0); the debit is named exactly 100 by one receipt
RC2=$("${P[@]}" -c "begin; $TCLAIMS select (public.customer_upsert('$TC', '{\"name\":\"عميل الدين المسمى\",\"currency\":\"SDG\"}'::jsonb) ->> 'id'); commit;" | grep -E '^[0-9a-f-]{36}$') || fail "23e customer"
RC_RV=$("${P[@]}" -c "begin; $TCLAIMS select (public.voucher_save_draft('$TC', jsonb_build_object('type','payment','cash_account_id','$RC_BOX','amount',100,'party_type','customer','party_id','$RC2')) ->> 'id'); commit;" | grep -E '^[0-9a-f-]{36}$') || fail "23e refund draft"
"${P[@]}" -c "begin; $TCLAIMS select public.voucher_post('$TC', '$RC_RV'); commit;" >/dev/null || fail "23e refund post"
RC_DEB=$("${P[@]}" -c "select l.id from public.vouchers v join public.journal_lines l on l.company_id = v.company_id and l.entry_id = v.journal_entry_id and l.party_type = 'customer' where v.id = '$RC_RV'") || fail "23e debit"
rc_ed() { # request_id amount debit_id: a receipt of RC2 naming the debit for the whole amount
  echo "public.customer_receipt_post('$TC', jsonb_build_object('request_id','$1','customer_id','$RC2','cash_account_id','$RC_BOX','amount',$2,'currency','SDG','allocations',jsonb_build_array(jsonb_build_object('debit_id','$3','amount',$2))))"
}
aj_two "$TO" "$(rc_ed $(sr_uuid) 100 $RC_DEB)" "$TO" "$(rc_ed $(sr_uuid) 100 $RC_DEB)"
tr_one_wins exceeds_open "23e"
[ "$(rc_alloc $RC_DEB)" = "100.0000" ] || fail "23e: the debit is named exactly 100 (named $(rc_alloc $RC_DEB))"
[ "$("${P[@]}" -c "select coalesce(sum(owed), 0) from private.customer_open_items('$TC', '$RC2') where kind <> 'credit'")" = "0" ] || fail "23e: the customer owes nothing"
echo "ok - 23: customer receipts from two sessions: two receipts naming one invoice (one exceeds_open, allocated exactly once), two with no invoice (both succeed, the second on account, never over-allocated), one request id twice (one receipt, one replay), a receipt vs the cancel of its invoice in both orders (has_settlements / not_open); the customer's ledger equals invoices minus receipts; (N6) two receipts naming one non-invoice debit (one exceeds_open, named exactly once)"

# ---------------------------------------------------------------- 24. (T004 fix wave 2) the POS upload from two sessions
"${P[@]}" <<'SQL' || fail "24 fixture"
do $$
declare v_c uuid; v_b uuid; v_w uuid; v_u uuid; v_o uuid; v_t1 uuid; v_t2 uuid; v_m uuid; i int; v_i uuid;
begin
  select company, b, w, u, owner into v_c, v_b, v_w, v_u, v_o from public.zz_tr;
  update public.warehouses set is_default_sales = (id = v_w) where company_id = v_c and branch_id = v_b and kind = 'normal';
  insert into public.pos_terminals (company_id, branch_id, code, name, status, approved_at) values (v_c, v_b, 'CT1', 'c1', 'active', now() - interval '1 day') returning id into v_t1;
  insert into public.pos_terminals (company_id, branch_id, code, name, status, approved_at) values (v_c, v_b, 'CT2', 'c2', 'active', now() - interval '1 day') returning id into v_t2;
  select id into v_m from public.company_members where company_id = v_c and user_id = v_o;
  for i in 1..2 loop
    v_i := gen_random_uuid();
    insert into public.items (id, company_id, code, name_ar, base_unit_id) values (v_i, v_c, 'PS' || i, 'PS' || i, v_u);
    insert into public.item_units (company_id, item_id, unit_id, factor) values (v_c, v_i, v_u, 1);
    perform private.apply_stock_move(v_c, v_b, v_w, v_i, null, 100, 5, 'purchase_receipt', 'fixture', gen_random_uuid(), null, now());
  end loop;
  drop table if exists public.zz_pos;
  create table public.zz_pos (t1 uuid, t2 uuid, m uuid, p1 uuid, p2 uuid, exp uuid);
  insert into public.zz_pos values (v_t1, v_t2, v_m, (select id from public.items where company_id = v_c and code = 'PS1'), (select id from public.items where company_id = v_c and code = 'PS2'),
    (select a.id from public.accounts a where a.company_id = v_c and a.type = 'expense' and not a.is_group and a.is_active and a.system_key is null
        and not exists (select 1 from public.cash_accounts x where x.company_id = a.company_id and x.account_id = a.id) order by a.code limit 1));
  drop trigger if exists zz_pause_si on public.sales_invoices;
  create trigger zz_pause_si before insert on public.sales_invoices for each row execute function public.zz_pause();
  drop trigger if exists zz_pause_mv on public.pos_cash_movements;
  create trigger zz_pause_mv before insert on public.pos_cash_movements for each row execute function public.zz_pause();
end $$;
SQL
read -r PT1 PT2 PM PP1 PP2 PEXP < <("${P[@]}" -F ' ' -c "select t1, t2, m, p1, p2, exp from public.zz_pos")
pos_inv() { # terminal code, number, client uuid, item -> one invoice document (1 x 10 SDG cash)
  echo "jsonb_build_object('kind','invoice','seq',$2,'payload',jsonb_build_object('client_uuid','$3','number','$1-'||lpad('$2',6,'0'),'cashier_member_id','$PM','client_created_at',now(),'customer_id',null,'currency','SDG','lines',jsonb_build_array(jsonb_build_object('item_id','$4','qty',1,'unit_price',10)),'totals',jsonb_build_object('total',10),'payments',jsonb_build_array(jsonb_build_object('method','cash','amount',10,'currency','SDG'))))"
}
pos_call() { # terminal, docs..., [pause] -> a session's statement
  echo "public.pos_sync('$TC', '$1', jsonb_build_object('docs', jsonb_build_array($2)))"
}
pos_inv_n() { "${P[@]}" -c "select count(*) from public.sales_invoices where company_id = '$TC' and id = '$1' and status = 'posted'"; }
# 24a. a drawer movement of an open shift resent by a second session while the first is paused in the movement insert (no item, the terminal row is not
# locked): only the advisory lock serialises them
SH=$(cat /proc/sys/kernel/random/uuid); MV=$(cat /proc/sys/kernel/random/uuid)
"${P[@]}" -c "begin; $TCLAIMS select public.pos_sync('$TC', '$PT1', jsonb_build_object('docs', jsonb_build_array(jsonb_build_object('kind','shift','seq',1,'payload',
  jsonb_build_object('client_uuid','$SH','cashier_member_id','$PM','opened_at',now(),'opening_cash',100)))))::text; commit;" >/dev/null || fail "24a shift"
B="public.pos_sync('$TC', '$PT1', jsonb_build_object('docs', jsonb_build_array(jsonb_build_object('kind','cash_movement','seq',2,'payload',
  jsonb_build_object('client_uuid','$MV','shift_client_uuid','$SH','kind','in','amount',10,'counter_account_id','$PEXP','created_at',now())))))"
rm -f "$T"/t*.err "$T"/t*.out
"${P[@]}" -c "begin; set local zz.pause = '1'; $TCLAIMS select $B::text; commit;" >"$T/t1.out" 2>"$T/t1.err" & p1=$!
sleep 0.4
"${P[@]}" -c "begin; $TCLAIMS select $B::text; commit;" >"$T/t2.out" 2>"$T/t2.err" & p2=$!
wait $p1; r1=$?; wait $p2; r2=$?
[ $r1 -eq 0 ] && [ $r2 -eq 0 ] || fail "24a: both sessions must succeed: $(cat "$T"/t*.err)"
grep -q '"status": "posted"' "$T/t1.out" && grep -q '"status": "duplicate"' "$T/t2.out" || fail "24a: the first posts, the second answers duplicate: $(cat "$T"/t*.out)"
[ "$("${P[@]}" -c "select count(*) from public.pos_cash_movements where id = '$MV'")" = "1" ] \
  && [ "$("${P[@]}" -c "select count(*) from public.sync_issues where company_id = '$TC' and client_uuid = '$MV'")" = "0" ] \
  || fail "24a: one movement, no sync_issue"
"${P[@]}" -c "update public.pos_shifts set status = 'closed', closed_at = now(), counted_cash = 110, expected_cash = 110 where id = '$SH'" >/dev/null
echo "ok - 24a: a drawer movement sent by two sessions at once (no item or terminal lock involved): the second waits on the advisory lock and answers duplicate; one movement, no false sync_issue"
# 24c. the same with an invoice
U1=$(cat /proc/sys/kernel/random/uuid)
B="$(pos_call $PT1 "$(pos_inv CT1 1 $U1 $PP1)")"
rm -f "$T"/t*.err "$T"/t*.out
"${P[@]}" -c "begin; set local zz.pause = '1'; $TCLAIMS select $B::text; commit;" >"$T/t1.out" 2>"$T/t1.err" & p1=$!
sleep 0.4
"${P[@]}" -c "begin; $TCLAIMS select $B::text; commit;" >"$T/t2.out" 2>"$T/t2.err" & p2=$!
wait $p1; r1=$?; wait $p2; r2=$?
[ $r1 -eq 0 ] && [ $r2 -eq 0 ] || fail "24c: both sessions must succeed: $(cat "$T"/t*.err)"
grep -q '"status": "posted"' "$T/t1.out" && grep -q '"status": "duplicate"' "$T/t2.out" && grep -q "\"id\": \"$U1\"" "$T/t2.out" \
  || fail "24c: the first posts, the second answers duplicate with the posted id: $(cat "$T"/t*.out)"
[ "$(pos_inv_n $U1)" = "1" ] && [ "$("${P[@]}" -c "select count(*) from public.sync_issues where company_id = '$TC' and client_uuid = '$U1'")" = "0" ] \
  || fail "24c: one invoice and no sync_issue (invoices $(pos_inv_n $U1))"
echo "ok - 24c: one POS invoice sent by two sessions at once: the second answers duplicate with the posted id; one invoice, no false sync_issue"
# 24b. two terminals, items in opposite orders, every invoice insert paused 1.5 s (without the up-front lock: S1 holds P1 and wants P2 while S2 holds P2 and wants P1)
U2=$(cat /proc/sys/kernel/random/uuid); U3=$(cat /proc/sys/kernel/random/uuid); U4=$(cat /proc/sys/kernel/random/uuid); U5=$(cat /proc/sys/kernel/random/uuid)
rm -f "$T"/t*.err "$T"/t*.out
"${P[@]}" -c "begin; set local zz.pause = '1'; $TCLAIMS select $(pos_call $PT1 "$(pos_inv CT1 2 $U2 $PP1), $(pos_inv CT1 3 $U3 $PP2)")::text; commit;" >"$T/t1.out" 2>"$T/t1.err" & p1=$!
sleep 0.4
"${P[@]}" -c "begin; set local zz.pause = '1'; $TCLAIMS select $(pos_call $PT2 "$(pos_inv CT2 1 $U4 $PP2), $(pos_inv CT2 2 $U5 $PP1)")::text; commit;" >"$T/t2.out" 2>"$T/t2.err" & p2=$!
wait $p1; r1=$?; wait $p2; r2=$?
[ $r1 -eq 0 ] && [ $r2 -eq 0 ] || fail "24b: both batches must commit (no deadlock): $(cat "$T"/t*.err)"
[ "$(( $(pos_inv_n $U2) + $(pos_inv_n $U3) + $(pos_inv_n $U4) + $(pos_inv_n $U5) ))" = "4" ] || fail "24b: the four invoices are posted once each"
bad=$("${P[@]}" -c "select count(*) from (select item_id, warehouse_id, batch_id, sum(qty) from public.stock_moves where company_id = '$TC' group by 1, 2, 3
                     except select item_id, warehouse_id, batch_id, qty from public.stock_balances where company_id = '$TC') x")
[ "$bad" = "0" ] || fail "24b: balance != sum(moves)"
"${P[@]}" -c "drop trigger if exists zz_pause_si on public.sales_invoices; drop trigger if exists zz_pause_mv on public.pos_cash_movements" >/dev/null
echo "ok - 24b: two terminals upload [P1, P2] and [P2, P1] with every invoice paused: the batch's up-front ascending item lock queues them, both post, no deadlock"

# ---------------------------------------------------------------- 25. (T005 Task 4) purchase invoices from two sessions
"${P[@]}" <<'SQL' || fail "25 fixture"
do $$
declare v_c uuid; v_u uuid; v_o uuid; v_i uuid;
begin
  select company, u, owner into v_c, v_u, v_o from public.zz_tr;
  v_i := gen_random_uuid();
  insert into public.items (id, company_id, code, name_ar, base_unit_id) values (v_i, v_c, 'PI1', 'PI1', v_u);
  insert into public.item_units (company_id, item_id, unit_id, factor) values (v_c, v_i, v_u, 1);
  perform set_config('request.jwt.claims', jsonb_build_object('sub', v_o::text, 'role', 'authenticated')::text, true);
  perform public.supplier_upsert(v_c, '{"code":"ZPS1","name":"مورد التزامن","currency":"SDG"}'::jsonb);
  perform set_config('request.jwt.claims', '', true);
end $$;
SQL
PI_ITEM=$("${P[@]}" -c "select id from public.items where company_id = '$TC' and code = 'PI1'")
PI_SUP=$("${P[@]}" -c "select id from public.suppliers where company_id = '$TC' and code = 'ZPS1'")
pi_draft() { # qty [supplier invoice no] -> a draft saved by the owner
  "${P[@]}" -c "begin; $TCLAIMS select (public.purchase_invoice_save_draft('$TC', jsonb_build_object('warehouse_id','$TW','supplier_id','$PI_SUP'${2:+,'supplier_invoice_no','$2'},'lines',jsonb_build_array(jsonb_build_object('item_id','$PI_ITEM','qty',$1,'unit_cost',7.25)))) ->> 'id'); commit;" | grep -E '^[0-9a-f-]{36}$'
}
pi_post_e() { echo "public.purchase_invoice_post('$TC', '$1', '$2')"; }   # invoice request
pi_entries() { "${P[@]}" -c "select count(*) from public.journal_entries where company_id = '$TC' and source_type = 'purchase_invoice' and source_id = '$1'"; }
pi_status() { "${P[@]}" -c "select status from public.purchase_invoices where company_id = '$TC' and id = '$1'"; }
pi_bal() { "${P[@]}" -c "select coalesce(sum(qty), 0) from public.stock_balances where company_id = '$TC' and item_id = '$PI_ITEM'"; }
TGAP5=$(tr_gap)
pi_ties() {
  [ "$(tr_gap)" = "$TGAP5" ] || fail "$1: the gap between stock value and ledger(inventory) moved: $TGAP5 -> $(tr_gap)"
  bad=$("${P[@]}" -c "select count(*) from (select item_id, warehouse_id, batch_id, sum(qty) from public.stock_moves where company_id = '$TC' group by 1, 2, 3
                       except select item_id, warehouse_id, batch_id, qty from public.stock_balances where company_id = '$TC') x")
  [ "$bad" = "0" ] || fail "$1: balance != sum(moves)"
  bad=$("${P[@]}" -c "select count(*) from public.purchase_invoices i where i.company_id = '$TC' and i.status = 'posted'
                       and (select count(*) from public.journal_entries e where e.company_id = i.company_id and e.source_type = 'purchase_invoice' and e.source_id = i.id) <> 1")
  [ "$bad" = "0" ] || fail "$1: a posted purchase invoice without exactly one entry"
}
uuid() { cat /proc/sys/kernel/random/uuid; }
# 25a. two posts of one draft, two request ids: one DOCUMENT_NOT_DRAFT
V=$(pi_draft 4) || fail "25a draft"
aj_two "$TO" "$(pi_post_e $V $(uuid))" "$TO" "$(pi_post_e $V $(uuid))"
tr_one_wins DOCUMENT_NOT_DRAFT "25a"
[ "$(pi_status $V)" = "posted" ] && [ "$(pi_entries $V)" = "1" ] && [ "$(pi_bal)" = "4.000000" ] \
  || fail "25a: posted once, one entry, 4 received (status $(pi_status $V), entries $(pi_entries $V), balance $(pi_bal))"
pi_ties "25a"
# 25b. one request id from two sessions (a retry after a lost answer): the second waits for the request id, then replays
V=$(pi_draft 3) || fail "25b draft"; RQ=$(uuid)
aj_two "$TO" "$(pi_post_e $V $RQ)" "$TO" "$(pi_post_e $V $RQ)"
[ $r1 -eq 0 ] && [ $r2 -eq 0 ] || fail "25b: both sessions must succeed: $(cat "$T"/t*.err)"
grep -q '"replayed": true' "$T/t2.out" && ! grep -q '"replayed"' "$T/t1.out" || fail "25b: the second session replays: $(cat "$T"/t*.out)"
[ "$(pi_entries $V)" = "1" ] && [ "$(pi_bal)" = "7.000000" ] || fail "25b: one entry, received once (entries $(pi_entries $V), balance $(pi_bal))"
pi_ties "25b"
# 25c. two drafts with the same supplier invoice number posted at once: the supplier row lock serializes the check
V1=$(pi_draft 1 ZP-9) || fail "25c draft 1"; V2=$(pi_draft 2 zp-9) || fail "25c draft 2"
aj_two "$TO" "$(pi_post_e $V1 $(uuid))" "$TO" "$(pi_post_e $V2 $(uuid))"
tr_one_wins duplicate "25c"
[ "$(( $(pi_status $V1 | grep -c '^posted$') + $(pi_status $V2 | grep -c '^posted$') ))" = "1" ] && [ "$(pi_bal)" = "8.000000" ] \
  || fail "25c: one of the two posted (balance $(pi_bal))"
pi_ties "25c"
echo "ok - 25: purchase invoices from two sessions: two posts of one draft (one DOCUMENT_NOT_DRAFT), one request id twice (one post, one replay), one supplier invoice number on two drafts at once (one supplier_invoice_no/duplicate); one entry per posted invoice, stock received once, the ledger gap unchanged"

# ---------------------------------------------------------------- 26. (T005 Task 5) purchase returns from two sessions
pr_post_e() { echo "public.purchase_return_post('$TC', jsonb_build_object('invoice_id','$1','lines',jsonb_build_array(jsonb_build_object('original_line_id','$2','qty',$3))), '$4')"; }
pr_count() { "${P[@]}" -c "select count(*) from public.purchase_returns where company_id = '$TC' and original_invoice_id = '$1'"; }
pr_ties() {
  pi_ties "$1"
  bad=$("${P[@]}" -c "select count(*) from public.purchase_returns x where x.company_id = '$TC'
                       and (select count(*) from public.journal_entries e where e.company_id = x.company_id and e.source_type = 'purchase_return' and e.source_id = x.id) <> 1")
  [ "$bad" = "0" ] || fail "$1: a purchase return without exactly one entry"
}
V=$(pi_draft 5) || fail "26 draft"
"${P[@]}" -c "begin; $TCLAIMS select public.purchase_invoice_post('$TC', '$V', '$(uuid)'); commit;" >/dev/null || fail "26 post"
VL=$("${P[@]}" -c "select id from public.purchase_invoice_lines where company_id = '$TC' and invoice_id = '$V'")
B26=$(pi_bal)
# 26a. two returns of 3 of the same 5 at once: one exceeds_invoiced
aj_two "$TO" "$(pr_post_e $V $VL 3 $(uuid))" "$TO" "$(pr_post_e $V $VL 3 $(uuid))"
tr_one_wins exceeds_invoiced "26a"
[ "$(pr_count $V)" = "1" ] && [ "$(pi_bal)" = "$(echo "$B26" | awk '{printf "%.6f", $1 - 3}')" ] \
  || fail "26a: one return of 3 (returns $(pr_count $V), balance $(pi_bal) from $B26)"
pr_ties "26a"
# 26b. one request id from two sessions: the second waits for the request id, then replays
RQ=$(uuid)
aj_two "$TO" "$(pr_post_e $V $VL 1 $RQ)" "$TO" "$(pr_post_e $V $VL 1 $RQ)"
[ $r1 -eq 0 ] && [ $r2 -eq 0 ] || fail "26b: both sessions must succeed: $(cat "$T"/t*.err)"
grep -q '"replayed": true' "$T/t2.out" && ! grep -q '"replayed"' "$T/t1.out" || fail "26b: the second session replays: $(cat "$T"/t*.out)"
[ "$(pr_count $V)" = "2" ] && [ "$(pi_bal)" = "$(echo "$B26" | awk '{printf "%.6f", $1 - 4}')" ] \
  || fail "26b: one more return of 1 (returns $(pr_count $V), balance $(pi_bal))"
pr_ties "26b"
# 26c. (review) a credit note and a sale of the same item at once, both orders: they queue on the item, both commit, invariants hold
pr_credit_e() { echo "public.purchase_return_post('$TC', jsonb_build_object('kind','price_credit','invoice_id','$1','amount',$2), '$(uuid)')"; }
ps_draft() { # a one-unit cash sale of the purchase item, saved by the owner
  "${P[@]}" -c "begin; $TCLAIMS select (public.sales_invoice_save_draft('$TC', jsonb_build_object('warehouse_id','$TW','lines',jsonb_build_array(jsonb_build_object('item_id','$PI_ITEM','qty',1,'unit_price',10)),'payments',jsonb_build_array(jsonb_build_object('method','cash','amount',10,'currency','SDG')))) ->> 'id'); commit;" | grep -E '^[0-9a-f-]{36}$'
}
ps_cost() { "${P[@]}" -c "select -k.cost_amount from public.stock_moves m join public.stock_move_costs k on k.move_id = m.id where m.company_id = '$TC' and m.source_id = '$1'"; }
pi_state() { "${P[@]}" -F ' ' -c "select ic.stock_value_base, (select sum(qty) from public.stock_balances sb join public.warehouses w on w.id = sb.warehouse_id where sb.company_id = '$TC' and sb.item_id = '$PI_ITEM' and w.kind <> 'transit') from public.item_costs ic where ic.company_id = '$TC' and ic.item_id = '$PI_ITEM'"; }
pc_credits() { "${P[@]}" -c "select count(*) from public.purchase_returns where company_id = '$TC' and original_invoice_id = '$1' and kind = 'price_credit'"; }
for ORDER in credit_first sale_first; do
  V=$(pi_draft 4) || fail "26c draft ($ORDER)"
  "${P[@]}" -c "begin; $TCLAIMS select public.purchase_invoice_post('$TC', '$V', '$(uuid)'); commit;" >/dev/null || fail "26c post ($ORDER)"
  S=$(ps_draft) || fail "26c sale draft ($ORDER)"
  read -r SV0 SQ0 < <(pi_state)
  if [ "$ORDER" = credit_first ]; then
    aj_two "$TO" "$(pr_credit_e $V 4)" "$TO" "$(si_post_e $S)"
    WANT=$(awk -v v="$SV0" -v q="$SQ0" 'BEGIN { printf "%.2f", (v - 4) / q }')   # the sale waited: the credited average
  else
    aj_two "$TO" "$(si_post_e $S)" "$TO" "$(pr_credit_e $V 4)"
    WANT=$(awk -v v="$SV0" -v q="$SQ0" 'BEGIN { printf "%.2f", v / q }')         # the sale went first: the average before the credit
  fi
  [ $r1 -eq 0 ] && [ $r2 -eq 0 ] || fail "26c ($ORDER): both sessions must succeed: $(cat "$T"/t*.err)"
  [ "$(pc_credits $V)" = "1" ] && [ "$(si_status $S)" = "posted" ] || fail "26c ($ORDER): one credit note, the sale posted"
  GOT=$(ps_cost $S)
  [ "$(awk -v a="$GOT" -v b="$WANT" 'BEGIN { print (a + 0 == b + 0) ? "y" : "n" }')" = "y" ] \
    || fail "26c ($ORDER): the sale cost $GOT, expected $WANT (state before: value $SV0, qty $SQ0): they did not queue on the item"
  pr_ties "26c $ORDER"
done
echo "ok - 26: purchase returns from two sessions: two returns of the same invoice line at once (one qty/exceeds_invoiced), one request id twice (one post, one replay), a credit note and a sale of the same item at once in both orders (queued, both commit, the second sees the first); one entry per return, the stock left once, the ledger gap unchanged"

# ---------------------------------------------------------------- 27. (T005 Task 6) supplier payments from two sessions
SP_SUP=$("${P[@]}" -c "begin; $TCLAIMS select (public.supplier_upsert('$TC', '{\"code\":\"ZPS2\",\"name\":\"مورد السداد\",\"currency\":\"SDG\"}'::jsonb) ->> 'id'); commit;" | grep -E '^[0-9a-f-]{36}$') || fail "27 supplier"
sp_inv() { # -> a posted purchase invoice of 100 (10 x 10) of SP_SUP
  local v; v=$("${P[@]}" -c "begin; $TCLAIMS select (public.purchase_invoice_save_draft('$TC', jsonb_build_object('warehouse_id','$TW','supplier_id','$SP_SUP','lines',jsonb_build_array(jsonb_build_object('item_id','$PI_ITEM','qty',10,'unit_cost',10)))) ->> 'id'); commit;" | grep -E '^[0-9a-f-]{36}$') || return 1
  "${P[@]}" -c "begin; $TCLAIMS select public.purchase_invoice_post('$TC', '$v', '$(uuid)'); commit;" >/dev/null || return 1
  echo "$v"
}
sp_e() { # request_id amount [invoice]  (with an invoice: explicit allocation of the whole amount)
  echo "public.supplier_payment_post('$TC', jsonb_build_object('request_id','$1','supplier_id','$SP_SUP','cash_account_id','$RC_BOX','amount',$2${3:+,'allocations',jsonb_build_array(jsonb_build_object('document_type','purchase_invoice','document_id','$3','amount',$2))}))"
}
sp_cancel_e() { echo "public.purchase_invoice_cancel('$TC', '$1', 'إلغاء متزامن')"; }
sp_alloc() { "${P[@]}" -c "select coalesce(sum(a.amount), 0) from public.voucher_allocations a join public.vouchers v on v.id = a.voucher_id where a.company_id = '$TC' and a.document_id = '$1' and v.status = 'posted'"; }
sp_ties() {
  pi_ties "$1"
  bad=$("${P[@]}" -c "select count(*) from public.vouchers v where v.company_id = '$TC' and v.status = 'posted'
                       and (select count(*) from public.journal_entries e where e.company_id = v.company_id and e.source_type = 'voucher' and e.source_id = v.id) <> 1")
  [ "$bad" = "0" ] || fail "$1: a posted voucher without exactly one entry"
  [ "$("${P[@]}" -c "select coalesce(sum(credit - debit), 0) from public.journal_lines l join public.journal_entries e on e.id = l.entry_id where l.company_id = '$TC' and l.party_type = 'supplier' and l.party_id = '$SP_SUP' and e.status = 'posted' and e.source_type <> 'reversal'")" \
    = "$("${P[@]}" -c "select (select coalesce(sum(balance_due), 0) from public.purchase_invoices where company_id = '$TC' and supplier_id = '$SP_SUP' and status = 'posted') - (select coalesce(sum(amount), 0) from public.vouchers where company_id = '$TC' and party_id = '$SP_SUP' and status = 'posted' and type = 'payment')")" ] \
    || fail "$1: the supplier's ledger = posted invoices - posted payments"
  [ "$("${P[@]}" -c "select count(*) from public.purchase_invoices i where i.company_id = '$TC' and i.supplier_id = '$SP_SUP' and (select coalesce(sum(a.amount), 0) from public.voucher_allocations a join public.vouchers v on v.id = a.voucher_id where a.document_id = i.id and v.status = 'posted') > i.balance_due")" = "0" ] \
    || fail "$1: an invoice is over-allocated"
}
# 27a. two automatic payments of 100 at once, one invoice of 100: the first pays it; the second waits for it, sees that nothing is owed any more and is refused
# (T014-3: it was posted as an advance without a word). With a yes to the surplus he was shown the second is an advance.
V=$(sp_inv) || fail "27a invoice"
aj_two "$TO" "$(sp_e $(uuid) 100)" "$TO" "$(sp_e $(uuid) 100)"
tr_one_wins exceeds_owed "27a"
grep -hq '"owed": 0[.0]*, "field": "amount", "surplus": 100[.0]*' "$T"/t*.err || fail "27a: the second is told that nothing is owed: $(cat "$T"/t*.err)"
[ "$(sp_alloc $V)" = "100.0000" ] || fail "27a: the invoice is allocated exactly 100 (allocated $(sp_alloc $V))"
"${P[@]}" -c "begin; $TCLAIMS select $(sp_e $(uuid) 100 | sed "s/'amount',100/'amount',100,'confirm_surplus',100/")::text; commit;" | grep -q '"unallocated": 100' || fail "27a: with a yes it goes on account"
sp_ties "27a"
# 27a2. a payment voucher (the accounting way) and a payment of the same debt at once, both orders: voucher_post queues on the supplier too
for ORDER in voucher payment; do
  SP_DUE=$("${P[@]}" -c "select coalesce(sum(case when kind = 'advance' then -owed else owed end), 0) from private.supplier_open_items('$TC', '$SP_SUP')")
  V=$(sp_inv) || fail "27a2 invoice"
  SP_DUE=$(awk -v d="$SP_DUE" 'BEGIN { printf "%.2f", d + 100 }')
  if [ "$(awk -v d="$SP_DUE" 'BEGIN { print (d > 0) ? "y" : "n" }')" = "n" ]; then V=$(sp_inv) || fail "27a2 second invoice"; SP_DUE=$(awk -v d="$SP_DUE" 'BEGIN { printf "%.2f", d + 100 }'); fi
  D=$("${P[@]}" -c "begin; $TCLAIMS select (public.voucher_save_draft('$TC', jsonb_build_object('type','payment','cash_account_id','$RC_BOX','party_type','supplier','party_id','$SP_SUP','amount',$SP_DUE)) ->> 'id'); commit;" | grep -E '^[0-9a-f-]{36}$') || fail "27a2 draft"
  VE="public.voucher_post('$TC', '$D')"; PE=$(sp_e $(uuid) $SP_DUE)
  if [ "$ORDER" = "voucher" ]; then aj_two "$TO" "$VE" "$TO" "$PE"; else aj_two "$TO" "$PE" "$TO" "$VE"; fi
  tr_one_wins exceeds_owed "27a2 $ORDER first"
done
# 27b. a payment naming an invoice vs its cancel, both orders
V=$(sp_inv) || fail "27b invoice"
aj_two "$TO" "$(sp_e $(uuid) 100 $V)" "$TO" "$(sp_cancel_e $V)"
tr_one_wins has_settlements "27b payment first"
[ "$(pi_status $V)" = "posted" ] && [ "$(sp_alloc $V)" = "100.0000" ] || fail "27b: the payment won, the invoice stays posted"
V=$(sp_inv) || fail "27b invoice 2"
aj_two "$TO" "$(sp_cancel_e $V)" "$TO" "$(sp_e $(uuid) 100 $V)"
tr_one_wins not_open "27b cancel first"
[ "$(pi_status $V)" = "cancelled" ] && [ "$(sp_alloc $V)" = "0" ] || fail "27b: the cancel won, nothing allocated (status $(pi_status $V))"
sp_ties "27b"
# 27c. the interleaving of I1: session 1 holds the supplier row (as supplier_payment_post does before allocate_settlement locks the invoice),
# the cancel arrives 0.4 s later; then session 1 allocates to the invoice. Fixed order: the cancel waits on the supplier holding nothing, the
# payment commits, the cancel is refused has_settlements. Old order (invoice -> supplier): the cancel holds the invoice and the payment deadlocks.
V=$(sp_inv) || fail "27c invoice"
rm -f "$T"/t*.err "$T"/t*.out
"${P[@]}" -c "begin; $TCLAIMS select 1 from public.suppliers where company_id = '$TC' and id = '$SP_SUP' for no key update; select pg_sleep(1.5); select $(sp_e $(uuid) 100 $V)::text; commit;" >"$T/t1.out" 2>"$T/t1.err" & p1=$!
sleep 0.4
"${P[@]}" -c "begin; $TCLAIMS select $(sp_cancel_e $V)::text; commit;" >"$T/t2.out" 2>"$T/t2.err" & p2=$!
wait $p1; r1=$?; wait $p2; r2=$?
cat "$T"/t*.err | grep -qi "deadlock\|40P01" && fail "27c: a deadlock: $(cat "$T"/t*.err)"
[ $r1 -eq 0 ] && [ $r2 -ne 0 ] || fail "27c: the payment commits and the cancel is refused (exit $r1/$r2): $(cat "$T"/t*.err)"
grep -q has_settlements "$T/t2.err" || fail "27c: the cancel says has_settlements: $(cat "$T/t2.err")"
[ "$(pi_status $V)" = "posted" ] && [ "$(sp_alloc $V)" = "100.0000" ] || fail "27c: the invoice stays posted and allocated 100"
sp_ties "27c"
echo "ok - 27: supplier payments from two sessions: two automatic payments of one supplier (queued; the first pays the invoice, the second is refused: nothing is owed; on account with a yes), a payment voucher against a payment in both orders (one wins), a payment vs the cancel of its invoice in both orders (has_settlements / not_open), the payment-holds-the-supplier interleaving (no deadlock: the cancel locks the supplier before the invoice); one entry per voucher, the supplier's ledger ties, never over-allocated"

# ---------------------------------------------------------------- 28. (T005 Task 7) attendance leave balances and employee advances from two sessions
HR_EMP=$("${P[@]}" -c "begin; $TCLAIMS select (public.employee_upsert('$TC', jsonb_build_object('full_name','موظف التزامن','branch_id','$TB','hired_on','2020-01-01')) ->> 'id'); commit;" | grep -E '^[0-9a-f-]{36}$') || fail "28 employee"
HR_LT=$("${P[@]}" -c "insert into public.leave_types (company_id, code, name_ar, annual_days) values ('$TC', 'ONEDAY', 'يوم واحد', 1) returning id" | grep -E '^[0-9a-f-]{36}$') || fail "28 leave type"
hr_leave_e() { echo "public.attendance_record('$TC', jsonb_build_array(jsonb_build_object('employee_id','$HR_EMP','day','$1','status','leave','leave_type_id','$HR_LT')))"; }
hr_adv_e() { echo "public.advance_create('$TC', jsonb_build_object('request_id','$1','employee_id','$HR_EMP','amount',$2,'installments',2,'start_month',to_char((now() at time zone 'Africa/Khartoum') + interval '1 month','YYYY-MM'),'cash_account_id','$RC_BOX'))"; }
hr_ties() {
  bad=$("${P[@]}" -c "select count(*) from public.vouchers v where v.company_id = '$TC' and v.status = 'posted'
                       and (select count(*) from public.journal_entries e where e.company_id = v.company_id and e.source_type = 'voucher' and e.source_id = v.id) <> 1")
  [ "$bad" = "0" ] || fail "$1: a posted voucher without exactly one entry"
  [ "$("${P[@]}" -c "select round(coalesce(sum(l.debit - l.credit), 0), 2) from public.journal_lines l join public.accounts a on a.id = l.account_id where l.company_id = '$TC' and a.system_key = 'employee_advances' and l.party_type = 'employee' and l.party_id = '$HR_EMP'")" \
    = "$("${P[@]}" -c "select round(coalesce(sum(amount), 0), 2) from public.employee_advances where company_id = '$TC' and employee_id = '$HR_EMP' and status = 'active'")" ] \
    || fail "$1: the employee's 1151 balance = his active advances"
  [ "$("${P[@]}" -c "select count(*) from public.journal_lines l join public.accounts a on a.id = l.account_id where l.company_id = '$TC' and a.system_key = 'employee_advances' and l.party_type is distinct from 'employee'")" = "0" ] \
    || fail "$1: a 1151 line without an employee party"
}
# 28a. the last day of a 1-day leave balance from two sessions (two different days): exactly one is recorded, the other insufficient_balance
aj_two "$TO" "$(hr_leave_e 2025-02-03)" "$TO" "$(hr_leave_e 2025-02-04)"
tr_one_wins insufficient_balance "28a"
[ "$("${P[@]}" -c "select used from public.leave_balances where company_id = '$TC' and employee_id = '$HR_EMP' and leave_type_id = '$HR_LT' and year = 2025")" = "1.0" ] \
  || fail "28a: the balance is used exactly once"
[ "$("${P[@]}" -c "select count(*) from public.attendance_days where company_id = '$TC' and employee_id = '$HR_EMP' and leave_type_id = '$HR_LT'")" = "1" ] \
  || fail "28a: exactly one leave day recorded"
# 28b. one advance request from two sessions (a lost reply and a second tap): one advance, one voucher, the second session replays
REQ=$(uuid)
aj_two "$TO" "$(hr_adv_e $REQ 1000)" "$TO" "$(hr_adv_e $REQ 1000)"
[ $r1 -eq 0 ] && [ $r2 -eq 0 ] || fail "28b: both sessions answer: $(cat "$T"/t*.err)"
grep -q '"replayed": true' "$T/t2.out" || fail "28b: the second session replays: $(cat "$T/t2.out")"
[ "$("${P[@]}" -c "select count(*) from public.employee_advances where company_id = '$TC' and request_id = '$REQ'")" = "1" ] || fail "28b: one advance"
[ "$("${P[@]}" -c "select count(*) from public.vouchers where company_id = '$TC' and client_request_id = '$REQ'")" = "1" ] || fail "28b: one voucher"
hr_ties "28b"
# 28c. two different advances of one employee at once: both paid (the employee row queues them), each with its own voucher and schedule
aj_two "$TO" "$(hr_adv_e $(uuid) 400)" "$TO" "$(hr_adv_e $(uuid) 600)"
[ $r1 -eq 0 ] && [ $r2 -eq 0 ] || fail "28c: both advances are paid: $(cat "$T"/t*.err)"
[ "$("${P[@]}" -c "select count(*) from public.employee_advances where company_id = '$TC' and employee_id = '$HR_EMP'")" = "3" ] || fail "28c: three advances in all"
[ "$("${P[@]}" -c "select count(*) from public.employee_advances a where a.company_id = '$TC' and a.amount <> (select sum(i.amount) from public.advance_installments i where i.advance_id = a.id and i.status <> 'postponed')")" = "0" ] \
  || fail "28c: every schedule sums to its advance"
hr_ties "28c"
# 28d. (fix round 1, m1) two component sets of one employee at once, the later start first: the employee row (FOR NO KEY UPDATE) queues the
# second, which then sees the later row and is refused not_latest (with FOR SHARE both passed the check and the rows overlapped)
HR_PC=$("${P[@]}" -c "select id from public.pay_components where company_id = '$TC' and code = 'HOUSING'")
hr_comp_e() { echo "public.employee_component_set('$TC', '$HR_EMP', jsonb_build_object('component_id','$HR_PC','rate',$2,'effective_from','$1'))"; }
aj_two "$TO" "$(hr_comp_e 2025-06-01 10)" "$TO" "$(hr_comp_e 2025-03-01 5)"
[ $r1 -eq 0 ] && [ $r2 -ne 0 ] || fail "28d: the later start commits, the earlier one is refused (exit $r1/$r2): $(cat "$T"/t*.err)"
grep -q not_latest "$T/t2.err" || fail "28d: the second set says not_latest: $(cat "$T/t2.err")"
[ "$("${P[@]}" -c "select count(*) from public.employee_components where company_id = '$TC' and employee_id = '$HR_EMP'")" = "1" ] || fail "28d: one component row"
echo "ok - 28: HR from two sessions: the last day of a leave balance (one recorded, the other insufficient_balance, used once), one advance request twice (one advance and voucher, the second session replays), two advances of one employee at once (both paid, queued on the employee), two component sets at once (not_latest); one entry per voucher, 1151 per employee = his active advances"
# ---------------------------------------------------------------- 29. (T005 Task 8) payroll runs from two sessions
PR_CM=$("${P[@]}" -c "select date_trunc('month', now() at time zone 'Africa/Khartoum')::date")
PR_PM=$("${P[@]}" -c "select (date_trunc('month', now() at time zone 'Africa/Khartoum') - interval '1 month')::date")
# the fiscal year of the last month (a run in January reaches into the year before; the fixture company has the current year only)
"${P[@]}" <<SQL >/dev/null || fail "29 fiscal year"
do \$\$
declare v_y int := extract(year from '$PR_PM'::date)::int; v_fy uuid;
begin
  if not exists (select 1 from public.fiscal_years where company_id = '$TC' and start_date <= '$PR_PM'::date and end_date >= '$PR_PM'::date) then
    insert into public.fiscal_years (company_id, start_date, end_date) values ('$TC', make_date(v_y, 1, 1), make_date(v_y, 12, 31)) returning id into v_fy;
    insert into public.fiscal_periods (company_id, fiscal_year_id, start_date, end_date)
    select '$TC', v_fy, (make_date(v_y, 1, 1) + make_interval(months => g.n))::date, ((make_date(v_y, 1, 1) + make_interval(months => g.n + 1))::date - 1)
      from generate_series(0, 11) as g(n);
  end if;
end \$\$;
SQL
"${P[@]}" -c "begin; $TCLAIMS select public.employee_salary_set('$TC', '$HR_EMP', jsonb_build_object('effective_from','2020-01-01','basic',300000)); commit;" >/dev/null || fail "29 salary"
HR_EMP2=$("${P[@]}" -c "begin; $TCLAIMS select (public.employee_upsert('$TC', jsonb_build_object('full_name','موظف التزامن 2','branch_id','$TB','hired_on','2020-01-01')) ->> 'id'); commit;" | grep -E '^[0-9a-f-]{36}$') || fail "29 employee 2"
"${P[@]}" -c "begin; $TCLAIMS select public.employee_salary_set('$TC', '$HR_EMP2', jsonb_build_object('effective_from','2020-01-01','basic',200000)); commit;" >/dev/null || fail "29 salary 2"
PR_ADV=$("${P[@]}" -c "begin; $TCLAIMS select (public.advance_create('$TC', jsonb_build_object('request_id',gen_random_uuid(),'employee_id','$HR_EMP','amount',1000,'installments',1,'start_month',to_char('$PR_CM'::date,'YYYY-MM'),'cash_account_id','$RC_BOX')) ->> 'id'); commit;" | grep -E '^[0-9a-f-]{36}$') || fail "29 advance"
PR_INST=$("${P[@]}" -c "select id from public.advance_installments where advance_id = '$PR_ADV'")
pr_run() { "${P[@]}" -c "begin; $TCLAIMS select (public.payroll_run_create('$TC', '$1'::date, null) ->> 'id'); commit;" | grep -E '^[0-9a-f-]{36}$'; }
pr_ties() {
  [ "$("${P[@]}" -c "select count(*) from public.payroll_runs r where r.company_id = '$TC' and r.status in ('approved','paid')
                       and (select count(*) from public.journal_entries e where e.company_id = r.company_id and e.source_type = 'payroll_run' and e.source_id = r.id) <> 1")" = "0" ] \
    || fail "$1: one entry per approved run"
  [ "$("${P[@]}" -c "select round(coalesce(sum(l.credit - l.debit), 0), 2) from public.journal_lines l join public.accounts a on a.id = l.account_id where l.company_id = '$TC' and a.system_key = 'salaries_payable'")" \
    = "$("${P[@]}" -c "select round(coalesce(sum(pl.net - pl.paid_amount), 0), 2) from public.payroll_lines pl join public.payroll_runs r on r.id = pl.run_id where pl.company_id = '$TC' and r.status in ('approved','paid')")" ] \
    || fail "$1: 2121 = approved net - paid"
  [ "$("${P[@]}" -c "select round(coalesce(sum(l.debit - l.credit), 0), 2) from public.journal_lines l join public.accounts a on a.id = l.account_id where l.company_id = '$TC' and a.system_key = 'employee_advances' and l.party_id = '$HR_EMP'")" \
    = "$("${P[@]}" -c "select round(coalesce(sum(i.amount), 0), 2) from public.advance_installments i join public.employee_advances a on a.id = i.advance_id where a.company_id = '$TC' and a.employee_id = '$HR_EMP' and a.status = 'active' and i.status = 'scheduled'")" ] \
    || fail "$1: 1151 = the scheduled installments of the active advances"
  hr_ties "$1"
}
# 29a. the approve holds the employees; attendance for that month waits, then is refused (the run is approved when it reads)
PR_R1=$(pr_run "$PR_PM") || fail "29a run"
aj_two "$TO" "public.payroll_run_approve('$TC', '$PR_R1')" "$TO" "public.attendance_record('$TC', jsonb_build_array(jsonb_build_object('employee_id','$HR_EMP','day',('$PR_PM'::date + 2)::text,'status','absent')))"
[ $r1 -eq 0 ] && [ $r2 -ne 0 ] || fail "29a: the approve commits, the attendance is refused (exit $r1/$r2): $(cat "$T"/t*.err)"
grep -q payroll_approved "$T/t2.err" || fail "29a: the attendance says payroll_approved: $(cat "$T/t2.err")"
[ "$("${P[@]}" -c "select count(*) from public.attendance_days where company_id = '$TC' and employee_id = '$HR_EMP' and day = '$PR_PM'::date + 2")" = "0" ] || fail "29a: no attendance row"
pr_ties "29a"
# 29b. attendance and a postponement hold the employee; the approve waits, then computes the absence and deducts nothing postponed
PR_R2=$(pr_run "$PR_CM") || fail "29b run"
aj_two "$TO" "(public.attendance_record('$TC', jsonb_build_array(jsonb_build_object('employee_id','$HR_EMP','day','$PR_CM','status','absent')))::text || public.advance_installment_postpone('$TC', '$PR_INST', 'ظرف')::text)" \
       "$TO" "public.payroll_run_approve('$TC', '$PR_R2')"
[ $r1 -eq 0 ] && [ $r2 -eq 0 ] || fail "29b: both commit (exit $r1/$r2): $(cat "$T"/t*.err)"
[ "$("${P[@]}" -c "select absence || ':' || advances from public.payroll_lines where run_id = '$PR_R2' and employee_id = '$HR_EMP'")" = "10000.00:0.00" ] \
  || fail "29b: the approve saw the absence and the postponement: $("${P[@]}" -c "select absence || ':' || advances from public.payroll_lines where run_id = '$PR_R2'")"
[ "$("${P[@]}" -c "select status from public.advance_installments where id = '$PR_INST'")" = "postponed" ] || fail "29b: the installment is postponed, not deducted"
pr_ties "29b"
# 29c. two pays of one employee of a run at once: one voucher, the other already_paid
aj_two "$TO" "public.payroll_run_pay('$TC', '$PR_R1', '$RC_BOX', array['$HR_EMP']::uuid[])" "$TO" "public.payroll_run_pay('$TC', '$PR_R1', '$RC_BOX', array['$HR_EMP']::uuid[])"
tr_one_wins already_paid "29c"
[ "$("${P[@]}" -c "select count(*) from public.payroll_payments where run_id = '$PR_R1'")" = "1" ] || fail "29c: one payment"
[ "$("${P[@]}" -c "select paid_amount = net from public.payroll_lines where run_id = '$PR_R1' and employee_id = '$HR_EMP'")" = "t" ] || fail "29c: the employee is paid"
pr_ties "29c"
# 29d. two approves of one draft (a correction) at once: one entry, the other DOCUMENT_NOT_DRAFT
PR_R3=$("${P[@]}" -c "begin; $TCLAIMS select (public.payroll_run_correct('$TC', '$PR_R2', 'تصحيح') ->> 'id'); commit;" | grep -E '^[0-9a-f-]{36}$') || fail "29d correction"
"${P[@]}" -c "begin; $TCLAIMS select public.payroll_line_adjust('$TC', (select id from public.payroll_lines where run_id = '$PR_R3' and employee_id = '$HR_EMP'), jsonb_build_object('kind','bonus','amount',500,'reason','حافز')); commit;" >/dev/null || fail "29d adjust"
aj_two "$TO" "public.payroll_run_approve('$TC', '$PR_R3')" "$TO" "public.payroll_run_approve('$TC', '$PR_R3')"
tr_one_wins DOCUMENT_NOT_DRAFT "29d"
[ "$("${P[@]}" -c "select count(*) from public.journal_entries where company_id = '$TC' and source_type = 'payroll_run' and source_id = '$PR_R3'")" = "1" ] || fail "29d: one entry"
pr_ties "29d"
# 29e / 29f (fix round 1, I1): a session paused right after it inserted a journal entry of the source type named by conc.pause (it holds the
# branch's journal sequence row from private.next_number until it commits)
"${P[@]}" <<'SQL' >/dev/null || fail "29 pause fixture"
create or replace function public.zz_conc_pause() returns trigger language plpgsql as $f$
begin
  if new.source_type = current_setting('conc.pause', true) then
    perform pg_sleep(1.5);
  end if;
  return null;
end $f$;
create trigger zz_conc_pause after insert on public.journal_entries for each row execute function public.zz_conc_pause();
SQL
pr_two() { # pause source_type, expr1 (paused session), expr2 (0.4 s later); both as the owner
  rm -f "$T"/t*.err "$T"/t*.out
  "${P[@]}" -c "begin; $TCLAIMS select set_config('conc.pause', '$1', true); select ($2)::text; commit;" >"$T/t1.out" 2>"$T/t1.err" & p1=$!
  sleep 0.4
  "${P[@]}" -c "begin; $TCLAIMS select ($3)::text; commit;" >"$T/t2.out" 2>"$T/t2.err" & p2=$!
  wait $p1; r1=$?; wait $p2; r2=$?
}
pr_adv() { "${P[@]}" -c "begin; $TCLAIMS select (public.advance_create('$TC', jsonb_build_object('request_id',gen_random_uuid(),'employee_id','$HR_EMP','amount',300,'installments',1,'start_month',to_char((now() at time zone 'Africa/Khartoum') + interval '1 month','YYYY-MM'),'cash_account_id','$RC_BOX')) ->> 'voucher_id'); commit;" | grep -E '^[0-9a-f-]{36}$'; }
pr_cor() { # a correction of the last month's run with a bonus: a draft whose approve posts an entry
  local c; c=$("${P[@]}" -c "begin; $TCLAIMS select (public.payroll_run_correct('$TC', '$PR_R1', 'تصحيح') ->> 'id'); commit;" | grep -E '^[0-9a-f-]{36}$') || return 1
  "${P[@]}" -c "begin; $TCLAIMS select public.payroll_line_adjust('$TC', (select id from public.payroll_lines where run_id = '$c' and employee_id = '$HR_EMP'), jsonb_build_object('kind','bonus','amount',100,'reason','حافز')); commit;" >/dev/null || return 1
  echo "$c"
}
pr_both() { # label: both sessions commit, nothing deadlocked
  [ $r1 -eq 0 ] && [ $r2 -eq 0 ] || fail "$1: both sessions commit (exit $r1/$r2): $(cat "$T"/t*.err)"
  ! grep -qi deadlock "$T"/t*.err || fail "$1: deadlock: $(cat "$T"/t*.err)"
}
# 29e-1. the cancel of an advance voucher first (paused holding the sequence row), then an approve that locks the same advance
PR_V=$(pr_adv) || fail "29e-1 advance"; PR_C=$(pr_cor) || fail "29e-1 correction"
pr_two reversal "public.voucher_cancel('$TC', '$PR_V', 'خطأ')" "public.payroll_run_approve('$TC', '$PR_C')"
pr_both "29e-1"
[ "$("${P[@]}" -c "select status from public.employee_advances where voucher_id = '$PR_V'")" = "cancelled" ] || fail "29e-1: the advance is cancelled"
[ "$("${P[@]}" -c "select status from public.payroll_runs where id = '$PR_C'")" = "approved" ] || fail "29e-1: the correction is approved"
pr_ties "29e-1"
# 29e-2. the approve first (paused holding the sequence row), then the cancel of an advance voucher it locked
PR_V=$(pr_adv) || fail "29e-2 advance"; PR_C=$(pr_cor) || fail "29e-2 correction"
pr_two payroll_run "public.payroll_run_approve('$TC', '$PR_C')" "public.voucher_cancel('$TC', '$PR_V', 'خطأ')"
pr_both "29e-2"
[ "$("${P[@]}" -c "select status from public.employee_advances where voucher_id = '$PR_V'")" = "cancelled" ] || fail "29e-2: the advance is cancelled"
pr_ties "29e-2"
# 29f-1. the cancel of a pay voucher first (paused holding the sequence row), then a pay of another employee of the same run
PR_V=$("${P[@]}" -c "select voucher_id from public.payroll_payments where run_id = '$PR_R1' and status = 'posted'")
pr_two reversal "public.voucher_cancel('$TC', '$PR_V', 'خطأ')" "public.payroll_run_pay('$TC', '$PR_R1', '$RC_BOX', array['$HR_EMP2']::uuid[])"
pr_both "29f-1"
[ "$("${P[@]}" -c "select string_agg((paid_amount = case when employee_id = '$HR_EMP' then 0 else net end)::text, ',') from public.payroll_lines where run_id = '$PR_R1'")" = "true,true" ] \
  || fail "29f-1: the second employee paid, the first unpaid again: $("${P[@]}" -c "select string_agg(net || '/' || paid_amount, ',') from public.payroll_lines where run_id = '$PR_R1'")"
pr_ties "29f-1"
# 29f-2. a pay first (paused holding the run and the sequence row), then the cancel of the run's other pay voucher
PR_V=$("${P[@]}" -c "select voucher_id from public.payroll_payments where run_id = '$PR_R1' and status = 'posted'")
pr_two voucher "public.payroll_run_pay('$TC', '$PR_R1', '$RC_BOX', array['$HR_EMP']::uuid[])" "public.voucher_cancel('$TC', '$PR_V', 'خطأ')"
pr_both "29f-2"
[ "$("${P[@]}" -c "select string_agg((paid_amount = case when employee_id = '$HR_EMP' then net else 0 end)::text, ',') from public.payroll_lines where run_id = '$PR_R1'")" = "true,true" ] \
  || fail "29f-2: the first employee paid, the second unpaid again: $("${P[@]}" -c "select string_agg(net || '/' || paid_amount, ',') from public.payroll_lines where run_id = '$PR_R1'")"
pr_ties "29f-2"
pr_corneg() { # employee: a correction of the last month's run with an overpayment of 100 on that employee (a negative delta)
  local c; c=$("${P[@]}" -c "begin; $TCLAIMS select (public.payroll_run_correct('$TC', '$PR_R1', 'تصحيح') ->> 'id'); commit;" | grep -E '^[0-9a-f-]{36}$') || return 1
  "${P[@]}" -c "begin; $TCLAIMS select public.payroll_line_adjust('$TC', (select id from public.payroll_lines where run_id = '$c' and employee_id = '$1'), jsonb_build_object('kind','other','amount',-100,'reason','زيادة في الصرف')); commit;" >/dev/null || return 1
  echo "$c"
}
# 29g (fix round 2, N1). the approve of a correction first (paused holding the sequence row), then a pay of the corrected run: on fd8f45b the
# approve locked the corrected run's regular lines only after post_journal while the pay held them and waited for the sequence row (40P01)
PR_C=$(pr_corneg "$HR_EMP2") || fail "29g-1 correction"
pr_two payroll_run "public.payroll_run_approve('$TC', '$PR_C')" "public.payroll_run_pay('$TC', '$PR_R1', '$RC_BOX', array['$HR_EMP2']::uuid[])"
pr_both "29g-1"
[ "$("${P[@]}" -c "select status from public.payroll_runs where id = '$PR_C'")" = "approved" ] || fail "29g-1: the correction is approved"
[ "$("${P[@]}" -c "select paid_amount = net from public.payroll_lines where run_id = '$PR_R1' and employee_id = '$HR_EMP2'")" = "t" ] || fail "29g-1: the pay went through"
[ "$("${P[@]}" -c "select paid_amount = net from public.payroll_lines where run_id = '$PR_C' and employee_id = '$HR_EMP2'")" = "t" ] || fail "29g-1: the pay absorbed the approved delta"
pr_ties "29g-1"
# 29g-2. a pay of the corrected run first (paused holding its lines and the sequence row), then the approve of a correction of that run
PR_V=$("${P[@]}" -c "select p.voucher_id from public.payroll_payments p join public.payroll_payment_lines x on x.payment_id = p.id join public.payroll_lines l on l.id = x.line_id where p.run_id = '$PR_R1' and p.status = 'posted' and l.employee_id = '$HR_EMP' limit 1")
"${P[@]}" -c "begin; $TCLAIMS select public.voucher_cancel('$TC', '$PR_V', 'إعادة'); commit;" >/dev/null || fail "29g-2 unpay"
PR_C=$(pr_corneg "$HR_EMP") || fail "29g-2 correction"
pr_two voucher "public.payroll_run_pay('$TC', '$PR_R1', '$RC_BOX', array['$HR_EMP']::uuid[])" "public.payroll_run_approve('$TC', '$PR_C')"
pr_both "29g-2"
[ "$("${P[@]}" -c "select status from public.payroll_runs where id = '$PR_C'")" = "approved" ] || fail "29g-2: the correction is approved"
[ "$("${P[@]}" -c "select paid_amount = net from public.payroll_lines where run_id = '$PR_R1' and employee_id = '$HR_EMP'")" = "t" ] || fail "29g-2: the pay went through"
[ "$("${P[@]}" -c "select count(*) from public.employee_advances where payroll_line_id = (select id from public.payroll_lines where run_id = '$PR_C' and employee_id = '$HR_EMP')")" = "1" ] || fail "29g-2: the delta left after the full pay became an advance"
pr_ties "29g-2"
"${P[@]}" -c "drop trigger zz_conc_pause on public.journal_entries; drop function public.zz_conc_pause();" >/dev/null || fail "29 pause fixture drop"
echo "ok - 29: payroll from two sessions: approve vs attendance (the attendance waits, then payroll_approved), attendance + postpone vs approve (the approve waits and sees both), two pays (one voucher, already_paid), two approves (one entry, DOCUMENT_NOT_DRAFT), approve / pay vs an advance / pay voucher cancel and a correction approve vs a pay of its run, in both orders (both commit, no deadlock); 2121 = net - paid, 1151 = scheduled installments, no deadlock"

# ---------------------------------------------------------------- 30. (T005 Task 10b) subscription requests from two sessions
"${P[@]}" <<'SQL' >/dev/null || fail "30 fixture"
do $$
declare v_o uuid := gen_random_uuid(); v_a uuid := gen_random_uuid(); r jsonb; v_c uuid; v_m jsonb;
begin
  insert into auth.users (id, instance_id, aud, role, email, created_at, updated_at)
  values (v_o, '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'conc-sub-owner@x.test', now(), now()),
         (v_a, '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'conc-sub-admin@x.test', now(), now());
  insert into public.platform_admins (user_id) values (v_a);
  perform set_config('request.jwt.claims', jsonb_build_object('sub', v_o, 'role', 'authenticated')::text, true);
  r := public.onboarding_create_company(jsonb_build_object('request_id', gen_random_uuid(), 'name', 'conc sub', 'branch_name', 'main'));
  v_c := (r ->> 'company_id')::uuid;
  -- T005 Task 13b: a platform admin acts from a two-step session (aal2)
  perform set_config('request.jwt.claims', jsonb_build_object('sub', v_a, 'role', 'authenticated', 'aal', 'aal2')::text, true);
  v_m := public.admin_payment_method_upsert('{"name_ar": "بنكك"}');
  insert into storage.objects (bucket_id, name) values ('subscription-receipts', v_c || '/r1.jpg'), ('subscription-receipts', v_c || '/r2.jpg');
  drop table if exists public.zz_sub;
  create table public.zz_sub (company uuid, owner uuid, admin uuid, method uuid);
  insert into public.zz_sub values (v_c, v_o, v_a, (v_m ->> 'id')::uuid);
end $$;
SQL
read -r SC SO SA SM < <("${P[@]}" -F ' ' -c "select company, owner, admin, method from public.zz_sub")
# aal2 (T005 Task 13b): the platform admin's approvals need the second step; the owner's submits do not read the claim
claims() { echo "select set_config('request.jwt.claims', '{\"sub\":\"$1\",\"role\":\"authenticated\",\"aal\":\"aal2\"}', true);"; }
sub_payload() { echo "jsonb_build_object('request_id', gen_random_uuid(), 'plan_code', 'dukkan', 'period', 'month', 'payment_method_id', '$SM', 'transaction_no', 'TX$1', 'transfer_date', to_char(current_date, 'YYYY-MM-DD'), 'amount', 12, 'receipt_path', '$SC/r$1.jpg')"; }
sub_two() { # expr1 (holds its transaction 1 s after the call), expr2 (0.3 s later); claims of $1 for both
  rm -f "$T"/s*.err "$T"/s*.out
  "${P[@]}" -c "begin; $(claims "$1") select ($2)::text; select pg_sleep(1); commit;" >"$T/s1.out" 2>"$T/s1.err" & p1=$!
  sleep 0.3
  "${P[@]}" -c "begin; $(claims "$1") select ($3)::text; commit;" >"$T/s2.out" 2>"$T/s2.err" & p2=$!
  wait $p1; r1=$?; wait $p2; r2=$?
  ! grep -qi deadlock "$T"/s*.err || fail "30: deadlock: $(cat "$T"/s*.err)"
}
# 30a. two submits at once: one pending, the other DUPLICATE pending_exists
sub_two "$SO" "public.subscription_request_submit('$SC', $(sub_payload 1))" "public.subscription_request_submit('$SC', $(sub_payload 2))"
[ $r1 -eq 0 ] || fail "30a: the first submit commits: $(cat "$T"/s1.err)"
[ $r2 -ne 0 ] && grep -q "DUPLICATE" "$T/s2.err" && grep -q "pending_exists" "$T/s2.err" || fail "30a: the second submit is DUPLICATE pending_exists (exit $r2): $(cat "$T"/s2.err)"
[ "$("${P[@]}" -c "select count(*) from public.subscription_requests where company_id = '$SC'")" = "1" ] || fail "30a: one request"
SR=$("${P[@]}" -c "select id from public.subscription_requests where company_id = '$SC'")
# 30b. two approves at once: one approval, one event, one receipt number; the other not_pending
RS0=$("${P[@]}" -c "select receipt_seq from private.platform_settings")
sub_two "$SA" "public.admin_subscription_request_approve('$SR', null)" "public.admin_subscription_request_approve('$SR', null)"
[ $r1 -eq 0 ] || fail "30b: the first approve commits: $(cat "$T"/s1.err)"
[ $r2 -ne 0 ] && grep -q "not_pending" "$T/s2.err" || fail "30b: the second approve is refused not_pending (exit $r2): $(cat "$T"/s2.err)"
[ "$("${P[@]}" -c "select count(*) from public.subscription_events where request_id = '$SR'")" = "1" ] || fail "30b: one subscription event"
[ "$("${P[@]}" -c "select receipt_seq - $RS0 from private.platform_settings")" = "1" ] || fail "30b: one receipt number issued"
[ "$("${P[@]}" -c "select status from public.companies where id = '$SC'")" = "active" ] || fail "30b: the company is active"
# 30c. (T005 Task 10c) two approves of one renewal that uses a credit: the credit is spent once, the balance never goes below zero
"${P[@]}" -c "insert into public.company_credit_movements (company_id, request_id, currency, amount, reason) values ('$SC', '$SR', 'USD', 5, 'downgrade')" >/dev/null || fail "30c fixture"
"${P[@]}" -c "insert into storage.objects (bucket_id, name) values ('subscription-receipts', '$SC/r3.jpg')" >/dev/null || fail "30c fixture"
SR3=$("${P[@]}" -c "begin; $(claims "$SO") select (public.subscription_request_submit('$SC', $(sub_payload 3) || '{\"amount\": 7}'::jsonb)) ->> 'id'; commit;" | grep -E '^[0-9a-f-]{36}$')
[ -n "$SR3" ] || fail "30c: the renewal is submitted"
sub_two "$SA" "public.admin_subscription_request_approve('$SR3', null)" "public.admin_subscription_request_approve('$SR3', null)"
[ $r1 -eq 0 ] || fail "30c: the first approve commits: $(cat "$T"/s1.err)"
[ $r2 -ne 0 ] && grep -q "not_pending" "$T/s2.err" || fail "30c: the second approve is refused not_pending (exit $r2): $(cat "$T"/s2.err)"
[ "$("${P[@]}" -c "select count(*) from public.company_credit_movements where request_id = '$SR3'")" = "1" ] || fail "30c: one applied movement"
[ "$("${P[@]}" -c "select sum(amount)::numeric(20,2) from public.company_credit_movements where company_id = '$SC'")" = "0.00" ] || fail "30c: the credit is spent once (balance 0)"
# 30d. (Task 10c fix round 1, m5) an approve that spends a credit while the owner submits the next request: the submit waits for the
# company row and prices with the balance AFTER the approval (credit used 0), one pending request, no deadlock
"${P[@]}" -c "insert into public.company_credit_movements (company_id, request_id, currency, amount, reason) values ('$SC', '$SR3', 'USD', 5, 'downgrade')" >/dev/null || fail "30d fixture"
"${P[@]}" -c "insert into storage.objects (bucket_id, name) values ('subscription-receipts', '$SC/r4.jpg'), ('subscription-receipts', '$SC/r5.jpg')" >/dev/null || fail "30d fixture"
SR4=$("${P[@]}" -c "begin; $(claims "$SO") select (public.subscription_request_submit('$SC', $(sub_payload 4) || '{\"amount\": 7}'::jsonb)) ->> 'id'; commit;" | grep -E '^[0-9a-f-]{36}$')
[ -n "$SR4" ] || fail "30d: the renewal is submitted"
rm -f "$T"/s*.err "$T"/s*.out
"${P[@]}" -c "begin; $(claims "$SA") select (public.admin_subscription_request_approve('$SR4', null))::text; select pg_sleep(1); commit;" >"$T/s1.out" 2>"$T/s1.err" & p1=$!
sleep 0.3
"${P[@]}" -c "begin; $(claims "$SO") select (public.subscription_request_submit('$SC', $(sub_payload 5)))::text; commit;" >"$T/s2.out" 2>"$T/s2.err" & p2=$!
wait $p1; r1=$?; wait $p2; r2=$?
! grep -qi deadlock "$T"/s*.err || fail "30d: deadlock: $(cat "$T"/s*.err)"
[ $r1 -eq 0 ] || fail "30d: the approve commits: $(cat "$T"/s1.err)"
[ $r2 -eq 0 ] || fail "30d: the submit commits after the approve: $(cat "$T"/s2.err)"
[ "$("${P[@]}" -c "select (quote ->> 'credit_used')::numeric(20,2) from public.subscription_requests where company_id = '$SC' and status = 'pending'")" = "0.00" ] || fail "30d: the submit saw the credit already spent"
[ "$("${P[@]}" -c "select count(*) from public.subscription_requests where company_id = '$SC' and status = 'pending'")" = "1" ] || fail "30d: one pending request"
[ "$("${P[@]}" -c "select sum(amount)::numeric(20,2) from public.company_credit_movements where company_id = '$SC'")" = "0.00" ] || fail "30d: balance 0"
"${P[@]}" -c "drop table public.zz_sub" >/dev/null
echo "ok - 30: subscription requests from two sessions: two submits of one company (one pending, the other DUPLICATE pending_exists), two approves of one request (one approval, one event, one receipt number, the other not_pending), two approves of a renewal using a credit (spent once, balance 0), an approve spending a credit vs the next submit (the submit prices after it); no deadlock"

# ---------------------------------------------------------------- 31. (T007 Task 4, T7-A2) tax_kind_correct from two sessions
"${P[@]}" <<'SQL' >/dev/null || fail "31 fixture"
do $$
declare v_o uuid := gen_random_uuid(); r jsonb; v_c uuid; v_t uuid;
begin
  insert into auth.users (id, instance_id, aud, role, email, created_at, updated_at)
  values (v_o, '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'conc-tkc-owner@x.test', now(), now());
  perform set_config('request.jwt.claims', jsonb_build_object('sub', v_o, 'role', 'authenticated')::text, true);
  r := public.onboarding_create_company(jsonb_build_object('request_id', gen_random_uuid(), 'name', 'conc tkc', 'branch_name', 'main'));
  v_c := (r ->> 'company_id')::uuid;
  insert into public.taxes (company_id, name_ar, rate) values (v_c, 'معفاة قديمة', 0) returning id into v_t;
  drop table if exists public.zz_tkc;
  create table public.zz_tkc (company uuid, owner uuid, tax uuid);
  insert into public.zz_tkc values (v_c, v_o, v_t);
end $$;
SQL
read -r KC KO KT < <("${P[@]}" -F ' ' -c "select company, owner, tax from public.zz_tkc")
kclaims="select set_config('request.jwt.claims', '{\"sub\":\"$KO\",\"role\":\"authenticated\"}', true);"
rm -f "$T"/k*.err "$T"/k*.out
"${P[@]}" -c "begin; $kclaims select public.tax_kind_correct('$KC', '$KT', 'exempt', 'الأولى')::text; select pg_sleep(1); commit;" >"$T/k1.out" 2>"$T/k1.err" & p1=$!
sleep 0.3
"${P[@]}" -c "begin; $kclaims select public.tax_kind_correct('$KC', '$KT', 'zero', 'الثانية')::text; commit;" >"$T/k2.out" 2>"$T/k2.err" & p2=$!
wait $p1; r1=$?; wait $p2; r2=$?
! grep -qi deadlock "$T"/k*.err || fail "31: deadlock: $(cat "$T"/k*.err)"
[ $r1 -eq 0 ] || fail "31: the first correction commits: $(cat "$T"/k1.err)"
[ $r2 -ne 0 ] && grep -q "VALIDATION_FAILED" "$T/k2.err" && grep -q "already_corrected" "$T/k2.err" || fail "31: the second waits and is refused already_corrected (exit $r2): $(cat "$T"/k2.err)"
[ "$("${P[@]}" -c "select kind || ' ' || (kind_corrected_at is not null)::text from public.taxes where id = '$KT'")" = "exempt true" ] || fail "31: the tax keeps the first correction"
[ "$("${P[@]}" -c "select count(*) from audit.log where company_id = '$KC' and action = 'tax_kind_correct'")" = "1" ] || fail "31: one audit event"
"${P[@]}" -c "drop table public.zz_tkc" >/dev/null
echo "ok - 31: tax_kind_correct from two sessions at once: the row lock queues them, one correction (exempt), the other already_corrected; one audit event, no deadlock"

# ---------------------------------------------------------------- 32. (20270122000007) one request id from two sessions at once, for every create that takes one
"${P[@]}" <<'SQL' >/dev/null || fail "32 fixture"
do $$
declare v_o uuid := gen_random_uuid(); r jsonb; c uuid; m uuid; u uuid; e uuid; i uuid; iu uuid; g uuid; l uuid; v_q text;
begin
  insert into auth.users (id, instance_id, aud, role, email, created_at, updated_at)
  values (v_o, '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'conc-rq-owner@x.test', now(), now());
  insert into public.platform_admins (user_id) values (v_o);
  perform set_config('request.jwt.claims', jsonb_build_object('sub', v_o, 'role', 'authenticated', 'aal', 'aal2')::text, true);
  r := public.onboarding_create_company(jsonb_build_object('request_id', gen_random_uuid(), 'name', 'conc rq', 'branch_name', 'main'));
  c := (r ->> 'company_id')::uuid; m := (r ->> 'branch_id')::uuid;
  update public.companies set plan_code = (select code from public.plans order by code limit 1), max_branches = 50 where id = c;
  select id into u from public.units where company_id = c limit 1;
  select id into g from public.accounts where company_id = c and code = '52';
  i := (public.item_upsert(c, jsonb_build_object('code', 'RQ', 'name_ar', 'صنف', 'base_unit_id', u, 'units', jsonb_build_array(jsonb_build_object('unit_id', u, 'factor', 1)))) ->> 'id')::uuid;
  select id into iu from public.item_units where item_id = i;
  e := (public.employee_upsert(c, jsonb_build_object('full_name', 'موظف', 'branch_id', m, 'hired_on', '2020-01-01')) ->> 'id')::uuid;
  perform public.employee_salary_set(c, e, jsonb_build_object('effective_from', '2020-01-01', 'basic', 1000));
  perform public.payroll_run_create(c, date_trunc('month', now() at time zone 'Africa/Khartoum')::date, null);
  select id into l from public.payroll_lines where company_id = c;
  drop table if exists public.zz_rq;
  create table public.zz_rq (n serial, owner uuid, fn text, tbl text, call text);
  -- %R in a call: the request id
  insert into public.zz_rq (owner, fn, tbl, call)
  select v_o, x.fn, x.tbl, case when x.fn like 'admin_p%' then format('public.%I(%L::jsonb)', x.fn, x.p || '{"request_id": "%R"}')
                                when x.fn like 'employee_%_set' then format('public.%I(%L, %L, %L::jsonb)', x.fn, c, e, x.p || '{"request_id": "%R"}')
                                when x.fn = 'payroll_line_adjust' then format('public.%I(%L, %L, %L::jsonb)', x.fn, c, l, x.p || '{"request_id": "%R"}')
                                else format('public.%I(%L, %L::jsonb)', x.fn, c, x.p || '{"request_id": "%R"}') end
    from (values
      ('customer_upsert', 'public.customers', jsonb_build_object('name', 'ع')), ('supplier_upsert', 'public.suppliers', jsonb_build_object('name', 'م')),
      ('employee_upsert', 'public.employees', jsonb_build_object('full_name', 'و', 'branch_id', m, 'hired_on', '2026-01-01')),
      ('employee_salary_set', 'public.employee_salary', jsonb_build_object('effective_from', '2026-02-01', 'basic', 5)),
      ('employee_component_set', 'public.employee_components', jsonb_build_object('component_id', (select id from public.pay_components where company_id = c and code = 'HOUSING'), 'effective_from', '2026-02-01', 'rate', 5)),
      ('item_upsert', 'public.items', jsonb_build_object('code', 'RQ2', 'name_ar', 'ص', 'base_unit_id', u, 'units', jsonb_build_array(jsonb_build_object('unit_id', u, 'factor', 1)))),
      ('unit_upsert', 'public.units', jsonb_build_object('name_ar', 'ط')), ('stock_voucher_reason_upsert', 'public.stock_voucher_reasons', jsonb_build_object('direction', 'issue', 'name_ar', 'س')),
      ('item_category_upsert', 'public.item_categories', jsonb_build_object('name_ar', 'ف')), ('price_list_upsert', 'public.price_lists', jsonb_build_object('name_ar', 'ق')),
      ('account_upsert', 'public.accounts', jsonb_build_object('code', '528', 'name_ar', 'ح', 'type', 'expense', 'parent_id', g)),
      ('cash_account_upsert', 'public.cash_accounts', jsonb_build_object('kind', 'cash', 'name', 'خ', 'branch_id', m)), ('tax_upsert', 'public.taxes', jsonb_build_object('name_ar', 'ض', 'rate', 5)),
      ('branch_upsert', 'public.branches', jsonb_build_object('code', 'RQ', 'name_ar', 'ب')), ('warehouse_upsert', 'public.warehouses', jsonb_build_object('code', 'RQW', 'name_ar', 'خ', 'branch_id', m)),
      ('department_upsert', 'public.departments', jsonb_build_object('name_ar', 'د')), ('leave_type_upsert', 'public.leave_types', jsonb_build_object('name_ar', 'ج')),
      ('payroll_line_adjust', 'public.payroll_adjustments', jsonb_build_object('kind', 'bonus', 'amount', 5, 'reason', 'عيد')),
      ('admin_plan_upsert', 'public.plans', jsonb_build_object('code', 'conc_rq', 'name', 'خ', 'max_branches', 1, 'price_monthly', 1)),
      ('admin_payment_method_upsert', 'private.payment_methods', jsonb_build_object('name_ar', 'ط'))) x(fn, tbl, p);
  insert into public.zz_rq (owner, fn, tbl, call) values (v_o, 'barcode_generate_v2', 'public.item_barcodes', format('public.barcode_generate_v2(%L, %L, ''%%R'')', c, iu)),
    (v_o, 'admin_subscription_extend_v2', 'public.subscription_events', format('public.admin_subscription_extend_v2(%L, ''{"months": 1, "request_id": "%%R"}''::jsonb)', c));
end $$;
SQL
RQN=$("${P[@]}" -c "select count(*) from public.zz_rq")
[ "$RQN" = "22" ] || fail "32: expected 22 functions, got $RQN"
for k in $(seq 1 "$RQN"); do
  RO=$("${P[@]}" -c "select owner from public.zz_rq where n = $k"); RF=$("${P[@]}" -c "select fn from public.zz_rq where n = $k")
  RT=$("${P[@]}" -c "select tbl from public.zz_rq where n = $k"); RC=$("${P[@]}" -c "select replace(call, '%R', gen_random_uuid()::text) from public.zz_rq where n = $k")
  rclaims="select set_config('request.jwt.claims', '{\"sub\":\"$RO\",\"role\":\"authenticated\",\"aal\":\"aal2\"}', true);"
  before=$("${P[@]}" -c "select count(*) from $RT")
  rm -f "$T"/q*.err "$T"/q*.out
  "${P[@]}" -c "begin; $rclaims select 'A ' || ($RC)::text; select pg_sleep(0.5); commit;" >"$T/q1.out" 2>"$T/q1.err" & p1=$!
  sleep 0.2
  "${P[@]}" -c "begin; $rclaims select 'A ' || ($RC)::text; commit;" >"$T/q2.out" 2>"$T/q2.err" & p2=$!
  wait $p1; r1=$?; wait $p2; r2=$?
  [ $r1 -eq 0 ] && [ $r2 -eq 0 ] || fail "32: $RF: both sessions are answered: $(cat "$T"/q*.err)"
  [ "$("${P[@]}" -c "select count(*) - $before from $RT")" = "1" ] || fail "32: $RF: two presses at once must make one record"
  if [ "$RF" = "barcode_generate_v2" ]; then [ "$(grep '^A ' "$T/q1.out")" = "$(grep '^A ' "$T/q2.out")" ] || fail "32: $RF: the second gets the first's barcode"
  else ! grep -q replayed "$T/q1.out" && grep -q '"replayed": true' "$T/q2.out" || fail "32: $RF: the second is the first's replay: $(cat "$T"/q*.out)"; fi
done
"${P[@]}" -c "drop table public.zz_rq" >/dev/null
echo "ok - 32: one request id from two sessions at once, for each of the $RQN creates that take one: the second waits, one record, the second answer is the first's replay"

# ---------------------------------------------------------------- 33. (20270122000007, 20270122000008) what a session saw is compared AFTER the lock it waited for
#   (a) two colleagues save one draft at once, both on the version they opened, for each of the four draft saves: the second waits for the row, then
#       is refused expected_updated_at/changed with the first one's version, and the first one's content stays. Shown red by comparing the row as it was
#       read before the lock (the sale) or by reading it without `for update` (the other three);
#   (b) two extensions at once, two request ids, both on the end the page showed: one month is added, the second is refused expected_ends_at/changed.
#       Shown red by removing `for no key update`.
"${P[@]}" <<'SQL' >/dev/null || fail "33 fixture"
do $$
declare v_o uuid := gen_random_uuid(); v_p uuid := gen_random_uuid(); r jsonb; c uuid; m uuid; u uuid; i uuid; iu uuid; wh uuid; sup uuid; box uuid; acc uuid[]; x record; v_d jsonb;
begin
  insert into auth.users (id, instance_id, aud, role, email, created_at, updated_at)
  select t.uid, '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', t.mail, now(), now() from (values (v_o, 'conc-ver-owner@x.test'), (v_p, 'conc-ver-colleague@x.test')) t(uid, mail);
  insert into public.platform_admins (user_id) values (v_o);
  perform set_config('request.jwt.claims', jsonb_build_object('sub', v_o, 'role', 'authenticated', 'aal', 'aal2')::text, true);
  r := public.onboarding_create_company(jsonb_build_object('request_id', gen_random_uuid(), 'name', 'conc ver', 'branch_name', 'main'));
  c := (r ->> 'company_id')::uuid; m := (r ->> 'branch_id')::uuid;
  update public.companies set plan_code = (select code from public.plans order by code limit 1) where id = c;
  insert into public.company_members (company_id, user_id, role, status, all_branches) values (c, v_p, 'owner', 'active', true);
  select id into u from public.units where company_id = c limit 1;
  i := (public.item_upsert(c, jsonb_build_object('code', 'VER', 'name_ar', 'صنف', 'base_unit_id', u, 'units', jsonb_build_array(jsonb_build_object('unit_id', u, 'factor', 1)))) ->> 'id')::uuid;
  select id into iu from public.item_units where item_id = i;
  -- a warehouse of a branch: `limit 1` alone could take the company's transit one, which no document may name
  select w.id into wh from public.warehouses w where w.company_id = c and w.branch_id = m and w.kind = 'normal' order by w.is_default_sales desc, w.code limit 1;
  select id into box from public.cash_accounts where company_id = c limit 1;
  sup := (public.supplier_upsert(c, '{"name": "م"}') ->> 'id')::uuid;
  acc := array(select a.id from public.accounts a where a.company_id = c and a.type = 'expense' and not a.is_group and a.system_key is null and not a.is_cost_sensitive and not a.is_control order by a.code limit 2);
  drop table if exists public.zz_ver;
  create table public.zz_ver (n serial, c uuid, owner uuid, colleague uuid, fn text, tbl text, txt text, id uuid, ver text, p jsonb);
  for x in select * from (values
    ('sales_invoice_save_draft', 'public.sales_invoices', 'notes', jsonb_build_object('warehouse_id', wh, 'lines', jsonb_build_array(jsonb_build_object('item_id', i, 'item_unit_id', iu, 'qty', '1', 'unit_price', '5')))),
    ('purchase_invoice_save_draft', 'public.purchase_invoices', 'notes', jsonb_build_object('warehouse_id', wh, 'supplier_id', sup, 'lines', jsonb_build_array(jsonb_build_object('item_id', i, 'unit_id', u, 'qty', '1', 'unit_cost', '5')))),
    ('voucher_save_draft', 'public.vouchers', 'notes', jsonb_build_object('type', 'payment', 'cash_account_id', box, 'counter_account_id', acc[1], 'amount', 5)),
    ('journal_save_draft', 'public.journal_entries', 'description', jsonb_build_object('branch_id', m, 'entry_date', to_char(now() at time zone 'Africa/Khartoum', 'YYYY-MM-DD'), 'lines', jsonb_build_array(jsonb_build_object('account_id', acc[1], 'debit', 5), jsonb_build_object('account_id', acc[2], 'credit', 5))))) t(fn, tbl, txt, p)
  loop
    execute format('select public.%I(%L, %L::jsonb)', x.fn, c, x.p) into v_d;
    insert into public.zz_ver (c, owner, colleague, fn, tbl, txt, id, ver, p) values (c, v_o, v_p, x.fn, x.tbl, x.txt, (v_d ->> 'id')::uuid, v_d ->> 'updated_at', x.p);
  end loop;
end $$;
SQL
[ "$("${P[@]}" -c "select count(*) from public.zz_ver where ver is not null")" = "4" ] || fail "33: four drafts with a version"
VO=$("${P[@]}" -c "select owner from public.zz_ver limit 1"); VP=$("${P[@]}" -c "select colleague from public.zz_ver limit 1"); VC=$("${P[@]}" -c "select c from public.zz_ver limit 1")
vclaims() { echo "select set_config('request.jwt.claims', '{\"sub\":\"$1\",\"role\":\"authenticated\",\"aal\":\"aal2\"}', true);"; }
for k in 1 2 3 4; do
  VF=$("${P[@]}" -c "select fn from public.zz_ver where n = $k")
  vcall() { "${P[@]}" -c "select format('public.%I(%L, %L::jsonb)', fn, c, p || jsonb_build_object('id', id, txt, '$1', 'expected_updated_at', ver)) from public.zz_ver where n = $k"; }
  C1=$(vcall first); C2=$(vcall second); rm -f "$T"/v*.err "$T"/v*.out
  "${P[@]}" -c "begin; $(vclaims "$VP") select $C1; select pg_sleep(1); commit;" >"$T/v1.out" 2>"$T/v1.err" & p1=$!
  sleep 0.4
  "${P[@]}" -v VERBOSITY=verbose -c "begin; $(vclaims "$VO") select $C2; commit;" >"$T/v2.out" 2>"$T/v2.err" & p2=$!
  wait $p1; r1=$?; wait $p2; r2=$?
  [ $r1 -eq 0 ] || fail "33a: $VF: the first saves: $(cat "$T"/v1.err)"
  [ $r2 -ne 0 ] && grep -q '"expected_updated_at"' "$T/v2.err" && grep -q '"changed"' "$T/v2.err" || fail "33a: $VF: the second waited for the row and is refused with its version (exit $r2): $(cat "$T"/v2.err)"
  [ "$("${P[@]}" -c "select t.txt from (select $("${P[@]}" -c "select txt from public.zz_ver where n = $k") as txt from $("${P[@]}" -c "select tbl from public.zz_ver where n = $k") where id = (select id from public.zz_ver where n = $k)) t")" = "first" ] || fail "33a: $VF: the first one's content stays"
done
VEXT="public.admin_subscription_extend_v2('$VC', jsonb_build_object('months', 1, 'request_id', gen_random_uuid(), 'expected_ends_at', (select to_jsonb(subscription_ends_at) from public.zz_end)))"
"${P[@]}" -c "drop table if exists public.zz_end; create table public.zz_end as select subscription_ends_at from public.companies where id = '$VC'" >/dev/null
"${P[@]}" -c "begin; $(vclaims "$VO") select $VEXT; select pg_sleep(1); commit;" >"$T/v1.out" 2>"$T/v1.err" & p1=$!
sleep 0.4
"${P[@]}" -v VERBOSITY=verbose -c "begin; $(vclaims "$VO") select $VEXT; commit;" >"$T/v2.out" 2>"$T/v2.err" & p2=$!
wait $p1; r1=$?; wait $p2; r2=$?
[ $r1 -eq 0 ] || fail "33b: the first extends: $(cat "$T"/v1.err)"
[ $r2 -ne 0 ] && grep -q '"expected_ends_at"' "$T/v2.err" && grep -q '"changed"' "$T/v2.err" || fail "33b: the second waited and is refused with the end now (exit $r2): $(cat "$T"/v2.err)"
[ "$("${P[@]}" -c "select count(*) from public.subscription_events where company_id = '$VC' and event = 'extended'")" = "1" ] || fail "33b: one extension"
"${P[@]}" -c "drop table public.zz_ver, public.zz_end" >/dev/null
echo "ok - 33: the version a session saw is compared after the lock it waited for: the four draft saves (the first one's content stays) and the extension (one month)"

# ---------------------------------------------------------------- 34. (20270122000009) two payers of one cash box
#   Shown red by removing pg_advisory_xact_lock (34a: both are posted without a question, the box at -60).
"${P[@]}" <<'SQL' >/dev/null || fail "34 fixture"
do $$
declare v_o uuid := gen_random_uuid(); r jsonb; c uuid; m uuid; b2 uuid; x1 public.cash_accounts%rowtype; x2 public.cash_accounts%rowtype; ex uuid; cap uuid; i int; t uuid; mb uuid;
begin
  insert into auth.users (id, instance_id, aud, role, email, created_at, updated_at)
  values (v_o, '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'conc-cash-owner@x.test', now(), now());
  perform set_config('request.jwt.claims', jsonb_build_object('sub', v_o, 'role', 'authenticated')::text, true);
  r := public.onboarding_create_company(jsonb_build_object('request_id', gen_random_uuid(), 'name', 'conc cash', 'branch_name', 'main'));
  c := (r ->> 'company_id')::uuid; m := (r ->> 'branch_id')::uuid;
  b2 := (public.branch_upsert(c, '{"code":"B2","name_ar":"b2"}') ->> 'id')::uuid;
  select * into x1 from public.cash_accounts where company_id = c and branch_id = m and kind = 'cash' and currency = 'SDG';
  select * into x2 from public.cash_accounts where company_id = c and branch_id = b2 and kind = 'cash' and currency = 'SDG';
  select id into ex from public.accounts where company_id = c and code = '5222';
  select id into cap from public.accounts where company_id = c and code = '3111';
  insert into public.pos_terminals (company_id, branch_id, code, name, status, approved_at) values (c, m, 'CC1', 'c', 'active', now() - interval '1 day') returning id into t;
  select id into mb from public.company_members where company_id = c and user_id = v_o;
  drop table if exists public.zz_cash;
  create table public.zz_cash (c uuid, o uuid, m uuid, b2 uuid, box1 uuid, acc1 uuid, box2 uuid, acc2 uuid, ex uuid, cap uuid, t uuid, mb uuid);
  insert into public.zz_cash values (c, v_o, m, b2, x1.id, x1.account_id, x2.id, x2.account_id, ex, cap, t, mb);
end $$;
-- a draft expense of the box of B2, or a draft entry headed on MAIN that credits it
create or replace function public.zz_cash_draft(p_kind text, p_amount numeric) returns uuid language plpgsql as $$
declare z public.zz_cash; v jsonb;
begin
  select * into z from public.zz_cash;
  perform set_config('request.jwt.claims', jsonb_build_object('sub', z.o, 'role', 'authenticated')::text, true);
  if p_kind = 'voucher1' then
    v := public.voucher_save_draft(z.c, jsonb_build_object('type', 'expense', 'cash_account_id', z.box1, 'amount', p_amount, 'category_account_id', z.ex));
  elsif p_kind = 'voucher2' then
    v := public.voucher_save_draft(z.c, jsonb_build_object('type', 'expense', 'cash_account_id', z.box2, 'amount', p_amount, 'category_account_id', z.ex));
  elsif p_kind = 'entry2' then
    v := public.journal_save_draft(z.c, jsonb_build_object('branch_id', z.m, 'entry_date', to_char(now() at time zone 'Africa/Khartoum', 'YYYY-MM-DD'), 'lines', jsonb_build_array(
      jsonb_build_object('account_id', z.ex, 'debit', p_amount), jsonb_build_object('account_id', z.acc2, 'branch_id', z.b2, 'credit', p_amount))));
  else   -- both12, both21: over the two boxes, headed on the branch of the first
    v := public.journal_save_draft(z.c, jsonb_build_object('branch_id', case p_kind when 'both12' then z.m else z.b2 end, 'entry_date', to_char(now() at time zone 'Africa/Khartoum', 'YYYY-MM-DD'), 'lines', jsonb_build_array(
      jsonb_build_object('account_id', case p_kind when 'both12' then z.acc1 else z.acc2 end, 'branch_id', case p_kind when 'both12' then z.m else z.b2 end, 'credit', p_amount),
      jsonb_build_object('account_id', case p_kind when 'both12' then z.acc2 else z.acc1 end, 'branch_id', case p_kind when 'both12' then z.b2 else z.m end, 'credit', p_amount),
      jsonb_build_object('account_id', z.ex, 'debit', 2 * p_amount))));
  end if;
  return (v ->> 'id')::uuid;
end $$;
-- the box brought to an amount
create or replace function public.zz_cash_set(p_n int, p_to numeric) returns void language plpgsql as $$
declare z public.zz_cash; a uuid; b uuid; d numeric;
begin
  select * into z from public.zz_cash;
  a := case p_n when 1 then z.acc1 else z.acc2 end; b := case p_n when 1 then z.m else z.b2 end;
  select p_to - coalesce(sum(debit - credit), 0) into d from public.journal_lines where company_id = z.c and account_id = a;
  if d = 0 then return; end if;
  perform set_config('request.jwt.claims', jsonb_build_object('sub', z.o, 'role', 'authenticated')::text, true);
  perform private.post_journal(z.c, b, (now() at time zone 'Africa/Khartoum')::date, 'fixture', gen_random_uuid(), 'x', jsonb_build_array(
    jsonb_build_object('account_id', a, case when d > 0 then 'debit' else 'credit' end, abs(d)), jsonb_build_object('account_id', z.cap, case when d > 0 then 'credit' else 'debit' end, abs(d))));
end $$;
SQL
CC=$("${P[@]}" -c "select c from public.zz_cash"); CO=$("${P[@]}" -c "select o from public.zz_cash"); CB1=$("${P[@]}" -c "select box1 from public.zz_cash"); CB2=$("${P[@]}" -c "select box2 from public.zz_cash")
CCL="select set_config('request.jwt.claims', '{\"sub\":\"$CO\",\"role\":\"authenticated\"}', true);"
cash_bal() { "${P[@]}" -c "select coalesce(sum(l.debit - l.credit), 0)::numeric(20,2) from public.journal_lines l join public.cash_accounts x on x.company_id = l.company_id and x.account_id = l.account_id where x.id = '$1'"; }
cash_pay() { # kind, draft id, [options] -> the checked call
  case "$1" in voucher*) echo "public.cash_checked_post('$CC', 'voucher_post', jsonb_build_object('voucher_id', '$2'), '${3:-{\}}'::jsonb)";; *) echo "public.cash_checked_post('$CC', 'journal_post', jsonb_build_object('entry_id', '$2'), '${3:-{\}}'::jsonb)";; esac
}
two_cash() { # statement 1 (held 1 s after it), statement 2
  rm -f "$T"/c*.err "$T"/c*.out
  "${P[@]}" -c "begin; $CCL select $1::text; select pg_sleep(1); commit;" >"$T/c1.out" 2>"$T/c1.err" & p1=$!
  sleep 0.4
  "${P[@]}" -v VERBOSITY=verbose -c "begin; $CCL select $2::text; commit;" >"$T/c2.out" 2>"$T/c2.err" & p2=$!
  wait $p1; r1=$?; wait $p2; r2=$?
}
# 34a, 34b. the expense is numbered in B2's sequence and the entry in MAIN's: only the account's lock is common
for order in "voucher2 entry2" "entry2 voucher2"; do
  read -r K1 K2 <<<"$order"
  "${P[@]}" -c "select public.zz_cash_set(2, 100)" >/dev/null || fail "34a: fund"
  D1=$("${P[@]}" -c "select public.zz_cash_draft('$K1', 80)"); D2=$("${P[@]}" -c "select public.zz_cash_draft('$K2', 80)")
  # 34b: the second says yes to a figure of a moment before (20 left, had the first not come)
  opt="{}"; [ "$K1" = "entry2" ] && opt="{\"confirm_negative_cash\": true, \"accounts\": [{\"cash_account_id\": \"$CB2\", \"balance_after\": 20}]}"
  two_cash "$(cash_pay "$K1" "$D1")" "$(cash_pay "$K2" "$D2" "$opt")"
  [ $r1 -eq 0 ] || fail "34a: $K1 first: posts: $(cat "$T"/c1.err)"
  [ $r2 -ne 0 ] && grep -q '"balance_negative"' "$T/c2.err" && grep -Eq '"balance_before": 20(\.0+)?[,}]' "$T/c2.err" || fail "34a: $K1 first: the second waited and is refused with what the first left (exit $r2): $(cat "$T"/c2.err "$T"/c2.out)"
  [ "$(cash_bal "$CB2")" = "20.00" ] || fail "34a: $K1 first: one payment: $(cash_bal "$CB2")"
  "${P[@]}" -c "begin; $CCL select $(cash_pay "$K2" "$D2" "{\"confirm_negative_cash\": true, \"accounts\": [{\"cash_account_id\": \"$CB2\", \"balance_after\": -60}]}")::text; commit;" >/dev/null || fail "34b: the new figure confirmed: posts"
  [ "$(cash_bal "$CB2")" = "-60.00" ] || fail "34b: posted once: $(cash_bal "$CB2")"
done
# 34c. two boxes, opposite lines, two branches' sequences
"${P[@]}" -c "select public.zz_cash_set(1, 1000), public.zz_cash_set(2, 1000)" >/dev/null || fail "34c: fund"
rm -f "$T"/m*.err; pids=()
for k in 1 2 3 4; do for K in both12 both21; do
  D=$("${P[@]}" -c "select public.zz_cash_draft('$K', 10)")
  "${P[@]}" -c "begin; $CCL select $(cash_pay "$K" "$D")::text; select pg_sleep(0.1); commit;" >/dev/null 2>"$T/m$k$K.err" & pids+=($!)
done; done
for p in "${pids[@]}"; do wait "$p" || fail "34c: every entry posts, no deadlock: $(cat "$T"/m*.err)"; done
[ "$(cash_bal "$CB1") $(cash_bal "$CB2")" = "920.00 920.00" ] || fail "34c: eight entries of 10 from each box: $(cash_bal "$CB1") $(cash_bal "$CB2")"
# 34d. the till: money taken out of the drawer while offline, uploaded beside a checked payment of the same box
read -r CT CM CEX < <("${P[@]}" -F ' ' -c "select t, mb, ex from public.zz_cash")
CSH=$(cat /proc/sys/kernel/random/uuid)
"${P[@]}" -c "begin; $CCL select public.pos_sync('$CC', '$CT', jsonb_build_object('docs', jsonb_build_array(jsonb_build_object('kind','shift','seq',1,'payload',
  jsonb_build_object('client_uuid','$CSH','cashier_member_id','$CM','opened_at',now(),'opening_cash',0)))))::text; commit;" >"$T/c0.out" || fail "34d: shift"
grep -q '"status": "posted"' "$T/c0.out" || fail "34d: the shift opens: $(cat "$T/c0.out")"
for n in 1 2; do
  "${P[@]}" -c "select public.zz_cash_set(1, 100)" >/dev/null || fail "34d: fund"
  MVC=$(cat /proc/sys/kernel/random/uuid)
  UP="public.pos_sync('$CC', '$CT', jsonb_build_object('docs', jsonb_build_array(jsonb_build_object('kind','cash_movement','seq',$((n+1)),'payload',
    jsonb_build_object('client_uuid','$MVC','shift_client_uuid','$CSH','kind','out','amount',70,'counter_account_id','$CEX','reason','x','created_at',now())))))"
  D=$("${P[@]}" -c "select public.zz_cash_draft('voucher1', 60)")
  if [ $n = 1 ]; then
    two_cash "$UP" "$(cash_pay voucher1 "$D")"
    [ $r1 -eq 0 ] && grep -q '"status": "posted"' "$T/c1.out" || fail "34d: the upload posts: $(cat "$T"/c1.*)"
    [ $r2 -ne 0 ] && grep -Eq '"balance_before": 30(\.0+)?[,}]' "$T/c2.err" || fail "34d: the payment waited for the upload and sees it (exit $r2): $(cat "$T"/c2.*)"
    [ "$(cash_bal "$CB1")" = "30.00" ] || fail "34d: $(cash_bal "$CB1")"
  else
    two_cash "$(cash_pay voucher1 "$D")" "$UP"
    [ $r1 -eq 0 ] && [ $r2 -eq 0 ] && grep -q '"status": "posted"' "$T/c2.out" || fail "34d: the payment, then the upload: both post, the upload is never refused: $(cat "$T"/c*.err "$T"/c2.out)"
    [ "$(cash_bal "$CB1")" = "-30.00" ] || fail "34d: $(cash_bal "$CB1")"
  fi
done
# 35. (T009, 20270123000023) a document takes five attachments at most: with four, two more added at once are five and a refusal, never six; the same file sent
#     twice at once is one row. Without the lock on the document's row both sessions count four.
AQ=$("${P[@]}" -c "insert into public.sales_quotes (company_id, branch_id, number, customer_id, quote_date, currency, status, subtotal, discount_total, tax_total, total, created_by)
  select z.c, z.m, 'ZZ-35', (select id from public.customers where company_id = z.c and is_cash_customer), current_date, 'SDG', 'draft', 0, 0, 0, 0, z.o from public.zz_cash z returning id" | head -1)
[ -n "$AQ" ] || fail "35: the quote"
att_path() { echo "$CC/sales_quote/$AQ/$(cat /proc/sys/kernel/random/uuid).webp"; }
att_put() { "${P[@]}" -c "insert into storage.objects (bucket_id, name, metadata) values ('document-attachments', '$1', '{\"mimetype\": \"image/webp\", \"size\": 10}')" >/dev/null || fail "35: a file"; }
att_add() { echo "public.document_attachment_add('$CC', 'sales_quote', '$AQ', '$1', 'x.webp')"; }
att_live() { "${P[@]}" -c "select count(*) from public.document_attachments where document_id = '$AQ' and removed_at is null"; }
AP=$(att_path); att_put "$AP"
two_cash "$(att_add "$AP")" "$(att_add "$AP")"
[ $r1 -eq 0 ] && [ $r2 -eq 0 ] && grep -q '"replayed": true' "$T/c2.out" && [ "$(att_live)" = "1" ] || fail "35: one file twice at once is one row: $(att_live) $(cat "$T"/c*.err)"
for n in 2 3 4; do AP=$(att_path); att_put "$AP"; "${P[@]}" -c "begin; $CCL select $(att_add "$AP")::text; commit;" >/dev/null || fail "35: attachment $n"; done
A1=$(att_path); A2=$(att_path); att_put "$A1"; att_put "$A2"
two_cash "$(att_add "$A1")" "$(att_add "$A2")"
[ $r1 -eq 0 ] && [ $r2 -ne 0 ] && grep -q '"too_many"' "$T/c2.err" && [ "$(att_live)" = "5" ] || fail "35: five and a refusal: $(att_live) (exit $r1, $r2) $(cat "$T"/c*.err)"
echo "ok - 35: two attachments added at once to a document of four: the second waits and is refused, five in all; one file sent twice at once is one row"
# 36. (T010, 20270124000002) one invitation accepted from two sessions at once (two tabs, a double press): one joins, the other is refused NOT_FOUND
#     once it has the row; one member, the link recorded as accepted once, no deadlock. And an acceptance beside a new link, in both orders: the
#     acceptance first and the new link is refused (not_invited), or the new link first and the old one accepts nothing.
IU=$(cat /proc/sys/kernel/random/uuid)
"${P[@]}" -c "insert into auth.users (id, instance_id, aud, role, email, email_confirmed_at, created_at, updated_at) values ('$IU', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'zz36@x.test', now(), now(), now())" >/dev/null || fail "36: the account"
# a session that a code of the mailbox opened, the account's only one, and a password set in it: joining asks for them
IS=$(cat /proc/sys/kernel/random/uuid)
"${P[@]}" -c "insert into auth.sessions (id, user_id, created_at, updated_at) values ('$IS', '$IU', now(), now()); update auth.users set encrypted_password = '\$2a\$10\$new' where id = '$IU'" >/dev/null || fail "36: the session"
ICL="set local \"request.jwt.claims\" = '{\"sub\":\"$IU\",\"role\":\"authenticated\",\"session_id\":\"$IS\",\"amr\":[{\"method\":\"otp\",\"timestamp\":$(( $(date +%s) + 600 ))}]}';"
inv_two() { # <claims 1> <sql 1> <claims 2> <sql 2>: the first holds its locks for a second
  "${P[@]}" -c "begin; $1 select $2::text; select pg_sleep(1); commit;" >"$T/i1.out" 2>"$T/i1.err" & local p1=$!
  sleep 0.3
  "${P[@]}" -c "begin; $3 select $4::text; commit;" >"$T/i2.out" 2>"$T/i2.err"; i2=$?
  wait $p1; i1=$?
}
inv_new() { "${P[@]}" -c "begin; delete from private.rate_hits where key = 'c:$CC:invite'; delete from public.company_members where company_id = '$CC' and (user_id = '$IU' or invited_email = 'zz36@x.test'); $CCL select (public.member_invite('$CC', 'zz36@x.test', 'accountant', null))::text; commit;" | grep invite_token; }
inv_get() { sed -E "s/.*\"$2\": \"([^\"]+)\".*/\1/" <<<"$1"; }
IR=$(inv_new); IT=$(inv_get "$IR" invite_token); IM=$(inv_get "$IR" member_id); [ ${#IT} -eq 43 ] || fail "36: the invitation"
inv_two "$ICL" "public.member_accept_invite('$IT')" "$ICL" "public.member_accept_invite('$IT')"
[ $i1 -eq 0 ] && [ $i2 -ne 0 ] && grep -q 'NOT_FOUND' "$T/i2.err" || fail "36: one joins (exit $i1, $i2): $(cat "$T"/i*.err)"
[ "$("${P[@]}" -c "select (select count(*) from public.company_members where company_id = '$CC' and user_id = '$IU') || ' ' || (select string_agg(result, ',') from private.member_invite_tokens where member_id = '$IM')")" = "1 accepted" ] || fail "36: one member, one accepted link"
IR=$(inv_new); IT=$(inv_get "$IR" invite_token); IM=$(inv_get "$IR" member_id)
inv_two "$ICL" "public.member_accept_invite('$IT')" "$CCL" "public.member_invite_reissue('$CC', '$IM')"
[ $i1 -eq 0 ] && [ $i2 -ne 0 ] && grep -q 'not_invited' "$T/i2.err" || fail "36: accepted, then a new link (exit $i1, $i2): $(cat "$T"/i*.err)"
IR=$(inv_new); IT=$(inv_get "$IR" invite_token); IM=$(inv_get "$IR" member_id)
inv_two "$CCL" "public.member_invite_reissue('$CC', '$IM')" "$ICL" "public.member_accept_invite('$IT')"
[ $i1 -eq 0 ] && [ $i2 -ne 0 ] && grep -q 'NOT_FOUND' "$T/i2.err" || fail "36: a new link, then the old one (exit $i1, $i2): $(cat "$T"/i*.err)"
[ "$("${P[@]}" -c "select string_agg(result, ',' order by result) from private.member_invite_tokens where member_id = '$IM'")" = "open,replaced" ] || fail "36: the old link replaced, the new one open"
# the way without a link (20270124000006)
IR=$(inv_new); IT=$(inv_get "$IR" invite_token); IM=$(inv_get "$IR" member_id)
inv_two "$ICL" "public.member_accept_invitation('$IM')" "$ICL" "public.member_accept_invitation('$IM')"
[ $i1 -eq 0 ] && [ $i2 -ne 0 ] && grep -q 'NOT_FOUND' "$T/i2.err" || fail "36: by the id twice (exit $i1, $i2): $(cat "$T"/i*.err)"
IR=$(inv_new); IT=$(inv_get "$IR" invite_token); IM=$(inv_get "$IR" member_id)
inv_two "$ICL" "public.member_accept_invite('$IT')" "$ICL" "public.member_accept_invitation('$IM')"
[ $i1 -eq 0 ] && [ $i2 -ne 0 ] && grep -q 'NOT_FOUND' "$T/i2.err" || fail "36: by the link, then by the id (exit $i1, $i2): $(cat "$T"/i*.err)"
[ "$("${P[@]}" -c "select (select count(*) from public.company_members where company_id = '$CC' and user_id = '$IU') || ' ' || (select string_agg(result, ',') from private.member_invite_tokens where member_id = '$IM')")" = "1 accepted" ] || fail "36: by the link and the id: one member"
IR=$(inv_new); IM=$(inv_get "$IR" member_id)
inv_two "$CCL" "public.member_invite_cancel('$CC', '$IM')" "$ICL" "public.member_accept_invitation('$IM')"
[ $i1 -eq 0 ] && [ $i2 -ne 0 ] && grep -q 'NOT_FOUND' "$T/i2.err" || fail "36: cancelled, then by the id (exit $i1, $i2): $(cat "$T"/i*.err)"
IR=$(inv_new); IM=$(inv_get "$IR" member_id)
inv_two "$ICL" "public.member_accept_invitation('$IM')" "$CCL" "public.member_invite_reissue('$CC', '$IM')"
[ $i1 -eq 0 ] && [ $i2 -ne 0 ] && grep -q 'not_invited' "$T/i2.err" || fail "36: by the id, then a new link (exit $i1, $i2): $(cat "$T"/i*.err)"
# a former holder's sign-in that is under way while the invited person joins: the join waits for it and is refused
inv_raw() { # <plain sql held for a second> <sql of the join>
  "${P[@]}" -c "begin; $1; select pg_sleep(1); commit;" >"$T/i1.out" 2>"$T/i1.err" & local p1=$!
  sleep 0.3
  "${P[@]}" -c "begin; $ICL select $2::text; commit;" >"$T/i2.out" 2>"$T/i2.err"; i2=$?
  wait $p1; i1=$?
}
IR=$(inv_new); IM=$(inv_get "$IR" member_id); ID=$(cat /proc/sys/kernel/random/uuid)
inv_raw "insert into auth.sessions (id, user_id, created_at, updated_at) values ('$ID', '$IU', now(), now())" "public.member_accept_invitation('$IM')"
[ $i1 -eq 0 ] && [ $i2 -ne 0 ] && grep -q '"others"' "$T/i2.err" || fail "36: a sign-in under way, then the join (exit $i1, $i2): $(cat "$T"/i*.err)"
"${P[@]}" -c "delete from auth.sessions where id = '$ID'" >/dev/null
# one link mailed from two presses at once: one of them sends
IX=$("${P[@]}" -c "select invite_expires_at from public.company_members where id = '$IM'")
inv_two "$CCL" "public.member_invite_mail_mark('$CC', '$IM', '$IX')" "$CCL" "public.member_invite_mail_mark('$CC', '$IM', '$IX')"
[ $i1 -eq 0 ] && [ $i2 -eq 0 ] && [ "$(cat "$T/i1.out" "$T/i2.out" | grep -c '"send": true')" = "1" ] || fail "36: one e-mail of a link: $(cat "$T"/i*.out "$T"/i*.err)"
echo "ok - 36: a sign-in under way is waited for and the join refused; two presses send one e-mail of a link"
# second steps enrolled at the same moment (Supabase Auth counts them before its transaction): the trigger mz_factor_name_limit counts them one after the other
for n in $(seq 1 24); do
  "${P[@]}" -c "begin; insert into auth.mfa_factors (id, user_id, friendly_name, factor_type, status, created_at, updated_at) values (gen_random_uuid(), '$IU', 'zz$n', 'totp', 'unverified', now(), now()); select pg_sleep(0.05); commit;" >/dev/null 2>"$T/f$n.err" &
  fp[n]=$!
done
for n in $(seq 1 24); do wait "${fp[n]}" || grep -q 'TOO_MANY_FACTORS' "$T/f$n.err" || fail "36: a second step: $(cat "$T/f$n.err")"; done
[ "$("${P[@]}" -c "select count(*) from auth.mfa_factors where user_id = '$IU'")" = "10" ] || fail "36: twenty-four second steps at once: ten stay"
"${P[@]}" -c "delete from auth.mfa_factors where user_id = '$IU'" >/dev/null
echo "ok - 36: twenty-four second steps enrolled at once: ten are stored, the others refused"
echo "ok - 36: one invitation accepted twice at once: one member; by the link beside the id, a cancellation or a new link beside the id: one of the two holds; an acceptance beside a new link, both orders: one of the two holds, no deadlock"
"${P[@]}" -c "drop function public.zz_cash_draft(text, numeric); drop function public.zz_cash_set(int, numeric); drop table public.zz_cash" >/dev/null
echo "ok - 34: two payers of one box at once, in both orders: the second waits, sees what the first took and is asked with the new figures (an earlier yes does not cover them), posted once confirmed; entries over two boxes in opposite orders, eight at once: no deadlock; a till's upload beside a checked payment, both orders: no deadlock, the upload never refused"

# ---------------------------------------------------------------- 37. (T012) deliveries from two sessions
"${P[@]}" <<'SQL' || fail "37 fixture"
do $$
declare v_c uuid; v_b uuid; v_w uuid; v_u uuid; i int; v_i uuid;
begin
  select company, b, w, u into v_c, v_b, v_w, v_u from public.zz_tr;
  for i in 1..5 loop
    v_i := gen_random_uuid();
    insert into public.items (id, company_id, code, name_ar, base_unit_id) values (v_i, v_c, 'DL' || i, 'DL' || i, v_u);
    insert into public.item_units (company_id, item_id, unit_id, factor) values (v_c, v_i, v_u, 1);
    perform private.apply_stock_move(v_c, v_b, v_w, v_i, null, 10, 12.3456, 'purchase_receipt', 'fixture', gen_random_uuid(), null, now());
  end loop;
  for i in 6..7 loop                        -- 37g: so many units that selling them whole leaves a cent for the engine's rounding entry
    v_i := gen_random_uuid();
    insert into public.items (id, company_id, code, name_ar, base_unit_id) values (v_i, v_c, 'DL' || i, 'DL' || i, v_u);
    insert into public.item_units (company_id, item_id, unit_id, factor) values (v_c, v_i, v_u, 1);
    perform private.apply_stock_move(v_c, v_b, v_w, v_i, null, 300000000, null, 'purchase_receipt', 'fixture', gen_random_uuid(), null, now(), 1000000.01);
  end loop;
end $$;
SQL
dl_item() { "${P[@]}" -c "select id from public.items where company_id = '$TC' and code = 'DL$1'"; }
dl_draft() { # item qty mode -> a draft of the owner
  "${P[@]}" -c "begin; $TCLAIMS select (public.sales_invoice_save_draft('$TC', jsonb_build_object('warehouse_id','$TW','delivery_mode','$3','lines',jsonb_build_array(jsonb_build_object('item_id','$(dl_item $1)','qty',$2,'unit_price',10)),'payments',jsonb_build_array(jsonb_build_object('method','cash','amount',$2::numeric * 10,'currency','SDG')))) ->> 'id'); commit;" | grep -E '^[0-9a-f-]{36}$'
}
dl_run() { "${P[@]}" -c "begin; $TCLAIMS select ($1)::text; commit;" | tail -1; }
dl_sell() { local v; v=$(dl_draft "$1" "$2" later) || return 1; dl_run "$(si_post_e "$v")" >/dev/null || return 1; echo "$v"; }   # item qty -> a POSTED later invoice
dl_note_e() { echo "public.delivery_note_post('$TC', jsonb_build_object('request_id','$3','invoice_id','$1','warehouse_id','$TW','lines',jsonb_build_array(jsonb_build_object('invoice_line_id','$(sr_line $1)','qty',$2))))"; }   # invoice qty request
dl_rest_e() { echo "$(sr_e "$1" "$(sr_line "$1")" "$2" "$(sr_uuid)" | sed "s/jsonb_build_object('request_id'/jsonb_build_object('undelivered',true,'request_id'/")"; }   # invoice qty: cancel the rest
dl_rev_e() { echo "public.delivery_note_reverse('$TC', '$1', 'سبب', '$2')"; }
dl_res() { "${P[@]}" -c "select trim_scale(sold_qty) || '/' || trim_scale(delivered_qty) || '/' || trim_scale(cancelled_qty) || '/' || trim_scale(reserved_qty) from public.sales_line_reservations where company_id = '$TC' and invoice_id = '$1'"; }
dl_bal() { "${P[@]}" -c "select trim_scale(coalesce(sum(qty), 0)) from public.stock_balances where company_id = '$TC' and warehouse_id = '$TW' and item_id = '$(dl_item $1)'"; }
dl_notes() { "${P[@]}" -c "select count(*) from public.delivery_notes where company_id = '$TC' and invoice_id = '$1'"; }
dl_gap() { "${P[@]}" -c "select round((select coalesce(sum(stock_value_base), 0) from public.item_costs where company_id = '$TC') - (select coalesce(sum(l.debit - l.credit), 0) from public.journal_lines l join public.accounts a on a.company_id = l.company_id and a.id = l.account_id where l.company_id = '$TC' and a.system_key in ('inventory', 'inventory_undelivered')), 2)"; }
DLG=$(dl_gap)
dl_ties() {
  [ "$(dl_gap)" = "$DLG" ] || fail "$1: the stock value is not 1141 - 1143 any more: $DLG -> $(dl_gap)"
  bad=$("${P[@]}" -c "select count(*) from (select item_id, warehouse_id, batch_id, sum(qty) from public.stock_moves where company_id = '$TC' group by 1, 2, 3
                       except select item_id, warehouse_id, batch_id, qty from public.stock_balances where company_id = '$TC') x")
  [ "$bad" = "0" ] || fail "$1: balance != sum(moves)"
  bad=$("${P[@]}" -c "select count(*) from (select item_id, warehouse_id, sum(reserved_qty) as q from public.sales_line_reservations where company_id = '$TC' group by 1, 2) r
                       left join public.stock_reserved s on s.company_id = '$TC' and s.item_id = r.item_id and s.warehouse_id = r.warehouse_id where coalesce(s.qty, 0) <> r.q")
  [ "$bad" = "0" ] || fail "$1: the reserved of a warehouse is not the sum of its lines"
  gap=$("${P[@]}" -c "select count(*) from (select branch_id from public.delivery_notes where company_id = '$TC' group by branch_id having max(right(number, 6)::int) <> count(*)) x")
  [ "$gap" = "0" ] || fail "$1: the numbers of the notes have a gap"
}
# 37a. two notes of 6 of the same 10
V=$(dl_sell 1 10) || fail "37a sale"
aj_two "$TO" "$(dl_note_e $V 6 $(sr_uuid))" "$TO" "$(dl_note_e $V 6 $(sr_uuid))"
tr_one_wins exceeds_remaining "37a"
[ "$(dl_res $V)" = "10/6/0/4" ] && [ "$(dl_notes $V)" = "1" ] && [ "$(dl_bal 1)" = "4" ] || fail "37a: one note of 6 (line $(dl_res $V), notes $(dl_notes $V), balance $(dl_bal 1))"
dl_ties "37a"
# 37b. one request id twice
R=$(sr_uuid)
aj_two "$TO" "$(dl_note_e $V 1 $R)" "$TO" "$(dl_note_e $V 1 $R)"
[ $r1 -eq 0 ] && [ $r2 -eq 0 ] && [ "$(cat "$T"/t*.out | grep -c replayed)" = "1" ] && [ "$(dl_res $V)" = "10/7/0/3" ] || fail "37b: one note, one replay (line $(dl_res $V)): $(cat "$T"/t*.err)"
dl_ties "37b"
# 37c. the last available units, 7 of the 10 being reserved for another customer
"${P[@]}" -c "update public.companies set settings = settings || '{\"allow_negative_stock\": false}'::jsonb where id = '$TC'" >/dev/null || fail "37c setting"
V=$(dl_sell 2 7) || fail "37c sale"
V1=$(dl_draft 2 3 immediate) || fail "37c draft 1"; V2=$(dl_draft 2 2 later) || fail "37c draft 2"
aj_two "$TO" "$(si_post_e $V1)" "$TO" "$(si_post_e $V2)"
tr_one_wins INSUFFICIENT_STOCK "37c immediate first"
[ $r1 -eq 0 ] && [ "$(dl_bal 2)" = "7" ] && [ "$(si_status $V2)" = "draft" ] || fail "37c: the immediate sale won, 7 stay (balance $(dl_bal 2))"
dl_run "$(dl_note_e $V 7 $(sr_uuid))" >/dev/null || fail "37c: the reserved goods are deliverable"
[ "$(dl_bal 2)" = "0" ] || fail "37c: all of it left (balance $(dl_bal 2))"
V=$(dl_sell 3 7) || fail "37c sale 2"
V1=$(dl_draft 3 3 later) || fail "37c draft 3"; V2=$(dl_draft 3 3 immediate) || fail "37c draft 4"
aj_two "$TO" "$(si_post_e $V1)" "$TO" "$(si_post_e $V2)"
tr_one_wins INSUFFICIENT_STOCK "37c later first"
[ $r1 -eq 0 ] && [ "$(dl_bal 3)" = "10" ] && [ "$(dl_res $V1)" = "3/0/0/3" ] && [ "$(si_status $V2)" = "draft" ] || fail "37c: the later sale won, nothing left the warehouse (balance $(dl_bal 3))"
dl_ties "37c"
"${P[@]}" -c "update public.companies set settings = settings - 'allow_negative_stock' where id = '$TC'" >/dev/null || fail "37c setting reset"
# 37d. a delivery of 2 of 3 vs the cancel of the 3 not delivered (V1), then the other order (7 of V)
aj_two "$TO" "$(dl_note_e $V1 2 $(sr_uuid))" "$TO" "$(dl_rest_e $V1 3)"
tr_one_wins exceeds_undelivered "37d delivery first"
[ $r1 -eq 0 ] && [ "$(dl_res $V1)" = "3/2/0/1" ] && [ "$(sr_count $V1)" = "0" ] || fail "37d: the delivery won (line $(dl_res $V1))"
aj_two "$TO" "$(dl_rest_e $V 7)" "$TO" "$(dl_note_e $V 1 $(sr_uuid))"
tr_one_wins exceeds_remaining "37d cancel of the rest first"
[ $r1 -eq 0 ] && [ "$(dl_res $V)" = "7/0/7/0" ] && [ "$(dl_notes $V)" = "0" ] || fail "37d: the rest was cancelled, no note (line $(dl_res $V))"
dl_ties "37d"
# 37e. a delivery vs the cancel of the invoice
V=$(dl_sell 4 4) || fail "37e sale"
aj_two "$TO" "$(dl_note_e $V 1 $(sr_uuid))" "$TO" "$(si_cancel_e $V)"
tr_one_wins has_deliveries "37e delivery first"
[ $r1 -eq 0 ] && [ "$(si_status $V)" = "posted" ] || fail "37e: the delivery won, the invoice stands (status $(si_status $V))"
V=$(dl_sell 4 4) || fail "37e sale 2"
aj_two "$TO" "$(si_cancel_e $V)" "$TO" "$(dl_note_e $V 1 $(sr_uuid))"
tr_one_wins not_posted "37e cancel first"
[ $r1 -eq 0 ] && [ "$(si_status $V)" = "cancelled" ] && [ "$(dl_notes $V)" = "0" ] || fail "37e: the cancel won, no note (status $(si_status $V))"
dl_ties "37e"
# 37f. two reversals of one note; then a reversal beside a second delivery of the same line: both stand, one after the other
V=$(dl_sell 5 6) || fail "37f sale"
dl_run "$(dl_note_e $V 4 $(sr_uuid))" >/dev/null || fail "37f note"
N=$("${P[@]}" -c "select id from public.delivery_notes where company_id = '$TC' and invoice_id = '$V'")
aj_two "$TO" "$(dl_rev_e $N $(sr_uuid))" "$TO" "$(dl_rev_e $N $(sr_uuid))"
tr_one_wins DOCUMENT_NOT_DRAFT "37f"
[ "$(dl_res $V)" = "6/0/0/6" ] && [ "$(dl_bal 5)" = "10" ] || fail "37f: reversed once (line $(dl_res $V), balance $(dl_bal 5))"
dl_run "$(dl_note_e $V 4 $(sr_uuid))" >/dev/null || fail "37f note 2"
N=$("${P[@]}" -c "select id from public.delivery_notes where company_id = '$TC' and invoice_id = '$V' and status = 'posted'")
aj_two "$TO" "$(dl_rev_e $N $(sr_uuid))" "$TO" "$(dl_note_e $V 5 $(sr_uuid))"
[ $r1 -eq 0 ] && [ $r2 -eq 0 ] && [ "$(dl_res $V)" = "6/5/0/1" ] && [ "$(dl_bal 5)" = "5" ] || fail "37f: the reversal first, then 5 of 6 (line $(dl_res $V), balance $(dl_bal 5)): $(cat "$T"/t*.err)"
dl_ties "37f"
# 37g. an immediate sale whose engine posts a rounding entry (it holds the journal's sequence row before it asks for its paper's number) beside a note of the same
# branch, both orders, the windows held open: the note takes the journal's row before its own number, so neither waits for the other in a circle
"${P[@]}" <<'SQL' >/dev/null || fail "37g trigger"
create or replace function public.zz_seq_pause() returns trigger language plpgsql as $f$ begin perform pg_sleep(1); return null; end $f$;
create trigger zz_seq_pause after update on public.document_sequences for each row when (new.doc_type in ('journal', 'dn')) execute function public.zz_seq_pause();
SQL
V=$(dl_sell 4 4) || fail "37g sale"
RND0=$("${P[@]}" -c "select count(*) from public.journal_entries where company_id = '$TC' and source_type = 'stock_rounding'")
for i in 6 7; do
  V1=$(dl_draft $i 300000000 immediate) || fail "37g draft $i"
  if [ $i = 6 ]; then aj_two "$TO" "$(si_post_e $V1)" "$TO" "$(dl_note_e $V 1 $(sr_uuid))"; else aj_two "$TO" "$(dl_note_e $V 1 $(sr_uuid))" "$TO" "$(si_post_e $V1)"; fi
  [ $r1 -eq 0 ] && [ $r2 -eq 0 ] && [ "$(si_status $V1)" = "posted" ] && [ "$(dl_bal $i)" = "0" ] && [ "$(dl_notes $V1)" = "1" ] || fail "37g item $i: both post (exit $r1, $r2): $(cat "$T"/t*.err)"
done
[ "$(dl_res $V)" = "4/2/0/2" ] || fail "37g: two notes of one each (line $(dl_res $V))"
[ "$("${P[@]}" -c "select count(*) from public.journal_entries where company_id = '$TC' and source_type = 'stock_rounding'")" = "$((RND0 + 2))" ] || fail "37g: each sale made its rounding entry"
"${P[@]}" -c "drop trigger zz_seq_pause on public.document_sequences; drop function public.zz_seq_pause()" >/dev/null || fail "37g cleanup"
dl_ties "37g"
echo "ok - 37: deliveries from two sessions: two notes of one line (one exceeds_remaining), one request id twice (one note, one replay), the last available units beside reserved ones (one INSUFFICIENT_STOCK, the reserved goods still deliverable), a delivery vs the cancel of the rest and of the invoice in both orders, two reversals of one note, a sale with a rounding entry beside a note in both orders (no deadlock); sold = delivered + cancelled + reserved, the stock value = 1141 - 1143, no gap in the notes' numbers"

# ---------------------------------------------------------------- 38. (T014) the moment a line is counted, from two sessions
"${P[@]}" <<'SQL' || fail "38 fixture"
do $$
declare v_c uuid; v_b uuid; v_w uuid; v_u uuid; i int; v_i uuid;
begin
  select company, b, w, u into v_c, v_b, v_w, v_u from public.zz_tr;
  update public.companies set settings = settings || '{"allow_negative_stock": true}'::jsonb where id = v_c;
  for i in 1..12 loop
    v_i := gen_random_uuid();
    insert into public.items (id, company_id, code, name_ar, base_unit_id) values (v_i, v_c, 'CM' || i, 'CM' || i, v_u);
    insert into public.item_units (company_id, item_id, unit_id, factor) values (v_c, v_i, v_u, 1);
    perform private.apply_stock_move(v_c, v_b, v_w, v_i, null, 10, 5, 'purchase_receipt', 'fixture', gen_random_uuid(), null, now());
  end loop;
end $$;
SQL
cm_item() { "${P[@]}" -c "select id from public.items where company_id = '$TC' and code = 'CM$1'"; }
cm_run() { "${P[@]}" -c "begin; $TCLAIMS select $1::text; commit;"; }
cm_start() { cm_run "(public.stock_count_start('$TC', '$TW', jsonb_build_object('item_ids', jsonb_build_array('$(cm_item $1)'))) ->> 'id')" | grep -E '^[0-9a-f-]{36}$'; }
cm_rec() { # count, item, qty [item, qty]
  echo "public.stock_count_record('$TC', '$1', jsonb_build_array(jsonb_build_object('item_id','$(cm_item $2)','counted_qty',$3)${4:+, jsonb_build_object('item_id','$(cm_item $4)','counted_qty',$5)}))"; }
cm_post() { cm_run "public.stock_count_submit('$TC', '$1')" >/dev/null && cm_run "public.stock_count_post('$TC', '$1')" >/dev/null; }
cm_move() { echo "private.apply_stock_move('$TC', '$TB', '$TW', '$(cm_item $1)', null, $2, null, 'sale', 'conc', gen_random_uuid(), null, now())"; }
cm_bal() { "${P[@]}" -c "select trim_scale(coalesce(sum(qty), 0)) from public.stock_balances where company_id = '$TC' and warehouse_id = '$TW' and item_id = '$(cm_item $1)'"; }
cm_line() { "${P[@]}" -c "select trim_scale(moves_after_qty) || '/' || trim_scale(diff_qty) from public.stock_count_lines where count_id = '$1' and item_id = '$(cm_item $2)'"; }
CMN=700
cm_doc() { # client uuid, moment, item, qty [item, qty] -> a till's sale of CT1
  CMN=$((CMN + 1)); local l="jsonb_build_object('item_id','$(cm_item $3)','qty',$4,'unit_price',10)" q=$4
  [ -n "${5:-}" ] && { l="$l, jsonb_build_object('item_id','$(cm_item $5)','qty',$6,'unit_price',10)"; q=$((q + $6)); }
  CMD="public.pos_sync('$TC', '$PT1', jsonb_build_object('docs', jsonb_build_array(jsonb_build_object('kind','invoice','seq',$CMN,'payload',jsonb_build_object('client_uuid','$1','number','CT1-'||lpad('$CMN',6,'0'),'cashier_member_id','$PM','client_created_at','$2'::timestamptz,'customer_id',null,'currency','SDG','lines',jsonb_build_array($l),'totals',jsonb_build_object('total',$q * 10),'payments',jsonb_build_array(jsonb_build_object('method','cash','amount',$q * 10,'currency','SDG')))))))"
}
cm_now() { "${P[@]}" -c "select to_char(clock_timestamp() at time zone 'UTC', 'YYYY-MM-DD\"T\"HH24:MI:SS.US\"Z\"')"; }
cm_two() { # first statement (then it holds its locks 1.5 s), second statement; MS2 = how long the second took
  rm -f "$T"/t*.err "$T"/t*.out
  "${P[@]}" -c "begin; $TCLAIMS select $1::text; select pg_sleep(1.5); commit;" >"$T/t1.out" 2>"$T/t1.err" & p1=$!
  sleep 0.5
  local t0; t0=$(date +%s%N)
  "${P[@]}" -c "begin; $TCLAIMS select $2::text; commit;" >"$T/t2.out" 2>"$T/t2.err"; r2=$?
  MS2=$(( ($(date +%s%N) - t0) / 1000000 )); wait $p1; r1=$?
}
cm_ok() { [ $r1 -eq 0 ] && [ $r2 -eq 0 ] || fail "$1: both sessions must succeed (exit $r1/$r2): $(cat "$T"/t*.err)"; }
# 38a. the sale first (not committed): the save waits for it, so the counter saw it. Then the save first: the sale waits, and came after it
X=$(cm_start 1) || fail "38a start"
rm -f "$T"/t*.err "$T"/t*.out
"${P[@]}" -c "begin; select $(cm_move 1 -3)::text; select pg_sleep(1.5); commit;" >"$T/t1.out" 2>"$T/t1.err" & p1=$!
sleep 0.5; t0=$(date +%s%N); cm_run "$(cm_rec $X 1 7)" >"$T/t2.out" 2>"$T/t2.err"; r2=$?; MS2=$(( ($(date +%s%N) - t0) / 1000000 )); wait $p1; r1=$?
cm_ok "38a"; [ $MS2 -ge 600 ] || fail "38a: the save must wait for the sale's item lock (took $MS2 ms)"
cm_post $X || fail "38a post"
[ "$(cm_line $X 1)" = "-3/0" ] && [ "$(cm_bal 1)" = "7" ] || fail "38a: 3 sold, then 7 counted: no difference (line $(cm_line $X 1), balance $(cm_bal 1))"
X=$(cm_start 2) || fail "38a start 2"
rm -f "$T"/t*.err "$T"/t*.out
"${P[@]}" -c "begin; $TCLAIMS select $(cm_rec $X 2 10)::text; select pg_sleep(1.5); commit;" >"$T/t1.out" 2>"$T/t1.err" & p1=$!
sleep 0.5; t0=$(date +%s%N); "${P[@]}" -c "select $(cm_move 2 -3)::text" >"$T/t2.out" 2>"$T/t2.err"; r2=$?; MS2=$(( ($(date +%s%N) - t0) / 1000000 )); wait $p1; r1=$?
cm_ok "38a (save first)"; [ $MS2 -ge 600 ] || fail "38a: the sale must wait for the save's item lock (took $MS2 ms)"
cm_post $X || fail "38a post 2"
[ "$(cm_line $X 2)" = "0/0" ] && [ "$(cm_bal 2)" = "7" ] || fail "38a: 10 counted, then 3 sold: no difference (line $(cm_line $X 2), balance $(cm_bal 2))"
# 38b. a save that waits for a till's upload
X=$(cm_start 3) || fail "38b start"; cm_doc $(sr_uuid) "$(cm_now)" 3 4
cm_two "$CMD" "$(cm_rec $X 3 6)"; cm_ok "38b"; [ $MS2 -ge 600 ] || fail "38b: the save must wait for the upload (took $MS2 ms)"
grep -q '"status": "posted"' "$T/t1.out" || fail "38b: the sale is posted: $(cat "$T/t1.out")"
cm_post $X || fail "38b post"
[ "$(cm_line $X 3)" = "-4/0" ] && [ "$(cm_bal 3)" = "6" ] || fail "38b: 4 sold, 6 counted: no difference (line $(cm_line $X 3), balance $(cm_bal 3))"
# 38c. a post beside the upload of a sale made before the counting, both orders
cm_late() { "${P[@]}" -c "select count(*) from public.sync_issues where company_id = '$TC' and client_uuid = '$1' and error_code = 'SALE_BEFORE_COUNT' and status = 'open'"; }
X=$(cm_start 4) || fail "38c start"; U=$(sr_uuid); cm_doc $U "$(cm_now)" 4 4
cm_run "$(cm_rec $X 4 6)" >/dev/null && cm_run "public.stock_count_submit('$TC', '$X')" >/dev/null || fail "38c save"
cm_two "$CMD" "public.stock_count_post('$TC', '$X')"; cm_ok "38c (upload first)"
[ "$(cm_line $X 4)" = "-4/0" ] && [ "$(cm_bal 4)" = "6" ] && [ "$(cm_late $U)" = "0" ] || fail "38c: uploaded first: in the difference, no alert (line $(cm_line $X 4), balance $(cm_bal 4), alerts $(cm_late $U))"
X=$(cm_start 5) || fail "38c start 2"; U=$(sr_uuid); cm_doc $U "$(cm_now)" 5 4
cm_run "$(cm_rec $X 5 6)" >/dev/null && cm_run "public.stock_count_submit('$TC', '$X')" >/dev/null || fail "38c save 2"
cm_two "public.stock_count_post('$TC', '$X')" "$CMD"; cm_ok "38c (post first)"; [ $MS2 -ge 600 ] || fail "38c: the upload must wait for the post (took $MS2 ms)"
[ "$(cm_line $X 5)" = "0/-4" ] && [ "$(cm_bal 5)" = "2" ] && [ "$(cm_late $U)" = "1" ] || fail "38c: posted first: the sale is accepted and told (line $(cm_line $X 5), balance $(cm_bal 5), alerts $(cm_late $U))"
# 38d. a save of two items, the second one new on the sheet, beside an upload of the same two in the other order
for o in save upload; do
  if [ $o = save ]; then A=6; B=7; else A=8; B=9; fi
  X=$(cm_run "(public.stock_count_start('$TC', '$TW', jsonb_build_object('item_ids', jsonb_build_array('$(cm_item $A)','$(cm_item $B)'))) ->> 'id')" | grep -E '^[0-9a-f-]{36}$') || fail "38d start"
  "${P[@]}" -c "delete from public.stock_count_lines where count_id = '$X' and item_id = '$(cm_item $B)'; delete from public.stock_count_open_items where count_id = '$X' and item_id = '$(cm_item $B)'" >/dev/null || fail "38d sheet"
  # saved first: the sale is made after the counting (a till's clock ahead: its arrival is the moment); uploaded first: before it
  [ $o = save ] && M="2099-01-01T00:00:00Z" || M="$(cm_now)"
  cm_doc $(sr_uuid) "$M" $B 1 $A 1
  if [ $o = save ]; then cm_two "$(cm_rec $X $A 10 $B 10)" "$CMD"; else cm_two "$CMD" "$(cm_rec $X $A 9 $B 9)"; fi
  cm_ok "38d ($o first)"
  cm_post $X || fail "38d post"
  [ "$(cm_bal $A)" = "9" ] && [ "$(cm_bal $B)" = "9" ] || fail "38d ($o first): 9 of each (balances $(cm_bal $A), $(cm_bal $B); lines $(cm_line $X $A), $(cm_line $X $B))"
done
# 38e. a save beside a session that wants the item FOR UPDATE
X=$(cm_start 10) || fail "38e start"; E10="(select i.id from public.items i where i.id = '$(cm_item 10)' for update)"
rm -f "$T"/t*.err "$T"/t*.out
"${P[@]}" -c "begin; select $E10; select pg_sleep(1.5); commit;" >"$T/t1.out" 2>"$T/t1.err" & p1=$!
sleep 0.5; cm_run "$(cm_rec $X 10 9)" >"$T/t2.out" 2>"$T/t2.err"; r2=$?; wait $p1; r1=$?; cm_ok "38e (edit first)"
"${P[@]}" -c "begin; $TCLAIMS select $(cm_rec $X 10 9)::text; select pg_sleep(1.5); commit;" >"$T/t1.out" 2>"$T/t1.err" & p1=$!
sleep 0.5; "${P[@]}" -c "select $E10" >"$T/t2.out" 2>"$T/t2.err"; r2=$?; wait $p1; r1=$?; cm_ok "38e (save first)"
cm_post $X || fail "38e post"; [ "$(cm_bal 10)" = "9" ] || fail "38e: 9 counted"
cn_ties "38" nogap
echo "ok - 38: a count line beside what moves: a save and a sale of the item in both orders (each waits; the first is in the difference, the second is not), a save that waits for a till's upload, a post beside the upload of a sale made before the counting in both orders (in the difference, or accepted with SALE_BEFORE_COUNT), a save beside an upload of the same items in the other order and beside an item's edit (no deadlock); balance = sum(moves)"

# ---------------------------------------------------------------- 39. (T013) a purchase into two warehouses from two sessions
"${P[@]}" <<'SQL' || fail "39 fixture"
do $$
declare v_c uuid; v_u uuid; v_i uuid; i int;
begin
  select company, u into v_c, v_u from public.zz_tr;
  for i in 1..4 loop
    v_i := gen_random_uuid();
    insert into public.items (id, company_id, code, name_ar, base_unit_id) values (v_i, v_c, 'RN' || i, 'RN' || i, v_u);
    insert into public.item_units (company_id, item_id, unit_id, factor) values (v_c, v_i, v_u, 1);
  end loop;
end $$;
SQL
rn_run() { "${P[@]}" -c "begin; $TCLAIMS select ($1)::text; commit;" | tail -1; }
rn_item() { "${P[@]}" -c "select id from public.items where company_id = '$TC' and code = 'RN$1'"; }
rn_wh() { rn_run "public.warehouse_upsert('$TC', jsonb_build_object('branch_id',(select branch_id from public.warehouses where id = '$TW'),'code','$1','name_ar','$1')) ->> 'id'" | grep -E '^[0-9a-f-]{36}$'; }
rn_stop_e() { echo "public.warehouse_upsert('$TC', jsonb_build_object('id','$1','is_active',false))"; }
rn_save_e() { # item1 warehouse1 item2 warehouse2 -> the save of 5 of each
  echo "public.purchase_invoice_save_draft('$TC', jsonb_build_object('warehouse_id','$TW','supplier_id','$PI_SUP','lines',jsonb_build_array(jsonb_build_object('item_id','$(rn_item $1)','qty',5,'unit_cost',7.25,'warehouse_id','$2'),jsonb_build_object('item_id','$(rn_item $3)','qty',5,'unit_cost',3,'warehouse_id','$4'))))"
}
rn_draft() { rn_run "$(rn_save_e "$@") ->> 'id'" | grep -E '^[0-9a-f-]{36}$'; }
rn_bal() { "${P[@]}" -c "select trim_scale(coalesce(sum(qty), 0)) from public.stock_balances where company_id = '$TC' and item_id = '$(rn_item $1)' and warehouse_id = '$2'"; }   # item warehouse
rn_notes() { "${P[@]}" -c "select count(*) || ' ' || string_agg(distinct status, ',') from public.receipt_notes where company_id = '$TC' and invoice_id = '$1'"; }
rn_active() { "${P[@]}" -c "select is_active from public.warehouses where id = '$1'"; }
rn_ties() {
  pi_ties "$1"
  bad=$("${P[@]}" -c "select count(*) from (select branch_id from public.receipt_notes where company_id = '$TC' group by branch_id having max(right(number, 6)::int) <> count(*)) x")
  [ "$bad" = "0" ] || fail "$1: the numbers of the papers have a gap"
  bad=$("${P[@]}" -c "select count(*) from public.purchase_invoices i where i.company_id = '$TC' and i.number is not null
                       and (select count(*) from public.receipt_notes g where g.invoice_id = i.id and (g.status = 'reversed') = (i.status = 'cancelled'))
                           <> (select count(distinct coalesce(l.warehouse_id, i.warehouse_id)) from public.purchase_invoice_lines l where l.invoice_id = i.id)")
  [ "$bad" = "0" ] || fail "$1: a purchase without the papers it should have"
}
TGAP5=$(tr_gap)
# 39a. the stop first: the save waits for the warehouse and finds it stopped. The save first: the stop waits and finds the draft
W39=$(rn_wh RNA) || fail "39a warehouse"
aj_two "$TO" "$(rn_stop_e $W39)" "$TO" "$(rn_save_e 1 $TW 2 $W39)"
tr_one_wins inactive "39a stop first"
[ $r1 -eq 0 ] && [ "$(rn_active $W39)" = "f" ] || fail "39a: stopped first, it is stopped"
W39=$(rn_wh RNB) || fail "39a warehouse 2"
aj_two "$TO" "$(rn_save_e 1 $TW 2 $W39)" "$TO" "$(rn_stop_e $W39)"
tr_one_wins purchase_draft "39a save first"
[ $r1 -eq 0 ] && [ "$(rn_active $W39)" = "t" ] || fail "39a: saved first, the warehouse stays"
# 39b. RN1 here and RN2 there, beside RN2 here and RN1 there, the lines in opposite orders
for n in 1 2; do
  V1=$(rn_draft 1 $TW 2 $W39) || fail "39b draft 1"; V2=$(rn_draft 2 $TW 1 $W39) || fail "39b draft 2"
  aj_two "$TO" "$(pi_post_e $V1 $(uuid))" "$TO" "$(pi_post_e $V2 $(uuid))"
  [ $r1 -eq 0 ] && [ $r2 -eq 0 ] || fail "39b: both post: $(cat "$T"/t*.err)"
  [ "$(rn_notes $V1)/$(rn_notes $V2)" = "2 posted/2 posted" ] || fail "39b: two papers each ($(rn_notes $V1), $(rn_notes $V2))"
done
[ "$(rn_bal 1 $TW)/$(rn_bal 1 $W39)/$(rn_bal 2 $TW)/$(rn_bal 2 $W39)" = "10/10/10/10" ] || fail "39b: ten of each in each"
rn_ties "39b"
# 39c. a sale of 1 of the 5 in the second warehouse beside the cancel
"${P[@]}" -c "update public.companies set settings = settings || '{\"allow_negative_stock\": false}'::jsonb where id = '$TC'" >/dev/null || fail "39c setting"
rn_sale() { rn_run "public.sales_invoice_save_draft('$TC', jsonb_build_object('warehouse_id','$W39','lines',jsonb_build_array(jsonb_build_object('item_id','$(rn_item $1)','qty',1,'unit_price',10)),'payments',jsonb_build_array(jsonb_build_object('method','cash','amount',10,'currency','SDG')))) ->> 'id'" | grep -E '^[0-9a-f-]{36}$'; }
rn_cancel_e() { echo "public.purchase_invoice_cancel('$TC', '$1', 'سبب')"; }
for o in sale cancel; do
  V=$(rn_draft 3 $TW 4 $W39) || fail "39c draft"; rn_run "$(pi_post_e $V $(uuid))" >/dev/null || fail "39c post"
  S=$(rn_sale 4) || fail "39c sale draft"
  if [ $o = sale ]; then aj_two "$TO" "$(si_post_e $S)" "$TO" "$(rn_cancel_e $V)"; tr_one_wins consumed "39c sale first"
    [ $r1 -eq 0 ] && [ "$(pi_status $V)/$(rn_notes $V)/$(rn_bal 4 $W39)" = "posted/2 posted/4" ] || fail "39c: sold first, the purchase stands ($(pi_status $V), $(rn_notes $V), $(rn_bal 4 $W39))"
    rn_run "public.sales_invoice_cancel('$TC', '$S', 'سبب')" >/dev/null || fail "39c undo the sale"; rn_run "$(rn_cancel_e $V)" >/dev/null || fail "39c cancel after it"
  else aj_two "$TO" "$(rn_cancel_e $V)" "$TO" "$(si_post_e $S)"; tr_one_wins INSUFFICIENT_STOCK "39c cancel first"; [ $r1 -eq 0 ] || fail "39c: cancelled first"; fi
  [ "$(pi_status $V)/$(rn_notes $V)/$(rn_bal 3 $TW)/$(rn_bal 4 $W39)" = "cancelled/2 reversed/0/0" ] || fail "39c ($o first): cancelled whole ($(pi_status $V), $(rn_notes $V), $(rn_bal 3 $TW), $(rn_bal 4 $W39))"
done
"${P[@]}" -c "update public.companies set settings = settings - 'allow_negative_stock' where id = '$TC'" >/dev/null || fail "39c setting reset"
rn_ties "39c"
echo "ok - 39: a purchase into two warehouses from two sessions: a warehouse stopped beside a save that names it on a line (the second one waits and is refused, both orders), two posts of the same items into opposite warehouses (both post, no deadlock, the papers without a gap), a cancel beside a sale from the second warehouse (both orders)"

# ---------------------------------------------------------------- 40. (T013) a purchase received later, from two sessions
"${P[@]}" <<'SQL' || fail "40 fixture"
do $$
declare v_c uuid; v_u uuid; v_i uuid; i int;
begin
  select company, u into v_c, v_u from public.zz_tr;
  for i in 1..9 loop
    v_i := gen_random_uuid();
    insert into public.items (id, company_id, code, name_ar, base_unit_id) values (v_i, v_c, 'LT' || i, 'LT' || i, v_u);
    insert into public.item_units (company_id, item_id, unit_id, factor) values (v_c, v_i, v_u, 1);
  end loop;
end $$;
SQL
lt_item() { "${P[@]}" -c "select id from public.items where company_id = '$TC' and code = 'LT$1'"; }
lt_draft_e() { # item qty [warehouse] [order line] -> the save of a later purchase at 7.01
  echo "public.purchase_invoice_save_draft('$TC', jsonb_build_object('warehouse_id','${3:-$TW}','supplier_id','$PI_SUP','receipt_mode','later','lines',jsonb_build_array(jsonb_build_object('item_id','$(lt_item $1)','qty',$2,'unit_cost',7.01${4:+,'order_line_id','$4'}))))"
}
lt_draft() { rn_run "$(lt_draft_e "$@") ->> 'id'" | grep -E '^[0-9a-f-]{36}$'; }
lt_buy() { local v; v=$(lt_draft "$@") && rn_run "$(pi_post_e $v $(uuid))" >/dev/null && echo "$v"; }
lt_note_e() { # invoice qty [request id] -> a note of its only line
  echo "public.receipt_note_post('$TC', (select jsonb_build_object('request_id','${3:-$(uuid)}','invoice_id',l.invoice_id,'warehouse_id',l.warehouse_id,'lines',jsonb_build_array(jsonb_build_object('invoice_line_id',l.id,'qty',$2))) from public.purchase_invoice_lines l where l.invoice_id = '$1'))"
}
lt_note() { rn_run "$(lt_note_e "$@") ->> 'id'" | grep -E '^[0-9a-f-]{36}$'; }
lt_rev_e() { echo "public.receipt_note_reverse('$TC', '$1', 'سبب', '$(uuid)')"; }
lt_cancel_e() { echo "public.purchase_invoice_cancel('$TC', '$1', 'سبب')"; }
lt_bal() { "${P[@]}" -c "select trim_scale(coalesce(sum(qty), 0)) from public.stock_balances where company_id = '$TC' and item_id = '$(lt_item $1)'"; }
lt_state() { # invoice -> status, received/open, its notes in force
  "${P[@]}" -c "select i.status || ' ' || coalesce((select trim_scale(sum(received_qty)) || '/' || trim_scale(sum(open_qty)) from public.purchase_line_receipts r where r.invoice_id = i.id), '-') || ' ' || (select count(*) from public.receipt_notes n where n.invoice_id = i.id and n.status = 'posted') from public.purchase_invoices i where i.id = '$1'"
}
lt_ties() { # 1144 = what the lines hold on the way; received = the moves; the numbers without a gap; and the stock's own ties
  pi_ties "$1"
  bad=$("${P[@]}" -c "select round(coalesce((select sum(l.debit - l.credit) from public.journal_lines l join public.accounts a on a.company_id = l.company_id and a.id = l.account_id where l.company_id = '$TC' and a.system_key = 'purchases_in_transit'), 0)
                             - coalesce((select sum(goods_transit + expense_transit) from public.purchase_line_costs where company_id = '$TC'), 0), 2)")
  [ "$bad" = "0.00" ] || fail "$1: the account of goods on the way is not what the lines hold ($bad)"
  bad=$("${P[@]}" -c "select count(*) from public.purchase_line_receipts r where r.company_id = '$TC' and r.received_qty <> coalesce((select sum(m.qty) from public.stock_moves m join public.receipt_note_lines l on l.id = m.source_line_id where m.source_type = 'receipt_note' and l.invoice_line_id = r.line_id), 0)")
  [ "$bad" = "0" ] || fail "$1: a line's received quantity is not its moves"
  bad=$("${P[@]}" -c "select count(*) from (select branch_id from public.receipt_notes where company_id = '$TC' group by branch_id having max(right(number, 6)::int) <> count(*)) x")
  [ "$bad" = "0" ] || fail "$1: the numbers of the notes have a gap"
}
"${P[@]}" -c "update public.companies set settings = settings || '{\"allow_negative_stock\": false}'::jsonb where id = '$TC'" >/dev/null || fail "40 setting"
TGAP5=$(tr_gap)
# 40a. two notes of 6 of a line of 10: one posts, the other finds 4 left
V=$(lt_buy 1 10) || fail "40a purchase"
aj_two "$TO" "$(lt_note_e $V 6)" "$TO" "$(lt_note_e $V 6)"; tr_one_wins exceeds_remaining "40a"
[ "$(lt_state $V)/$(lt_bal 1)" = "posted 6/4 1/6" ] || fail "40a: six received once ($(lt_state $V), $(lt_bal 1))"
aj_two "$TO" "$(lt_note_e $V 1)" "$TO" "$(lt_note_e $V 3)"
[ $r1 -eq 0 ] && [ $r2 -eq 0 ] && [ "$(lt_state $V)" = "posted 10/0 3" ] || fail "40a: the rest in two at once: $(lt_state $V) $(cat "$T"/t*.err)"
lt_ties "40a"
# 40b. one request id twice (a lost answer pressed again): one note, the second answer is the first's
V=$(lt_buy 1 10) || fail "40b purchase"; RQ=$(uuid)
aj_two "$TO" "$(lt_note_e $V 4 $RQ)" "$TO" "$(lt_note_e $V 4 $RQ)"
[ $r1 -eq 0 ] && [ $r2 -eq 0 ] && [ "$(lt_state $V)" = "posted 4/6 1" ] || fail "40b: one note ($(lt_state $V)): $(cat "$T"/t*.err)"
[ "$(grep -o '"number": "[^"]*"' "$T/t1.out")" = "$(grep -o '"number": "[^"]*"' "$T/t2.out")" ] && [ -n "$(grep -o '"number": "[^"]*"' "$T/t2.out")" ] || fail "40b: the same number in both answers"
lt_ties "40b"
# 40c. a note beside the cancel of its purchase
for o in note cancel; do
  V=$(lt_buy 2 10) || fail "40c purchase"
  if [ $o = note ]; then aj_two "$TO" "$(lt_note_e $V 10)" "$TO" "$(lt_cancel_e $V)"; tr_one_wins has_receipts "40c note first"; [ $r1 -eq 0 ] && [ "$(lt_state $V)" = "posted 10/0 1" ] || fail "40c: received first, it stands ($(lt_state $V))"
  else aj_two "$TO" "$(lt_cancel_e $V)" "$TO" "$(lt_note_e $V 10)"; tr_one_wins not_posted "40c cancel first"; [ $r1 -eq 0 ] && [ "$(lt_state $V)" = "cancelled - 0" ] || fail "40c: cancelled first, nothing comes in ($(lt_state $V))"; fi
  lt_ties "40c $o"
done
# 40d. a note beside the cancel of the note before it, both orders: both go; and one note cancelled twice at once: once
for o in note cancel; do
  V=$(lt_buy 3 10) || fail "40d purchase"; N=$(lt_note $V 3) || fail "40d note"
  if [ $o = note ]; then aj_two "$TO" "$(lt_note_e $V 7)" "$TO" "$(lt_rev_e $N)"; else aj_two "$TO" "$(lt_rev_e $N)" "$TO" "$(lt_note_e $V 7)"; fi
  [ $r1 -eq 0 ] && [ $r2 -eq 0 ] && [ "$(lt_state $V)" = "posted 7/3 1" ] || fail "40d ($o first): seven in ($(lt_state $V)): $(cat "$T"/t*.err)"
  lt_ties "40d $o"
done
N=$("${P[@]}" -c "select id from public.receipt_notes where invoice_id = '$V' and status = 'posted'")
aj_two "$TO" "$(lt_rev_e $N)" "$TO" "$(lt_rev_e $N)"; tr_one_wins DOCUMENT_NOT_DRAFT "40d twice"; [ "$(lt_state $V)" = "posted 0/10 0" ] || fail "40d: cancelled once ($(lt_state $V))"; lt_ties "40d twice"
# 40e. a note, and the cancel of one, beside a sale of the last units
lt_sale() { rn_run "public.sales_invoice_save_draft('$TC', jsonb_build_object('warehouse_id','$TW','lines',jsonb_build_array(jsonb_build_object('item_id','$(lt_item $1)','qty',$2,'unit_price',10)),'payments',jsonb_build_array(jsonb_build_object('method','cash','amount',10*$2,'currency','SDG')))) ->> 'id'" | grep -E '^[0-9a-f-]{36}$'; }
V=$(lt_buy 4 10) || fail "40e purchase"; S=$(lt_sale 4 5) || fail "40e sale"
aj_two "$TO" "$(lt_note_e $V 5)" "$TO" "$(si_post_e $S)"; [ $r1 -eq 0 ] && [ $r2 -eq 0 ] && [ "$(lt_bal 4)" = "0" ] || fail "40e: the sale waits for what arrives, then takes it ($(lt_bal 4)): $(cat "$T"/t*.err)"
S=$(lt_sale 4 5) || fail "40e sale 2"
aj_two "$TO" "$(si_post_e $S)" "$TO" "$(lt_note_e $V 5)"; [ $r1 -ne 0 ] && [ $r2 -eq 0 ] && grep -q INSUFFICIENT_STOCK "$T/t1.err" && [ "$(lt_bal 4)" = "5" ] || fail "40e: sold before it arrives: refused ($(lt_bal 4))"
N=$("${P[@]}" -c "select id from public.receipt_notes where invoice_id = '$V' order by number desc limit 1")
aj_two "$TO" "$(si_post_e $S)" "$TO" "$(lt_rev_e $N)"; tr_one_wins consumed "40e sale first"; [ $r1 -eq 0 ] && [ "$(lt_state $V)" = "posted 10/0 2" ] || fail "40e: sold first, the note stands"
rn_run "public.sales_invoice_cancel('$TC', '$S', 'سبب')" >/dev/null || fail "40e undo"; S=$(lt_sale 4 5) || fail "40e sale 3"
aj_two "$TO" "$(lt_rev_e $N)" "$TO" "$(si_post_e $S)"; tr_one_wins INSUFFICIENT_STOCK "40e cancel first"; [ $r1 -eq 0 ] && [ "$(lt_state $V)/$(lt_bal 4)" = "posted 5/5 1/0" ] || fail "40e: cancelled first ($(lt_state $V), $(lt_bal 4))"
lt_ties "40e"
# 40f. a note beside the post of a count of the item made before it: in both orders what is counted plus what arrived
for o in note count; do
  [ $o = note ] && I=5 || I=6
  V=$(lt_buy $I 10) || fail "40f purchase"; lt_note $V 6 >/dev/null || fail "40f first note"
  X=$(cm_run "(public.stock_count_start('$TC', '$TW', jsonb_build_object('item_ids', jsonb_build_array('$(lt_item $I)'))) ->> 'id')" | grep -E '^[0-9a-f-]{36}$') || fail "40f start"
  cm_run "public.stock_count_record('$TC', '$X', jsonb_build_array(jsonb_build_object('item_id','$(lt_item $I)','counted_qty',5)))" >/dev/null && cm_run "public.stock_count_submit('$TC', '$X')" >/dev/null || fail "40f count"
  if [ $o = note ]; then aj_two "$TO" "$(lt_note_e $V 4)" "$TO" "public.stock_count_post('$TC', '$X')"; else aj_two "$TO" "public.stock_count_post('$TC', '$X')" "$TO" "$(lt_note_e $V 4)"; fi
  [ $r1 -eq 0 ] && [ $r2 -eq 0 ] && [ "$(lt_state $V)/$(lt_bal $I)" = "posted 10/0 2/9" ] || fail "40f ($o first): five counted and four arrived ($(lt_state $V), $(lt_bal $I)): $(cat "$T"/t*.err)"
  lt_ties "40f $o"
done
# 40g. a note, and the post of a later purchase, beside the stop of its warehouse: never a stopped warehouse with goods in it or on the way to it
W40=$(rn_wh LTA) || fail "40g warehouse"; V=$(lt_buy 7 10 $W40) || fail "40g purchase"
aj_two "$TO" "$(lt_note_e $V 10)" "$TO" "$(rn_stop_e $W40)"; tr_one_wins has_stock "40g note first"; [ $r1 -eq 0 ] && [ "$(rn_active $W40)" = "t" ] || fail "40g: received first, the warehouse stays"
W40=$(rn_wh LTB) || fail "40g warehouse 2"; V=$(lt_buy 7 10 $W40) || fail "40g purchase 2"
aj_two "$TO" "$(rn_stop_e $W40)" "$TO" "$(lt_note_e $V 10)"; tr_one_wins purchase_open "40g stop first"; [ $r2 -eq 0 ] && [ "$(rn_active $W40)/$(lt_state $V)" = "t/posted 10/0 1" ] || fail "40g: goods on the way keep the warehouse ($(lt_state $V))"
W40=$(rn_wh LTC) || fail "40g warehouse 3"; V=$(lt_draft 7 10 $W40) || fail "40g draft"
aj_two "$TO" "$(pi_post_e $V $(uuid))" "$TO" "$(rn_stop_e $W40)"; tr_one_wins purchase_open "40g post first"; [ $r1 -eq 0 ] && [ "$(rn_active $W40)" = "t" ] || fail "40g: posted first, the warehouse stays"
# ... and beside the stop of its branch
B40=$(rn_run "public.branch_upsert('$TC', jsonb_build_object('code','LTZ','name_ar','LTZ')) ->> 'id'" | grep -E '^[0-9a-f-]{36}$') || fail "40g branch"
W40=$(rn_run "public.warehouse_upsert('$TC', jsonb_build_object('branch_id','$B40','code','LTD','name_ar','LTD')) ->> 'id'" | grep -E '^[0-9a-f-]{36}$') || fail "40g branch warehouse"
V=$(lt_draft 9 10 $W40) || fail "40g branch draft"
aj_two "$TO" "$(pi_post_e $V $(uuid))" "$TO" "public.branch_upsert('$TC', jsonb_build_object('id','$B40','is_active',false))"; tr_one_wins purchase_open "40g branch"
[ $r1 -eq 0 ] && [ "$("${P[@]}" -c "select is_active from public.branches where id = '$B40'")" = "t" ] || fail "40g: posted first, the branch stays"
lt_ties "40g"
# 40h. an order edited beside the post of a later purchase of it: never an order's items changed under a posted purchase
for o in edit post; do
  I8=$(lt_item 8)
  O=$(rn_run "public.purchase_order_save('$TC', jsonb_build_object('request_id','$(uuid)','warehouse_id','$TW','supplier_id','$PI_SUP','status','sent','lines',jsonb_build_array(jsonb_build_object('item_id','$I8','unit_id','$TU','qty',10)))) ->> 'id'" | grep -E '^[0-9a-f-]{36}$') || fail "40h order"
  OL=$("${P[@]}" -c "select id from public.purchase_order_lines where order_id = '$O'")
  E40="public.purchase_order_save('$TC', jsonb_build_object('id','$O','request_id','$(uuid)','lines',jsonb_build_array(jsonb_build_object('item_id','$I8','unit_id','$TU','qty',99))))"
  if [ $o = edit ]; then S40="$(lt_draft_e 8 10 $TW $OL)"; aj_two "$TO" "$E40" "$TO" "$S40"; [ $r1 -eq 0 ] && [ $r2 -ne 0 ] || fail "40h edit first: the save finds the old line gone (exit $r1/$r2): $(cat "$T"/t*.err)"
  else V=$(lt_draft 8 10 $TW $OL) || fail "40h draft"; aj_two "$TO" "$(pi_post_e $V $(uuid))" "$TO" "$E40"; tr_one_wins has_invoices "40h post first"; [ $r1 -eq 0 ] || fail "40h: the post goes"
    [ "$("${P[@]}" -c "select trim_scale(qty) || ' ' || trim_scale(received_qty) || ' ' || trim_scale(in_transit_qty) from public.purchase_order_lines where id = '$OL'")" = "10 0 10" ] || fail "40h: the order line is as posted"; fi
done
lt_ties "40h"
"${P[@]}" -c "update public.companies set settings = settings - 'allow_negative_stock' where id = '$TC'" >/dev/null || fail "40 setting reset"
echo "ok - 40: a purchase received later from two sessions: two notes of one line (never above what is left), one request id twice (one note, one answer), a note beside the cancel of its purchase and of the note before it (both orders), one note cancelled twice (once), a note and its cancel beside a sale of the last units, beside a count's post (counted plus arrived, both orders), beside the stop of its warehouse, an order edited beside the post of its purchase; no deadlock, 1144 = what the lines hold on the way, received = the moves"

# ---------------------------------------------------------------- 41. (T013) claims on a purchase received later, from two sessions
"${P[@]}" -c "insert into public.items (id, company_id, code, name_ar, base_unit_id) select gen_random_uuid(), company, 'LT' || i, 'LT' || i, u from public.zz_tr, generate_series(10, 19) i" >/dev/null || fail "41 fixture"
"${P[@]}" -c "insert into public.item_units (company_id, item_id, unit_id, factor) select i.company_id, i.id, i.base_unit_id, 1 from public.items i where i.company_id = '$TC' and i.code ~ '^LT1[0-9]\$'" >/dev/null || fail "41 fixture units"
"${P[@]}" -c "update public.companies set settings = settings || '{\"allow_negative_stock\": false}'::jsonb where id = '$TC'" >/dev/null || fail "41 setting"
TGAP5=$(tr_gap)
cl_e() { # invoice qty [request id] [outcome] -> a claim of its only line
  echo "public.purchase_claim_post('$TC', (select jsonb_build_object('request_id','${3:-$(uuid)}','invoice_id',l.invoice_id,'outcome','${4:-open}','lines',jsonb_build_array(jsonb_build_object('invoice_line_id',l.id,'qty',$2,'reason','missing'))) from public.purchase_invoice_lines l where l.invoice_id = '$1'))"
}
cl_new() { rn_run "$(cl_e "$@") ->> 'id'" | grep -E '^[0-9a-f-]{36}$'; }
cl_settle_e() { echo "public.purchase_claim_settle('$TC', jsonb_build_object('request_id','$(uuid)','claim_id','$1','outcome','$2'${3:+,'amount',$3}))"; }  # claim outcome [amount]
cl_cancel_e() { echo "public.purchase_claim_cancel('$TC', '$1', 'سبب', '$(uuid)')"; }
cl_scancel_e() { echo "public.purchase_claim_settlement_cancel('$TC', '$1', 'سبب', '$(uuid)')"; }
cl_ret_e() { echo "public.purchase_return_post('$TC', jsonb_build_object('invoice_id','$1','lines',jsonb_build_array(jsonb_build_object('original_line_id',(select id from public.purchase_invoice_lines where invoice_id = '$1'),'qty',$2))), '$(uuid)')"; }
cl_state() { # invoice -> received/closed/open, its claims by state
  "${P[@]}" -c "select (select trim_scale(sum(received_qty)) || '/' || trim_scale(sum(short_qty)) || '/' || trim_scale(sum(open_qty)) from public.purchase_line_receipts r where r.invoice_id = '$1') || ' ' || coalesce((select string_agg(status, ',' order by created_at) from public.purchase_claims where invoice_id = '$1'), '-')"
}
cl_ties() {
  lt_ties "$1"
  bad=$("${P[@]}" -c "select round(coalesce((select sum(l.debit - l.credit) from public.journal_lines l join public.accounts a on a.id = l.account_id where l.company_id = '$TC' and a.system_key = 'supplier_claims'), 0) - coalesce((select sum(open_base) from public.purchase_claims where company_id = '$TC' and status = 'open'), 0), 2)")
  [ "$bad" = "0.00" ] || fail "$1: the account of the claims is not what is open of them ($bad)"
  bad=$("${P[@]}" -c "select count(*) from (select branch_id from public.purchase_claims where company_id = '$TC' group by branch_id having max(right(number, 6)::int) <> count(*)) x")
  [ "$bad" = "0" ] || fail "$1: the numbers of the claims have a gap"
}
both_go() { [ $r1 -eq 0 ] && [ $r2 -eq 0 ] || fail "$1: both sessions must succeed (exit $r1/$r2): $(cat "$T"/t*.err)"; }
# 41a. two claims of 6 of a line of 10; one request id twice
V=$(lt_buy 10 10) || fail "41a purchase"
aj_two "$TO" "$(cl_e $V 6)" "$TO" "$(cl_e $V 6)"; tr_one_wins exceeds_remaining "41a"; [ "$(cl_state $V)" = "0/6/4 open" ] || fail "41a: six closed once ($(cl_state $V))"
RQ=$(uuid); aj_two "$TO" "$(cl_e $V 2 $RQ accepted)" "$TO" "$(cl_e $V 2 $RQ accepted)"; both_go "41a twice"
[ "$(cl_state $V)" = "0/8/2 open,settled" ] && grep -q '"replayed": true' "$T/t2.out" || fail "41a: one request, one claim ($(cl_state $V))"
cl_ties "41a"
# 41b. one claim settled twice
K=$("${P[@]}" -c "select id from public.purchase_claims where invoice_id = '$V' and status = 'open'")
aj_two "$TO" "$(cl_settle_e $K accepted 20)" "$TO" "$(cl_settle_e $K rejected 22.06)"; both_go "41b parts"; [ "$(cl_state $V)" = "0/8/2 settled,settled" ] || fail "41b: 20 + 22.06 of 42.06 ($(cl_state $V))"
K=$(cl_new $V 2) || fail "41b claim"; aj_two "$TO" "$(cl_settle_e $K accepted)" "$TO" "$(cl_settle_e $K accepted)"; tr_one_wins not_open "41b whole"; cl_ties "41b"
# 41c. a claim beside a receipt note, both orders
for o in claim note; do
  V=$(lt_buy 11 10) || fail "41c purchase"
  if [ $o = claim ]; then aj_two "$TO" "$(cl_e $V 6)" "$TO" "$(lt_note_e $V 6)"; else aj_two "$TO" "$(lt_note_e $V 6)" "$TO" "$(cl_e $V 6)"; fi
  tr_one_wins exceeds_remaining "41c $o first"; [ $r1 -eq 0 ] || fail "41c: the first wins"
  if [ $o = claim ]; then aj_two "$TO" "$(cl_e $V 2)" "$TO" "$(lt_note_e $V 2)"; else aj_two "$TO" "$(lt_note_e $V 2)" "$TO" "$(cl_e $V 2)"; fi
  both_go "41c $o, room for both"; cl_ties "41c $o"
done
# 41d. a claim beside the cancel of the one before it, and one claim cancelled twice
V=$(lt_buy 12 10) || fail "41d purchase"; K=$(cl_new $V 6) || fail "41d claim"
aj_two "$TO" "$(cl_cancel_e $K)" "$TO" "$(cl_e $V 9)"; both_go "41d cancel first"; [ "$(cl_state $V)" = "0/9/1 cancelled,open" ] || fail "41d ($(cl_state $V))"
K=$("${P[@]}" -c "select id from public.purchase_claims where invoice_id = '$V' and status = 'open'")
aj_two "$TO" "$(cl_e $V 1)" "$TO" "$(cl_cancel_e $K)"; tr_one_wins later_event "41d claim first"; [ $r1 -eq 0 ] || fail "41d: the later claim holds the first"
K=$("${P[@]}" -c "select id from public.purchase_claims where invoice_id = '$V' order by created_at desc limit 1")
aj_two "$TO" "$(cl_cancel_e $K)" "$TO" "$(cl_cancel_e $K)"; tr_one_wins DOCUMENT_NOT_DRAFT "41d twice"; cl_ties "41d"
# 41e. an acceptance beside a payment to the supplier, beside the cancel of the invoice, beside a goods return of another invoice of the branch
for o in accept pay; do
  V=$(lt_buy 13 10) || fail "41e purchase"; K=$(cl_new $V 4) || fail "41e claim"
  PAY="public.supplier_payment_post('$TC', jsonb_build_object('request_id','$(uuid)','supplier_id','$PI_SUP','cash_account_id','$RC_BOX','amount',10,'allocations',jsonb_build_array(jsonb_build_object('document_type','purchase_invoice','document_id','$V','amount',10))))"
  if [ $o = accept ]; then aj_two "$TO" "$(cl_settle_e $K accepted)" "$TO" "$PAY"; else aj_two "$TO" "$PAY" "$TO" "$(cl_settle_e $K accepted)"; fi
  both_go "41e $o beside a payment"; cl_ties "41e $o"
done
V=$(lt_buy 13 10) || fail "41e purchase 2"; aj_two "$TO" "$(cl_e $V 4 $(uuid) accepted)" "$TO" "$(lt_cancel_e $V)"; tr_one_wins has_claims "41e beside the cancel"; [ $r1 -eq 0 ] || fail "41e: accepted first, the invoice stands"
V=$(lt_buy 13 10) || fail "41e purchase 3"; aj_two "$TO" "$(lt_cancel_e $V)" "$TO" "$(cl_e $V 4 $(uuid) accepted)"; tr_one_wins not_posted "41e cancel first"
V2=$(lt_buy 14 20) || fail "41e other purchase"; lt_note $V2 20 >/dev/null || fail "41e other note"
for i in 1 2 3 4; do
  V=$(lt_buy 13 10) || fail "41e purchase 4"
  if [ $((i % 2)) = 0 ]; then aj_two "$TO" "$(cl_ret_e $V2 1)" "$TO" "$(cl_e $V 4 $(uuid) accepted)"; else aj_two "$TO" "$(cl_e $V 4 $(uuid) accepted)" "$TO" "$(cl_ret_e $V2 1)"; fi
  both_go "41e an acceptance beside a return of another purchase ($i)"
  # the same without a pause, so that their steps mix
  K=$(cl_new $V 4) || fail "41e claim 5"
  "${P[@]}" -c "begin; $TCLAIMS select ($(cl_settle_e $K accepted))::text; commit;" >"$T/t1.out" 2>"$T/t1.err" & p1=$!
  "${P[@]}" -c "begin; $TCLAIMS select ($(cl_ret_e $V2 1))::text; commit;" >"$T/t2.out" 2>"$T/t2.err" & p2=$!
  wait $p1; r1=$?; wait $p2; r2=$?; both_go "41e at one moment ($i)"
done
cl_ties "41e"
# 41f. the cancel of a settlement beside a cash refund of its credit note: never both
SUP41=$PI_SUP
for o in cancel refund; do
  # a supplier of its own, so that what he owes us is this credit alone
  PI_SUP=$(rn_run "public.supplier_upsert('$TC', '{\"name\":\"مورد الاسترداد $o\",\"currency\":\"SDG\"}'::jsonb) ->> 'id'" | grep -E '^[0-9a-f-]{36}$') || fail "41f supplier"
  V=$(lt_buy 15 10) || fail "41f purchase"; rn_run "public.supplier_payment_post('$TC', jsonb_build_object('request_id','$(uuid)','supplier_id','$PI_SUP','cash_account_id','$RC_BOX','amount',70.10,'allocations',jsonb_build_array(jsonb_build_object('document_type','purchase_invoice','document_id','$V','amount',70.10))))" >/dev/null || fail "41f payment"
  K=$(cl_new $V 4 $(uuid) accepted) || fail "41f claim"
  read -r S41 R41 < <("${P[@]}" -F ' ' -c "select id, purchase_return_id from public.purchase_claim_settlements where claim_id = '$K'")
  VC=$(rn_run "public.voucher_save_draft('$TC', jsonb_build_object('type','receipt','cash_account_id','$RC_BOX','amount',28.04,'party_type','supplier','party_id','$PI_SUP','allocations',jsonb_build_array(jsonb_build_object('document_type','purchase_return','document_id','$R41','amount',28.04)))) ->> 'id'" | grep -E '^[0-9a-f-]{36}$') || fail "41f draft"
  if [ $o = cancel ]; then aj_two "$TO" "$(cl_scancel_e $S41)" "$TO" "public.voucher_post('$TC','$VC')"; tr_one_wins not_open "41f cancel first"
  else aj_two "$TO" "public.voucher_post('$TC','$VC')" "$TO" "$(cl_scancel_e $S41)"; tr_one_wins has_settlements "41f refund first"; fi
  [ $r1 -eq 0 ] || fail "41f: the first wins"; cl_ties "41f $o"
done
PI_SUP=$SUP41
# 41g. a claim beside a sale of the last units that arrived, both orders: the sale has its goods, the lost units' carriage is shared once
for o in claim sale; do
  V=$(lt_buy 16 10) || fail "41g purchase"; lt_note $V 6 >/dev/null || fail "41g note"; S=$(lt_sale 16 6) || fail "41g sale"
  if [ $o = claim ]; then aj_two "$TO" "$(cl_e $V 4)" "$TO" "$(si_post_e $S)"; else aj_two "$TO" "$(si_post_e $S)" "$TO" "$(cl_e $V 4)"; fi
  both_go "41g $o first"; [ "$(lt_bal 16)/$(cl_state $V)" = "0/6/4/0 open" ] || fail "41g ($(lt_bal 16), $(cl_state $V))"; cl_ties "41g $o"
done
# 41h. goods returned beside the reversal of their receipt note
for o in return reversal; do
  V=$(lt_buy 17 10) || fail "41h purchase"; N=$(lt_note $V 6) || fail "41h note"
  if [ $o = return ]; then aj_two "$TO" "$(cl_ret_e $V 2)" "$TO" "$(lt_rev_e $N)"; tr_one_wins has_returns "41h return first"
  else aj_two "$TO" "$(lt_rev_e $N)" "$TO" "$(cl_ret_e $V 2)"; tr_one_wins exceeds_received "41h reversal first"; fi
  [ $r1 -eq 0 ] || fail "41h: the first wins"; cl_ties "41h $o"
done
"${P[@]}" -c "update public.companies set settings = settings - 'allow_negative_stock' where id = '$TC'" >/dev/null || fail "41 setting reset"
echo "ok - 41: claims from two sessions: two of one line (never above what is awaited), one request twice (one claim), settled twice, beside a receipt note, its own cancel, a payment, the invoice's cancel, a goods return of another purchase (one order of the sequences), a cash refund of its credit (never both), a sale of the last units; a return beside the reversal of its note; no deadlock, 1144 = the lines, 1156 = the open claims"
# 42. (20270202000005) the first documents of a new year from two tills at one moment: the company's only year becomes the year before, so both find this year
#     missing. The second waits for the year the first is making (the lock of ensure_fiscal_year) and finds it: both posted, one year of twelve periods.
read -r YC YO YT1 YT2 YM YX < <("${P[@]}" -F ' ' <<'SQL'
create temp table zz_y (c uuid, o uuid, t1 uuid, t2 uuid, m uuid, x uuid);
do $$
declare o uuid := gen_random_uuid(); r jsonb; c uuid; b uuid; y int := extract(year from now() at time zone 'Africa/Khartoum')::int - 1; t1 uuid; t2 uuid;
begin
  insert into auth.users (id, instance_id, aud, role, email, created_at, updated_at)
  values (o, '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'conc-year-owner@x.test', now(), now());
  perform set_config('request.jwt.claims', jsonb_build_object('sub', o, 'role', 'authenticated')::text, true);
  r := public.onboarding_create_company(jsonb_build_object('request_id', gen_random_uuid(), 'name', 'conc year', 'branch_name', 'main'));
  c := (r ->> 'company_id')::uuid; b := (r ->> 'branch_id')::uuid;
  update public.fiscal_periods p set start_date = make_date(y, extract(month from p.start_date)::int, 1),
         end_date = (make_date(y, extract(month from p.start_date)::int, 1) + interval '1 month' - interval '1 day')::date where p.company_id = c;
  update public.fiscal_years f set start_date = make_date(y, 1, 1), end_date = make_date(y, 12, 31) where f.company_id = c;
  insert into public.pos_terminals (company_id, branch_id, code, name, status, approved_at) values (c, b, 'YR1', 'y1', 'active', now() - interval '1 hour') returning id into t1;
  insert into public.pos_terminals (company_id, branch_id, code, name, status, approved_at) values (c, b, 'YR2', 'y2', 'active', now() - interval '1 hour') returning id into t2;
  insert into zz_y values (c, o, t1, t2, (select id from public.company_members where company_id = c), (select id from public.accounts where company_id = c and code = '5222'));
end $$;
select * from zz_y;
SQL
)
[ -n "${YX:-}" ] || fail "42 fixture"
YCL="select set_config('request.jwt.claims', '{\"sub\":\"$YO\",\"role\":\"authenticated\"}', true);"
yr_up() { # terminal -> its upload: a shift, and money taken out of the drawer
  local s; s=$(cat /proc/sys/kernel/random/uuid)
  echo "public.pos_sync('$YC', '$1', jsonb_build_object('docs', jsonb_build_array(
    jsonb_build_object('kind','shift','seq',1,'payload',jsonb_build_object('client_uuid','$s','cashier_member_id','$YM','opened_at',now(),'opening_cash',100)),
    jsonb_build_object('kind','cash_movement','seq',2,'payload',jsonb_build_object('client_uuid',gen_random_uuid(),'shift_client_uuid','$s','kind','out','amount',10,'counter_account_id','$YX','reason','x','created_at',now())))))"
}
"${P[@]}" -c "begin; $YCL select $(yr_up "$YT1")::text; select pg_sleep(1.5); commit;" >"$T/c1.out" 2>"$T/c1.err" & p1=$!
sleep 0.4
"${P[@]}" -c "begin; $YCL select $(yr_up "$YT2")::text; commit;" >"$T/c2.out" 2>"$T/c2.err" & p2=$!
wait $p1; r1=$?; wait $p2; r2=$?
for n in 1 2; do [ "$(grep -o '"status": "posted"' "$T/c$n.out" | wc -l)" = "2" ] || fail "42: till $n: both its documents are posted (exit $r1, $r2): $(cat "$T/c$n.out" "$T/c$n.err")"; done
[ "$("${P[@]}" -c "select (select count(*) from public.fiscal_years where company_id = '$YC') || '/' || (select count(*) from public.fiscal_periods where company_id = '$YC')")" = "2/24" ] || fail "42: the year is made once"
echo "ok - 42: the first documents of a new year from two tills at one moment: both posted, the year is made once with its twelve periods"

# ---------------------------------------------------------------- 43. (T013 PR 4a) import expenses distributed over a shipment, from two sessions and from eight
"${P[@]}" -c "insert into public.items (id, company_id, code, name_ar, base_unit_id) select gen_random_uuid(), company, 'LT' || i, 'LT' || i, u from public.zz_tr, generate_series(20, 29) i" >/dev/null || fail "43 fixture"
"${P[@]}" -c "insert into public.item_units (company_id, item_id, unit_id, factor) select i.company_id, i.id, i.base_unit_id, 1 from public.items i where i.company_id = '$TC' and i.code ~ '^LT2[0-9]\$'" >/dev/null || fail "43 fixture units"
"${P[@]}" -c "update public.companies set settings = settings || '{\"allow_negative_stock\": false}'::jsonb where id = '$TC'" >/dev/null || fail "43 setting"
TGAP5=$(tr_gap)
"${P[@]}" <<'SQL' >/dev/null || fail "43 helpers"
-- an expense by hand of one line, today; the id of its line
create or replace function public.zz_exp(p_code text, p_amount numeric) returns uuid language plpgsql as $$
declare t public.zz_tr%rowtype; i uuid := gen_random_uuid(); d date := (now() at time zone 'Africa/Khartoum')::date; b uuid; e uuid;
begin
  select * into t from public.zz_tr; select branch_id into b from public.warehouses where id = t.w;
  insert into public.journal_entries (id, company_id, branch_id, entry_date, status, source_type, source_id) values (i, t.company, b, d, 'draft', 'manual', i);
  e := private.post_journal(t.company, b, d, 'manual', i, 'مصروف', jsonb_build_array(
    jsonb_build_object('account_id', (select id from public.accounts where company_id = t.company and code = p_code), 'debit', p_amount), jsonb_build_object('account_key', 'opening_balance', 'credit', p_amount)));
  return (select l.id from public.journal_lines l where l.entry_id = e and l.debit > 0);
end $$;
SQL
ed_exp() { "${P[@]}" -c "select public.zz_exp('$1', $2)" | grep -E '^[0-9a-f-]{36}$'; }   # account amount
ed_e() { # invoice, line[:amount] [line[:amount]] ..., RQ42 = its request id, OLD42 = the distribution it replaces
  local v=$1 s="" x; shift
  for x in "$@"; do s="$s${s:+,}jsonb_build_object('journal_line_id','${x%%:*}','basis','quantity'$([[ $x = *:* ]] && echo ",'amount_base',${x##*:}"))"; done
  echo "public.expense_distribution_post('$TC', jsonb_build_object('request_id','${RQ42:-$(uuid)}','invoice_id','$v','sources',jsonb_build_array($s)${OLD42:+,'replaces',jsonb_build_object('distribution_id','$OLD42','reason','سبب')}))"
}
ed_new() { rn_run "$(ed_e "$@") ->> 'id'" | grep -E '^[0-9a-f-]{36}$'; }
ed_cancel_e() { echo "public.expense_distribution_cancel('$TC', '$1', 'سبب', '${2:-$(uuid)}')"; }
ed_rev_e() { echo "public.journal_reverse('$TC', (select entry_id from public.journal_lines where id = '$1'), 'سبب')"; }
ed_state() { "${P[@]}" -c "select coalesce(string_agg(status || ' ' || trim_scale(amount_base), ',' order by number), '-') from private.expense_distributions where invoice_id = '$1'"; }
ed_ties() {
  cl_ties "$1"
  bad=$("${P[@]}" -c "select count(*) from (select s.journal_line_id from private.expense_distribution_sources s join private.expense_distributions d on d.id = s.distribution_id and d.status = 'posted' join public.journal_lines l on l.id = s.journal_line_id
      where s.company_id = '$TC' group by s.journal_line_id, l.debit having sum(s.amount_base) > l.debit) x")
  [ "$bad" = "0" ] || fail "$1: an expense is distributed beyond its amount"
  bad=$("${P[@]}" -c "select count(*) from private.expense_distributions d join private.expense_distribution_sources s on s.distribution_id = d.id join public.journal_entries e on e.id = s.entry_id where d.company_id = '$TC' and d.status = 'posted' and e.status <> 'posted'")
  [ "$bad" = "0" ] || fail "$1: a distribution stands on a reversed expense"
  bad=$("${P[@]}" -c "select count(*) from private.expense_distributions d where d.company_id = '$TC' and (d.amount_base <> d.transit_amount + d.inventory_amount + d.cogs_amount + d.loss_amount
      or d.amount_base <> (select sum(s.amount_base) from private.expense_distribution_sources s where s.distribution_id = d.id)
      or exists (select 1 from private.expense_distribution_sources s where s.distribution_id = d.id and s.amount_base <> (select coalesce(sum(h.amount), 0) from private.expense_distribution_shares h where h.source_id = s.id) and d.loss_amount = 0)
      or (select count(*) from public.journal_entries e where e.company_id = d.company_id and e.source_type = 'expense_distribution' and e.source_id = d.id) <> 1)")
  [ "$bad" = "0" ] || fail "$1: a distribution whose parts, expenses, shares or entry do not meet"
  bad=$("${P[@]}" -c "select count(*) from (select a.code from public.journal_lines l join public.accounts a on a.id = l.account_id where a.company_id = '$TC' and a.import_basis is not null group by a.code
      having sum(l.debit - l.credit) <> coalesce((select sum(x.debit) from public.journal_lines x join public.accounts y on y.id = x.account_id join public.journal_entries e on e.id = x.entry_id where y.company_id = '$TC' and y.code = a.code and e.source_type = 'manual' and e.status = 'posted'), 0)
        - coalesce((select sum(s.amount_base) from private.expense_distribution_sources s join private.expense_distributions d on d.id = s.distribution_id and d.status = 'posted' join public.journal_lines x on x.id = s.journal_line_id join public.accounts y on y.id = x.account_id where y.company_id = '$TC' and y.code = a.code), 0)) x")
  [ "$bad" = "0" ] || fail "$1: an import account is not what is left of its expenses"
  bad=$("${P[@]}" -c "select count(*) from (select branch_id from private.expense_distributions where company_id = '$TC' group by branch_id having max(right(number, 6)::int) <> count(*)) x")
  [ "$bad" = "0" ] || fail "$1: the numbers of the distributions have a gap"
}
# 43a. one expense on two shipments at once: whole and whole, half and half; one request id twice; two expenses of one account
V=$(lt_buy 20 10) || fail "43a purchase"; V2=$(lt_buy 21 10) || fail "43a purchase 2"; E=$(ed_exp 5121 100) || fail "43a expense"
aj_two "$TO" "$(ed_e $V $E:60)" "$TO" "$(ed_e $V2 $E:60)"; tr_one_wins exceeds_remaining "43a"; [ $r1 -eq 0 ] || fail "43a: the first wins"
aj_two "$TO" "$(ed_e $V $E:20)" "$TO" "$(ed_e $V2 $E:20)"; both_go "43a, room for both"; [ "$(ed_state $V)/$(ed_state $V2)" = "posted 60,posted 20/posted 20" ] || fail "43a ($(ed_state $V)/$(ed_state $V2))"
E=$(ed_exp 5121 50) || fail "43a expense 2"; Q42=$(uuid)
aj_two "$TO" "$(RQ42=$Q42 ed_e $V $E)" "$TO" "$(RQ42=$Q42 ed_e $V $E)"; both_go "43a twice"
[ "$(ed_state $V)" = "posted 60,posted 20,posted 50" ] && grep -q '"replayed": true' "$T/t2.out" && ! grep -q '"replayed": true' "$T/t1.out" || fail "43a: one request, one distribution ($(ed_state $V))"
E=$(ed_exp 5122 30) || fail "43a expense 3"; E2=$(ed_exp 5122 40) || fail "43a expense 4"
aj_two "$TO" "$(ed_e $V $E)" "$TO" "$(ed_e $V2 $E2)"; both_go "43a two expenses of one account"; ed_ties "43a"
# 43b. a distribution beside the reversal of its expense, both orders: never both
for o in distribution reversal; do
  V=$(lt_buy 22 10) || fail "43b purchase"; E=$(ed_exp 5123 70) || fail "43b expense"
  if [ $o = distribution ]; then aj_two "$TO" "$(ed_e $V $E)" "$TO" "$(ed_rev_e $E)"; tr_one_wins distributed "43b distribution first"
  else aj_two "$TO" "$(ed_rev_e $E)" "$TO" "$(ed_e $V $E)"; tr_one_wins not_posted "43b reversal first"; fi
  [ $r1 -eq 0 ] || fail "43b: the first wins"; ed_ties "43b $o"
done
# 43c. beside a receipt note (the expense follows the goods), a claim, the cancel of the invoice, a sale of what arrived
for o in distribution note; do
  V=$(lt_buy 23 10) || fail "43c purchase"; E=$(ed_exp 5124 90) || fail "43c expense"
  if [ $o = distribution ]; then aj_two "$TO" "$(ed_e $V $E)" "$TO" "$(lt_note_e $V 10)"; else aj_two "$TO" "$(lt_note_e $V 10)" "$TO" "$(ed_e $V $E)"; fi
  both_go "43c $o beside a note"; [ "$("${P[@]}" -c "select goods_transit + expense_transit from public.purchase_line_costs where line_id = (select id from public.purchase_invoice_lines where invoice_id = '$V')")" = "0.00" ] || fail "43c $o: nothing stays on the way"; ed_ties "43c $o"
done
for o in distribution claim; do
  V=$(lt_buy 24 10) || fail "43c purchase 2"; E=$(ed_exp 5124 90) || fail "43c expense 2"
  if [ $o = distribution ]; then aj_two "$TO" "$(ed_e $V $E)" "$TO" "$(cl_e $V 4)"; else aj_two "$TO" "$(cl_e $V 4)" "$TO" "$(ed_e $V $E)"; fi
  both_go "43c $o beside a claim"; ed_ties "43c claim, $o first"
done
V=$(lt_buy 24 10) || fail "43c purchase 3"; E=$(ed_exp 5124 90) || fail "43c expense 3"
aj_two "$TO" "$(ed_e $V $E)" "$TO" "$(lt_cancel_e $V)"; tr_one_wins has_expenses "43c beside the cancel"; [ $r1 -eq 0 ] || fail "43c: distributed first, the invoice stands"
V=$(lt_buy 24 10) || fail "43c purchase 4"; E=$(ed_exp 5124 90) || fail "43c expense 4"
aj_two "$TO" "$(lt_cancel_e $V)" "$TO" "$(ed_e $V $E)"; tr_one_wins not_posted "43c cancel first"; [ $r1 -eq 0 ] || fail "43c: cancelled first"
for o in distribution sale; do
  V=$(lt_buy 25 10) || fail "43c purchase 5"; lt_note $V 10 >/dev/null || fail "43c note"; S=$(lt_sale 25 10) || fail "43c sale"; E=$(ed_exp 5124 90) || fail "43c expense 5"
  if [ $o = distribution ]; then aj_two "$TO" "$(ed_e $V $E)" "$TO" "$(si_post_e $S)"; else aj_two "$TO" "$(si_post_e $S)" "$TO" "$(ed_e $V $E)"; fi
  both_go "43c $o beside a sale"; [ "$("${P[@]}" -c "select cogs_amount from private.expense_distributions where invoice_id = '$V'")" = "$([ $o = sale ] && echo 90.00 || echo 0.00)" ] || fail "43c $o: sold first, the expense is a cost of goods sold"; ed_ties "43c sale, $o first"
done
# 43d. one cancelled twice, by two requests and by one; an edit beside the cancel, both orders; two edits of one
V=$(lt_buy 26 10) || fail "43d purchase"; E=$(ed_exp 5125 80) || fail "43d expense"; D=$(ed_new $V $E) || fail "43d distribution"
aj_two "$TO" "$(ed_cancel_e $D)" "$TO" "$(ed_cancel_e $D)"; tr_one_wins DOCUMENT_NOT_DRAFT "43d twice"
D=$(ed_new $V $E) || fail "43d distribution 2"; Q42=$(uuid); aj_two "$TO" "$(ed_cancel_e $D $Q42)" "$TO" "$(ed_cancel_e $D $Q42)"; both_go "43d one request"; grep -q '"replayed": true' "$T/t2.out" || fail "43d: the second answer is the first's"
for o in edit cancel edits; do
  D=$(ed_new $V $E) || fail "43d distribution 3"; X="$(OLD42=$D ed_e $V $E:50)"
  case $o in edit) aj_two "$TO" "$X" "$TO" "$(ed_cancel_e $D)" ;; cancel) aj_two "$TO" "$(ed_cancel_e $D)" "$TO" "$X" ;; *) aj_two "$TO" "$X" "$TO" "$(OLD42=$D ed_e $V $E:40)" ;; esac
  tr_one_wins DOCUMENT_NOT_DRAFT "43d $o"; [ $r1 -eq 0 ] || fail "43d $o: the first wins"
  for D in $("${P[@]}" -c "select id from private.expense_distributions where invoice_id = '$V' and status = 'posted'"); do rn_run "$(ed_cancel_e $D)" >/dev/null || fail "43d undo"; done
done
ed_ties "43d"
# 43e. beside the close of the day's period: what was posted first is in it, what comes after is refused
FP=$("${P[@]}" -c "select id from public.fiscal_periods where company_id = '$TC' and (now() at time zone 'Africa/Khartoum')::date between start_date and end_date")
V=$(lt_buy 27 10) || fail "43e purchase"; E=$(ed_exp 5126 60) || fail "43e expense"
aj_two "$TO" "$(ed_e $V $E:30)" "$TO" "public.fiscal_period_close('$TC', '$FP')"; both_go "43e distribution first"
rn_run "public.fiscal_period_reopen('$TC', '$FP', 'سبب')" >/dev/null || fail "43e reopen"
aj_two "$TO" "public.fiscal_period_close('$TC', '$FP')" "$TO" "$(ed_e $V $E)"; tr_one_wins "period_closed\|PERIOD_CLOSED" "43e close first"; [ $r1 -eq 0 ] || fail "43e: the close goes"
rn_run "public.fiscal_period_reopen('$TC', '$FP', 'سبب')" >/dev/null || fail "43e reopen 2"; ed_ties "43e"
# 41i. (T013 PR 5a) a claim that asks for the freight too, beside a distribution on the same shipment. Every expense is committed before its pair starts: one made and distributed in one
# transaction takes the journal's number before the invoice, and that deadlocks by the test's own fault.
"${P[@]}" -c "insert into public.exchange_rates (company_id, currency, rate, effective_at) select company, 'USD', 2500, now() - interval '2 minutes' from public.zz_tr" >/dev/null || fail "41i rate"
SUP41=$PI_SUP
PI_SUP=$(rn_run "public.supplier_upsert('$TC', '{\"name\":\"مورد الاستيراد\",\"currency\":\"USD\"}'::jsonb) ->> 'id'" | grep -E '^[0-9a-f-]{36}$') || fail "41i supplier"
cf_buy() { local v; v=$(lt_buy "$@") && rn_run "public.purchase_import_set('$TC', '$v', '{\"is_import\": true, \"incoterm\": \"CIF\"}'::jsonb)" >/dev/null && echo "$v"; }
cf_e() { cl_e "$@" | sed "s/'outcome'/'includes_expenses',true,'outcome'/"; }   # cl_e, with the freight
cf_state() { "${P[@]}" -c "select coalesce(string_agg(status || ' ' || freight_amount, ',' order by created_at), '-') from public.purchase_claims where invoice_id = '$1'"; }
for o in claim distribution; do
  V=$(cf_buy 27 10) || fail "41i purchase"; E=$(ed_exp 5121 50000) || fail "41i expense"; E2=$(ed_exp 5122 25000) || fail "41i expense 2"; ed_new $V $E >/dev/null || fail "41i distribution"
  if [ $o = claim ]; then aj_two "$TO" "$(cf_e $V 4)" "$TO" "$(ed_e $V $E2)"; else aj_two "$TO" "$(ed_e $V $E2)" "$TO" "$(cf_e $V 4)"; fi
  both_go "41i $o first"; [ "$(cf_state $V)" = "open $([ $o = claim ] && echo 8.00 || echo 12.00)" ] || fail "41i $o first: the claim asks for what was distributed before it ($(cf_state $V))"; ed_ties "41i $o"
done
# 41j. beside the cancel of the distribution it asks for
for o in claim cancel; do
  V=$(cf_buy 27 10) || fail "41j purchase"; E=$(ed_exp 5121 50000) || fail "41j expense"; D=$(ed_new $V $E) || fail "41j distribution"
  if [ $o = claim ]; then aj_two "$TO" "$(cf_e $V 4)" "$TO" "$(ed_cancel_e $D)"; tr_one_wins has_claims "41j claim first"; [ $r1 -eq 0 ] || fail "41j: the first wins"
  else aj_two "$TO" "$(ed_cancel_e $D)" "$TO" "$(cf_e $V 4)"; both_go "41j cancel first"; fi
  [ "$(cf_state $V)" = "open $([ $o = claim ] && echo 8.00 || echo 0.00)" ] || fail "41j $o first ($(cf_state $V))"; ed_ties "41j $o"
done
# 41k. one request twice, accepted
V=$(cf_buy 27 10) || fail "41k purchase"; E=$(ed_exp 5121 50000) || fail "41k expense"; ed_new $V $E >/dev/null || fail "41k distribution"; RQ=$(uuid)
aj_two "$TO" "$(cf_e $V 4 $RQ accepted)" "$TO" "$(cf_e $V 4 $RQ accepted)"; both_go "41k twice"
[ "$(cf_state $V)" = "settled 8.00" ] && grep -q '"replayed": true' "$T/t2.out" || fail "41k: one request, one claim ($(cf_state $V))"; ed_ties "41k"
PI_SUP=$SUP41
echo "ok - 41i-k: a claim with its freight beside a distribution on the same shipment (it asks for what was there before it), beside the cancel of the distribution it asks for (held, or gone without that freight), one request twice: no deadlock, 1144, 1156 and the stock are what they should be"
# 43f. eight sessions at once on three shipments of two items and twelve expenses: distributions of one to three expenses, edits, cancels, reversals, notes and their reversals, claims and their
# cancels, goods returns, price credits, sales. A refusal is right; a deadlock, a waiting too long or any other error is not.
V=$(lt_buy 28 400) || fail "43f purchase"; V2=$(lt_buy 29 400) || fail "43f purchase 2"; V3=$(lt_buy 28 300) || fail "43f purchase 3"
for x in $V $V2 $V3; do lt_note $x 40 >/dev/null || fail "43f note"; done
"${P[@]}" <<SQL >/dev/null || fail "43f fixture"
drop table if exists public.zz_e42, public.zz_v42, public.zz_l42;
create table public.zz_v42 as select unnest(array['$V', '$V2', '$V3']::uuid[]) as id;
create table public.zz_e42 as select public.zz_exp('512' || (i % 4 + 1), 500) as id from generate_series(1, 12) i;
create table public.zz_l42 (op text, state text, said text);
SQL
"${P[@]}" <<'SQL' >/dev/null || fail "43f helper"
create or replace function public.zz_op42() returns void language plpgsql as $$
declare
  c uuid := (select company from public.zz_tr); w uuid := (select z.w from public.zz_tr z); u uuid := (select z.u from public.zz_tr z); inv uuid; l record; d uuid; op text; s jsonb; q uuid := gen_random_uuid(); m text;
begin
  select id into inv from public.zz_v42 order by random() limit 1; select * into l from public.purchase_invoice_lines where invoice_id = inv;
  op := (array['post', 'post', 'post', 'post', 'edit', 'edit', 'cancel', 'cancel', 'reverse', 'note', 'note', 'unnote', 'claim', 'unclaim', 'return', 'credit', 'sale'])[1 + floor(random() * 17)::int];
  begin
    if op in ('post', 'edit') then
      select jsonb_agg(jsonb_build_object('journal_line_id', x.id, 'amount_base', 1 + floor(random() * 6000) / 100, 'basis', (array['quantity', 'value'])[1 + floor(random() * 2)::int])) into s from (select id from public.zz_e42 order by random() limit 1 + floor(random() * 3)::int) x;
      if op = 'edit' then select id into d from private.expense_distributions where invoice_id = inv and status = 'posted' order by random() limit 1; if d is null then return; end if; end if;
      perform public.expense_distribution_post(c, jsonb_build_object('request_id', q, 'invoice_id', inv, 'sources', s) || case when d is null then '{}' else jsonb_build_object('replaces', jsonb_build_object('distribution_id', d, 'reason', 'سبب')) end);
    elsif op = 'cancel' then
      select id into d from private.expense_distributions where invoice_id = inv and status = 'posted' order by random() limit 1; if d is null then return; end if;
      perform public.expense_distribution_cancel(c, d, 'سبب', q);
    elsif op = 'reverse' then       -- and another in its place
      select id into d from public.zz_e42 order by random() limit 1; perform public.journal_reverse(c, (select entry_id from public.journal_lines where id = d), 'سبب');
      update public.zz_e42 set id = public.zz_exp('5122', 500) where id = d;
    elsif op = 'note' then
      perform public.receipt_note_post(c, jsonb_build_object('request_id', q, 'invoice_id', inv, 'warehouse_id', w, 'lines', jsonb_build_array(jsonb_build_object('invoice_line_id', l.id, 'qty', 1 + floor(random() * 5)))));
    elsif op = 'unnote' then
      select id into d from public.receipt_notes where invoice_id = inv and status = 'posted' order by random() limit 1; if d is null then return; end if; perform public.receipt_note_reverse(c, d, 'سبب', q);
    elsif op = 'claim' then
      perform public.purchase_claim_post(c, jsonb_build_object('request_id', q, 'invoice_id', inv, 'outcome', (array['open', 'accepted'])[1 + floor(random() * 2)::int], 'lines', jsonb_build_array(jsonb_build_object('invoice_line_id', l.id, 'qty', 1 + floor(random() * 3), 'reason', 'missing'))));
    elsif op = 'unclaim' then
      select id into d from public.purchase_claims where invoice_id = inv and status <> 'cancelled' order by random() limit 1; if d is null then return; end if; perform public.purchase_claim_cancel(c, d, 'سبب', q);
    elsif op = 'return' then
      perform public.purchase_return_post(c, jsonb_build_object('invoice_id', inv, 'lines', jsonb_build_array(jsonb_build_object('original_line_id', l.id, 'qty', 1))), q);
    elsif op = 'credit' then
      perform public.purchase_return_post(c, jsonb_build_object('invoice_id', inv, 'kind', 'price_credit', 'amount', 1.07), q);
    else
      perform public.sales_invoice_post(c, (public.sales_invoice_save_draft(c, jsonb_build_object('warehouse_id', w, 'lines', jsonb_build_array(jsonb_build_object('item_id', l.item_id, 'qty', 2, 'unit_price', 10)),
        'payments', jsonb_build_array(jsonb_build_object('method', 'cash', 'amount', 20, 'currency', 'SDG')))) ->> 'id')::uuid);
    end if;
    insert into public.zz_l42 values (op, 'ok', null);
  exception when others then get stacked diagnostics m = pg_exception_detail; insert into public.zz_l42 values (op, sqlstate, sqlerrm || ' ' || coalesce(m, '')); end;
end $$;
SQL
S42="${TCLAIMS/, true)/, false)}"
p42=(); for i in 1 2 3 4 5 6 7 8; do
  { echo "$S42"; for n in $(seq "${OPS42:-50}"); do echo "select public.zz_op42();"; done; } | "${P[@]}" >/dev/null 2>"$T/f$i.err" & p42+=($!)
done
for x in "${p42[@]}"; do wait $x || fail "43f: a session stopped: $(cat "$T"/f?.err)"; done
bad=$("${P[@]}" -c "select string_agg(distinct op || ' ' || state || ' ' || said, '; ') from public.zz_l42 where state not in ('ok', 'P0001')"); [ -z "$bad" ] || fail "43f: $bad"
SAID42=$("${P[@]}" -c "select string_agg(op || ' ' || n || '/' || a, ', ' order by op) from (select op, count(*) filter (where state = 'ok') as n, count(*) as a from public.zz_l42 group by op) x")
[ "$("${P[@]}" -c "select count(distinct op) from public.zz_l42 where state = 'ok' and op in ('post', 'edit', 'cancel', 'note', 'sale')")" = "5" ] || fail "43f: the mix did too little ($SAID42)"
ed_ties "43f"
"${P[@]}" -c "update public.companies set settings = settings - 'allow_negative_stock' where id = '$TC'" -c "drop table public.zz_e42, public.zz_v42, public.zz_l42; drop function public.zz_op42(), public.zz_exp(text, numeric)" >/dev/null || fail "43 cleanup"
echo "ok - 43: import expenses from two sessions: one expense on two shipments (never beyond its amount), one request twice (one distribution), beside the reversal of the expense, a receipt note, a claim, the invoice's cancel, a sale, its own cancel and edit, the close of the period; and eight sessions at once ($SAID42): no deadlock, 1144, 1156, the stock and each import account are what they should be, no gap in the numbers"
# ---------------------------------------------------------------- 44. (T013 PR 4b) an import's expense recorded from the window, from two sessions and from eight
"${P[@]}" <<'SQL' >/dev/null || fail "44 fixture"
select set_config('request.jwt.claims', jsonb_build_object('sub', owner, 'role', 'authenticated')::text, false) from public.zz_tr;
create table public.zz_s44 as select (public.supplier_upsert(z.company, jsonb_build_object('name', 'م' || i, 'currency', case when i = 3 then 'USD' else 'SDG' end, 'payment_terms_days', i * 5)) ->> 'id')::uuid as id, i
  from public.zz_tr z, generate_series(1, 3) i;
select public.cash_account_upsert(z.company, jsonb_build_object('name', 'دولار 44', 'kind', 'cash', 'currency', 'USD', 'branch_id', w.branch_id)) from public.zz_tr z join public.warehouses w on w.id = z.w;
insert into public.exchange_rates (company_id, currency, rate, effective_at) select company, 'USD', 2500.55, now() - interval '1 minute' from public.zz_tr;
create table public.zz_l44 (op text, state text, said text);
create function public.zz_box(p_n int) returns uuid language sql stable as $$ select c.id from public.cash_accounts c join public.zz_tr z on z.company = c.company_id join public.warehouses w on w.id = z.w and w.branch_id = c.branch_id
  where c.is_active and c.kind = 'cash' and c.currency = case when p_n = 3 then 'USD' else 'SDG' end order by c.created_at, c.id limit 1 $$;
-- p_n 3 is the dollar supplier; p_box: paid from the box of that currency instead
create function public.zz_bill(p_code text, p_amount numeric, p_n int, p_req uuid, p_box boolean default false) returns jsonb language sql volatile as $$
  select public.import_expense_post(z.company, jsonb_build_object('request_id', p_req, 'account_id', (select id from public.accounts where company_id = z.company and code = p_code), 'amount', p_amount, 'currency', case when p_n = 3 then 'USD' else 'SDG' end,
    'payee', case when p_box then jsonb_build_object('type', 'cash', 'cash_account_id', public.zz_box(p_n)) else jsonb_build_object('type', 'supplier', 'supplier_id', s.id, 'branch_id', w.branch_id) end))
    from public.zz_tr z join public.warehouses w on w.id = z.w join public.zz_s44 s on s.i = p_n $$;
create function public.zz_pay(p_amount numeric, p_n int, p_line uuid default null, p_box int default null) returns jsonb language sql volatile as $$
  select public.supplier_payment_post(z.company, jsonb_build_object('request_id', gen_random_uuid(), 'supplier_id', s.id, 'cash_account_id', public.zz_box(coalesce(p_box, p_n)), 'amount', p_amount)
    || case when p_line is null then '{}' else jsonb_build_object('allocations', jsonb_build_array(jsonb_build_object('document_type', 'supplier_credit', 'document_id', p_line, 'amount', p_amount))) end) from public.zz_tr z join public.zz_s44 s on s.i = p_n $$;
SQL
ie_e() { echo "public.zz_bill('$1', $2, $3, '${4:-$(uuid)}'${5:+, $5})"; }   # account amount supplier [request id] [true = from the box]
ie_new() { rn_run "$(ie_e "$@") #>> '{document,id}'" | grep -E '^[0-9a-f-]{36}$'; }
ie_line() { "${P[@]}" -c "select l.id from public.journal_lines l join public.purchase_expenses b on b.journal_entry_id = l.entry_id where b.id = '$1' and $([ "$2" = owed ] && echo "l.party_id is not null" || echo "l.account_id = b.account_id")"; }   # bill owed|cost
ie_cancel_e() { echo "public.import_expense_cancel('$TC', '$1', 'سبب', '${2:-$(uuid)}')"; }
ie_pay_e() { echo "public.zz_pay($2, $1, nullif('${3:-}', '')::uuid)"; }   # supplier amount [line]
ie_ties() {
  bad=$("${P[@]}" -c "select string_agg(b.number, ',') from public.purchase_expenses b join public.journal_lines l on l.entry_id = b.journal_entry_id and l.party_id is not null join public.journal_entries e on e.id = b.journal_entry_id
      left join private.supplier_open_items('$TC') o on o.doc_id = l.id cross join lateral (select private.document_allocated(b.company_id, 'supplier_credit', l.id) as paid) p where b.company_id = '$TC'
      and ((b.status = 'posted') <> (e.status = 'posted') or p.paid + coalesce(o.owed, 0) > b.amount + b.tax_amount or b.status = 'cancelled' and (p.paid > 0 or exists (select 1 from private.expense_distribution_sources s
        join private.expense_distributions d on d.id = s.distribution_id and d.status = 'posted' where s.entry_id = e.id)))")
  [ -z "$bad" ] || fail "$1: a bill is paid and owed above itself, or was cancelled under what stands on it ($bad)"
  # money that no document took (a payment cancelled while the next one was being posted) stays on his account and pays the oldest debt: so of a supplier, not of a bill
  bad=$("${P[@]}" -c "select string_agg(s.i || ': ' || q.owed || ' / ' || l.bal, ', ') from public.zz_s44 s cross join lateral (select coalesce(sum(case o.kind when 'advance' then - o.owed else o.owed end), 0) as owed from private.supplier_open_items('$TC', s.id) o) q
      cross join lateral (select coalesce(sum(case when s.i < 3 then l.credit - l.debit when l.currency = 'USD' then sign(l.credit - l.debit) * l.amount_currency else 0 end), 0) as bal from public.journal_lines l where l.company_id = '$TC' and l.party_id = s.id) l where q.owed <> l.bal")
  [ -z "$bad" ] || fail "$1: what the list says he is owed is not his account ($bad)"
  bad=$("${P[@]}" -c "select count(*) from (select branch_id from public.purchase_expenses where company_id = '$TC' group by branch_id having max(right(number, 6)::int) <> count(*)) x")
  [ "$bad" = "0" ] || fail "$1: the numbers of the bills have a gap"
  bad=$("${P[@]}" -c "select count(*) from (select a.code from public.journal_lines l join public.accounts a on a.id = l.account_id where a.company_id = '$TC' and a.import_basis is not null group by a.code
      having sum(l.debit - l.credit) <> coalesce((select sum(x.debit) from public.journal_lines x join public.accounts y on y.id = x.account_id join public.journal_entries e on e.id = x.entry_id where y.company_id = '$TC' and y.code = a.code and e.source_type in ('manual', 'voucher', 'purchase_expense') and e.status = 'posted'), 0)
        - coalesce((select sum(s.amount_base) from private.expense_distribution_sources s join private.expense_distributions d on d.id = s.distribution_id and d.status = 'posted' join public.journal_lines x on x.id = s.journal_line_id join public.accounts y on y.id = x.account_id where y.company_id = '$TC' and y.code = a.code), 0)) x")
  [ "$bad" = "0" ] || fail "$1: an import account is not what is left of its expenses"
}
# 44a. the cancel of a bill beside its distribution, and 44b. beside a payment that names it, both orders: never both
V=$(lt_buy 20 10) || fail "44 purchase"
for o in cancel distribution; do
  B=$(ie_new 5123 70 1) || fail "44a bill"; X="$(ed_e $V $(ie_line $B cost))"
  if [ $o = cancel ]; then aj_two "$TO" "$(ie_cancel_e $B)" "$TO" "$X"; tr_one_wins not_posted "44a cancel first"; else aj_two "$TO" "$X" "$TO" "$(ie_cancel_e $B)"; tr_one_wins distributed "44a distribution first"; fi
  [ $r1 -eq 0 ] || fail "44a $o: the first wins"; ie_ties "44a $o"
done
for o in cancel payment; do
  B=$(ie_new 5123 80 2) || fail "44b bill"; X="$(ie_pay_e 2 80 $(ie_line $B owed))"
  if [ $o = cancel ]; then aj_two "$TO" "$(ie_cancel_e $B)" "$TO" "$X"; tr_one_wins not_found "44b cancel first"; else aj_two "$TO" "$X" "$TO" "$(ie_cancel_e $B)"; tr_one_wins has_settlements "44b payment first"; fi
  [ $r1 -eq 0 ] || fail "44b $o: the first wins"; ie_ties "44b $o"
done
# 44c. one request twice: one bill, one voucher, one cancel
for o in "" true; do Q=$(uuid)
  aj_two "$TO" "$(ie_e 5122 90 1 $Q $o)" "$TO" "$(ie_e 5122 90 1 $Q $o)"; both_go "44c ${o:-bill}"; grep -q '"replayed": true' "$T/t2.out" && ! grep -q '"replayed": true' "$T/t1.out" || fail "44c: the second answer is the first's"
  [ "$("${P[@]}" -c "select (select count(*) from public.purchase_expenses where client_request_id = '$Q') || '/' || (select count(*) from public.vouchers where client_request_id = '$Q')")" = "$([ -n "$o" ] && echo 0/1 || echo 1/0)" ] || fail "44c: one request, one document"
done
B=$(ie_new 5122 15 1) || fail "44c bill"; Q=$(uuid); aj_two "$TO" "$(ie_cancel_e $B $Q)" "$TO" "$(ie_cancel_e $B $Q)"; both_go "44c cancel"; grep -q '"replayed": true' "$T/t2.out" || fail "44c: one cancel"; ie_ties "44c"
# 44d. an account taken out of the import accounts beside a bill on it: one of the two is refused
ACC=$("${P[@]}" -c "select id from public.accounts where company_id = '$TC' and code = '5129'"); OUT="public.import_account_set('$TC', '$ACC', null)"
aj_two "$TO" "$OUT" "$TO" "$(ie_e 5129 10 1)"; tr_one_wins not_import_account "44d out first"; [ $r1 -eq 0 ] || fail "44d: taken out first"
rn_run "public.import_account_set('$TC', '$ACC', 'value')" >/dev/null || fail "44d back"
aj_two "$TO" "$(ie_e 5129 10 1)" "$TO" "$OUT"; tr_one_wins has_entries "44d bill first"; [ $r1 -eq 0 ] || fail "44d: the bill first"; ie_ties "44d"
# 44e. two payments of the last of one bill: paid once
B=$(ie_new 5124 120 2) || fail "44e bill"; L=$(ie_line $B owed); rn_run "$(ie_pay_e 2 50 $L)" >/dev/null || fail "44e first part"
aj_two "$TO" "$(ie_pay_e 2 70 $L)" "$TO" "$(ie_pay_e 2 70 $L)"; tr_one_wins exceeds_open "44e"; [ $r1 -eq 0 ] || fail "44e: the first wins"; ie_ties "44e"
# 44f. a bill beside the close of its period
aj_two "$TO" "$(ie_e 5126 11 1)" "$TO" "public.fiscal_period_close('$TC', '$FP')"; both_go "44f bill first"
rn_run "public.fiscal_period_reopen('$TC', '$FP', 'سبب')" >/dev/null || fail "44f reopen"
aj_two "$TO" "public.fiscal_period_close('$TC', '$FP')" "$TO" "$(ie_e 5126 12 1)"; tr_one_wins "period_closed\|PERIOD_CLOSED" "44f close first"; [ $r1 -eq 0 ] || fail "44f: the close goes"
rn_run "public.fiscal_period_reopen('$TC', '$FP', 'سبب')" >/dev/null || fail "44f reopen 2"; ie_ties "44f"
# 44g. eight sessions at once: bills, paid expenses, distributions, edits, payments of both currencies, and the cancel of each. A refusal is right; a deadlock or any other error is not
V2=$(lt_buy 21 400) || fail "44g purchase"
"${P[@]}" <<SQL >/dev/null || fail "44g helper"
create table public.zz_v44 as select unnest(array['$V', '$V2']::uuid[]) as id;
SQL
"${P[@]}" <<'SQL' >/dev/null || fail "44g helper"
create function public.zz_op44() returns void language plpgsql as $$
declare c uuid := (select company from public.zz_tr); op text; d uuid; n int := 1 + floor(random() * 3)::int; inv uuid; x numeric; l uuid; m text;
begin
  op := (array['bill', 'bill', 'bill', 'bill', 'paid', 'pay', 'pay', 'pay', 'name', 'name', 'spread', 'spread', 'spread', 'edit', 'unspread', 'unbill', 'unbill', 'unpay', 'unpaid', 'read'])[1 + floor(random() * 20)::int]; select id into inv from public.zz_v44 order by random() limit 1;
  begin
    if op in ('bill', 'paid') then perform public.zz_bill('512' || (array[0, 2, 3, 6])[1 + floor(random() * 4)::int], (1 + floor(random() * 9000) / 100)::numeric, n, gen_random_uuid(), op = 'paid');
    elsif op = 'pay' then
      select coalesce(sum(o.owed), 0) into x from private.supplier_open_items(c, (select id from public.zz_s44 where i = n)) o; if x = 0 then return; end if; x := greatest(round(x / 2, 2), 0.01);
      if n = 3 and random() < 0.5 then perform public.zz_pay(round(x * 2500.55, 2), 3, null, 1); else perform public.zz_pay(x, n); end if;
    elsif op = 'name' then
      select o.doc_id, o.owed into l, x from private.supplier_open_items(c, (select id from public.zz_s44 where i = n)) o where o.owed > 0 order by random() limit 1; if l is null then return; end if; perform public.zz_pay(x, n, l);
    elsif op in ('spread', 'edit') then
      select j.id into l from public.journal_lines j join public.accounts a on a.id = j.account_id and a.import_basis is not null join public.journal_entries e on e.id = j.entry_id where j.company_id = c and e.source_type in ('purchase_expense', 'voucher') and j.debit > 0 order by random() limit 1;
      if op = 'edit' then select id into d from private.expense_distributions where invoice_id = inv and status = 'posted' order by random() limit 1; if d is null then return; end if; end if;
      perform public.expense_distribution_post(c, jsonb_build_object('request_id', gen_random_uuid(), 'invoice_id', inv, 'sources', jsonb_build_array(jsonb_build_object('journal_line_id', l, 'basis', 'quantity', 'amount_base', 0.5)))
        || case when d is null then '{}' else jsonb_build_object('replaces', jsonb_build_object('distribution_id', d, 'reason', 'سبب')) end);
    elsif op = 'unspread' then select id into d from private.expense_distributions where invoice_id = inv and status = 'posted' order by random() limit 1; if d is null then return; end if; perform public.expense_distribution_cancel(c, d, 'سبب', gen_random_uuid());
    elsif op = 'unbill' then select id into d from public.purchase_expenses where company_id = c and status = 'posted' order by random() limit 1; if d is null then return; end if; perform public.import_expense_cancel(c, d, 'سبب', gen_random_uuid());
    elsif op in ('unpay', 'unpaid') then
      select id into d from public.vouchers where company_id = c and status = 'posted' and case op when 'unpay' then type = 'payment' and party_id in (select id from public.zz_s44) else type = 'expense' and counter_account_id in (select id from public.accounts where import_basis is not null) end order by random() limit 1;
      if d is null then return; end if; perform public.voucher_cancel(c, d, 'سبب');
    else perform public.report_unallocated_import_expenses(c); perform public.report_ap_aging(c); end if;
    insert into public.zz_l44 values (op, 'ok', null);
  exception when others then get stacked diagnostics m = pg_exception_detail; insert into public.zz_l44 values (op, sqlstate, sqlerrm || ' ' || coalesce(m, '')); end;
end $$;
SQL
S44="${TCLAIMS/, true)/, false)}"
p44=(); for i in 1 2 3 4 5 6 7 8; do { echo "$S44"; for n in $(seq "${OPS44:-32}"); do echo "select public.zz_op44();"; done; } | "${P[@]}" >/dev/null 2>"$T/g$i.err" & p44+=($!); done
for x in "${p44[@]}"; do wait $x || fail "44g: a session stopped: $(cat "$T"/g?.err)"; done
bad=$("${P[@]}" -c "select string_agg(distinct op || ' ' || state || ' ' || said, '; ') from public.zz_l44 where state not in ('ok', 'P0001')"); [ -z "$bad" ] || fail "44g: $bad"
SAID44=$("${P[@]}" -c "select string_agg(op || ' ' || n || '/' || a, ', ' order by op) from (select op, count(*) filter (where state = 'ok') as n, count(*) as a from public.zz_l44 group by op) x")
[ "$("${P[@]}" -c "select count(distinct op) from public.zz_l44 where state = 'ok' and op in ('bill', 'paid', 'pay', 'name', 'spread', 'unbill')")" = "6" ] || fail "44g: the mix did too little ($SAID44)"
ie_ties "44g"
"${P[@]}" -c "drop table public.zz_s44, public.zz_l44, public.zz_v44; drop function public.zz_op44(), public.zz_bill(text, numeric, int, uuid, boolean), public.zz_pay(numeric, int, uuid, int), public.zz_box(int)" >/dev/null || fail "44 cleanup"
echo "ok - 44: an import's expense recorded from two sessions: a bill's cancel beside its distribution and its payment, one request twice (one bill, one voucher, one cancel), its account taken out, two payments of its last part, the close of its period; and eight sessions at once ($SAID44): no deadlock, no bill paid above itself or cancelled under what stands on it, no gap in the numbers"
echo "ok - pairs: $AJ_PAIRS by aj_two, in $AJ_WAITED of them the second session waited for the first"
