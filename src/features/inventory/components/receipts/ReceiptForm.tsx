"use client";

import { useLocale, useTranslations } from "next-intl";
import { useRouter } from "next/navigation";
import { useEffect, useEffectEvent, useRef, useState, useSyncExternalStore } from "react";
import type { FormEvent } from "react";
import { Alert, ErrorAlert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { DataTable } from "@/components/ui/DataTable";
import { DateInput } from "@/components/ui/DateInput";
import { Form } from "@/components/ui/Form";
import { FreshForm, useFormCreated } from "@/components/ui/FreshForm";
import { LeaveGuard } from "@/components/ui/LeaveGuard";
import { SearchSelect } from "@/components/ui/SearchSelect";
import { CellInput, Select, TextInput } from "@/components/ui/inputs";
import { Actions, Row, Stack, StickyBar } from "@/components/ui/layout";
import { lazyRetry } from "@/components/ui/lazy-retry";
import { Text } from "@/components/ui/text";
import { holdUnanswered } from "@/lib/actions/closed-watch";
import { isStaleActionError } from "@/lib/actions/stale-action";
import { recordedIn, requestConflict } from "@/lib/actions/recorded-read";
import type { Recorded } from "@/lib/actions/recorded-read";
import type { ActionResult } from "@/lib/actions/result";
import { carryBranch } from "@/lib/branch/current-branch";
import { useErrorState } from "@/lib/hooks/useErrorState";
import { useFocusRefresh } from "@/lib/hooks/useFocusRefresh";
import { useNotify } from "@/lib/hooks/useNotify";
import { useDocumentRequestId } from "@/lib/hooks/useRequestId";
import { useSettledRefresh } from "@/lib/hooks/useSettledRefresh";
import { useUiMessages } from "@/lib/hooks/useUiMessages";
import { browserStore, dropPending, heldId, hold, keepPending, keptKeys, release, tabStore } from "@/lib/inventory/pending-receipt";
import { askKeptHere, watchKept } from "@/lib/inventory/request-note";
import { choose, hasRest, judges, NO_RIGHT, openForm, reread, setParts } from "@/lib/inventory/receive-form";
import { receiptHref, receiptParts, receiptsHref, restIn } from "@/lib/inventory/receipts";
import type { ReceiptPart } from "@/lib/inventory/receipts";
import type { PriceSuggestion } from "@/types/purchases";
import type { ReceiptLine, ReceiptLoad, ReceiptNoteInput, RequestNote } from "@/types/receipt";
import { postReceiptAction } from "../../actions";
import { NO_ERRORS } from "../stock/doc-errors";
import type { DocErrors } from "../stock/doc-errors";
import { fmtIsoDate, fmtNum, nameOf, unbroken } from "../stock/stock-format";
import { receiptErrorsOf } from "./receipt-errors";

const never = () => () => {};
/** another tab of the browser kept or judged a request */
const onStorage = (tell: () => void) => { window.addEventListener("storage", tell); return () => window.removeEventListener("storage", tell); };
/** what the press met is said at the top of the form, and the press was at its foot */
const intoView = (el: HTMLElement | null) => el?.scrollIntoView({ block: "center" });
const PriceSuggestions = lazyRetry(() => import("@/features/purchases/components/PriceSuggestions").then((m) => m.PriceSuggestions));

/**
 * «استلم» (T013): what arrived of ONE warehouse of a purchase now, against a numbered note. Each line starts at all that is left of it; a line may arrive in several
 * units and batches. The server judges under the invoice's lock (the rest, the dates, the period) and says it on its line. What a colleague received meanwhile is read
 * again when the page gets the focus back and after a refusal: what is left follows it, and no quantity on the screen, nor the warehouse (receive-form.ts).
 * A press sends what the screen shows. While its answer is awaited, or was lost, the form stands still, and the next press sends the SAME request again: the server gives
 * back the note it had made. Only an answer that judges the request ends that: not one that says the session is over (the sign-in opens in another tab, and the page
 * stays: it is not read again either, which would leave for the sign-in). The request is kept in the tab as well (pending-receipt.ts), for the person who pressed: a page drawn again, reloaded or left comes
 * back to it. So one intention is one note. It can be let go once the server proves that no note was made of it (P2-20), and its id stays
 * with the next request of this place, here and in the browser's other tabs (P2-21): should it arrive after all, the database makes one note of the two. When the id turns out
 * to have made a note of other content, the form locks until the person starts anew. Nothing that locks, warns or names a note is a late part of the page. No price is on this screen before the note, nor in what it was given; after it, the new sale prices for who may change them.
 */
function ReceiptFormBody({ companyId, load, today, userId, warehouseId: asked, closed = null, prices, preview }: {
  companyId: string; load: ReceiptLoad; /** the company's day, from the server */ today: string; /** who is signed in; absent in design previews: nothing is kept and nothing read again */ userId?: string; /** the warehouse the way here named */ warehouseId?: string | null;
  /** why nothing is received of it now, in words (it is cancelled, all of it came) */ closed?: string | null;
  /** who may change sale prices sees what the arrival did to the costs (the server gives it to who sees costs alone) */ prices?: { canEdit: boolean; usdRate: string | null } | null;
  /** design previews only: the refusal shown at first */ preview?: ActionResult<never>;
}) {
  const t = useTranslations("inventory.receipts");
  const te = useTranslations("errors");
  const tr = useTranslations("inventory.receipts.errors");
  const locale = useLocale();
  const ui = useUiMessages();
  const router = useRouter();
  const notify = useNotify();
  const created = useFormCreated();
  const { refresh } = useSettledRefresh();
  const requestIds = useDocumentRequestId();
  const inFlight = useRef(false);
  /** the last answer judged nothing (the session is over, no right to ask): reading the page again would throw it away with what is typed */
  const unjudged = useRef(false);
  const nextKey = useRef(0);
  const [pending, setPending] = useState(false);
  const [form, setForm] = useState(() => openForm(load, asked));
  /** the read of the page the form has taken in */
  const [taken, setTaken] = useState(load);
  /** a request whose answer was lost: it goes again as it was, before anything else can change */
  const [lost, setLost] = useState<ReceiptNoteInput | null>(null);
  const [touched, setTouched] = useState(false);
  const [date, setDate] = useState(today);
  const [deliveredBy, setDeliveredBy] = useState("");
  const [notes, setNotes] = useState("");
  const [done, setDone] = useState<{ id: string; number: string; suggestions: PriceSuggestion[] } | null>(null);
  const [problem, setProblem] = useErrorState<string | null>(null);
  /** an earlier attempt of ANOTHER member in this tab may have been recorded */
  const [other, setOther] = useState(false);
  /** the last press met it, and it stands until another one goes: a different member is signed in; the request another tab sent was recorded, and this one did not go */
  const [met, setMet] = useState<"switched" | Recorded | null>(null);
  /** what the server says became of the lost request: its note, null = there is none, undefined = not known */
  const [found, setFound] = useState<RequestNote | null | undefined>(undefined);
  const [dropping, setDropping] = useState(false);
  /** the last press recorded nothing: its request had made this note (null = it could not be read) with other content. The form is locked until the person starts anew */
  const [conflict, setConflict] = useState<{ note: Recorded | null } | null>(null);
  /** the id of the next request, by warehouse: it stays until an answer names or makes its note, through refusals and a request that was let go */
  const [ids, setIds] = useState<Record<string, string>>({});
  const newId = () => { requestIds.startOver(); return requestIds.get(); };
  const setId = (at: string, id: string | null) => setIds((all) => Object.fromEntries([...Object.entries(all).filter(([w]) => w !== at), ...(id ? [[at, id]] : [])]));
  /** the form belonged to a member who is not signed in any more, or its request was let go: it opens anew, on `at`, with the next read of the page */
  const [reopen, setReopen] = useState<{ at: string | null | undefined } | null>(null);
  /** the tab's storage was looked in for a kept request (after the first draw, which is the server's) */
  const [looked, setLooked] = useState(false);
  /** something is kept there: the form stands still until it is read. `picked`: the person chose this warehouse now */
  const [reading, setReading] = useState<{ id: string | null; picked: boolean } | null>(null);
  /** it could not be read; the next press tries again */
  const [unread, setUnread] = useState(false);
  const inBrowser = useSyncExternalStore(never, () => true, () => false);
  const kept = (warehouseId: string | null) => !!userId && keptKeys(tabStore(), { companyId, invoiceId: load.invoiceId, warehouseId }).length > 0;
  function fill(b: Partial<ReceiptNoteInput>) { setDate(b.noteDate ?? today); setDeliveredBy(b.deliveredBy ?? ""); setNotes(b.notes ?? ""); }
  const bringBack = useEffectEvent(({ findPending, restored }: typeof import("@/lib/inventory/kept-receipt")) => {
    const { id, picked } = reading!;
    const { mine, others } = findPending(tabStore(), { companyId, invoiceId: load.invoiceId, warehouseId: id, userId: userId! });
    if (others) setOther(true);
    // what was refused before anything was done is only typed: not over what was typed since
    const was = mine && (mine.lost || !picked) ? restored(taken, mine.body, mine.lost ? { nameAr: t("form.gone"), nameEn: t("form.gone") } : null) : null;
    if (mine && was) {
      setForm(was);
      setTouched(true);
      fill(mine.body);
      if (mine.lost) { setLost(mine.body); setId(mine.body.warehouseId, mine.body.requestId); }
    } else if (picked) setForm((f) => choose(f, taken, id!));
    setReading(null);
  });
  const notRead = useEffectEvent(() => { setUnread(true); setProblem(te("network")); });
  useEffect(() => {
    if (!reading) return;
    let here = true;
    import("@/lib/inventory/kept-receipt").then((m) => { if (here) bringBack(m); }, () => { if (here) notRead(); });
    return () => { here = false; };
  }, [reading]);
  if (load !== taken && !pending && !lost) {
    setTaken(load);
    setForm(reopen ? openForm(load, reopen.at) : reread(form, load));
    if (reopen) { setReopen(null); setLooked(false); }
  } else if (inBrowser && userId && !looked) {
    setLooked(true);
    if (kept(asked ?? null)) setReading({ id: asked ?? null, picked: false });
  }
  const still = pending || lost !== null || conflict !== null || reopen !== null || reading !== null;
  const place = { companyId, invoiceId: load.invoiceId, warehouseId: form.chosen, userId: userId ?? "" };
  const held = useSyncExternalStore(onStorage, () => (userId ? heldId(browserStore(), place) : null), () => null);
  const warehouse = form.chosen ? form.opened[form.chosen] : undefined;
  const lines = warehouse?.lines ?? [];
  /** goods are left here, and the purchase is in force; a request on its way is about what the screen shows, whatever happened since */
  const usable = !!warehouse && (still || (hasRest(warehouse) && taken.status === "posted"));
  const others = taken.status === "posted" ? taken.warehouses.filter((w) => w.warehouseId !== form.chosen) : [];
  const all = [...Object.values(form.opened), ...taken.warehouses].flatMap((w) => w.lines);
  const partsOf = (l: ReceiptLine) => warehouse!.parts[l.invoiceLineId];
  const say = (res: ActionResult<unknown>, sent: string[]) => receiptErrorsOf(tr, te, res, { today, item: (id) => { const l = all.find((x) => x.itemId === id); return l && nameOf(l, locale); },
    line: (n) => { const l = all.find((x) => x.invoiceLineId === sent[n - 1]); return l && nameOf(l, locale); } });
  const [errors, setErrors] = useErrorState<DocErrors>(() => (preview ? say(preview, lines.map((l) => l.invoiceLineId)) : NO_ERRORS));
  /** what the last press was refused with: it stays until the person closes it or sends again, though the line it names may be done by now */
  const [refusal, setRefusal] = useErrorState<{ text: string; of: ActionResult<unknown> } | null>(null);
  /** the lines as sent with the last refusal: an error names the n-th of them */
  const [sent, setSent] = useState<string[]>(() => (preview ? lines.map((l) => l.invoiceLineId) : []));
  const [checked, setChecked] = useState(false);
  const noRight = refusal && !refusal.of.ok && NO_RIGHT.includes(refusal.of.code) ? refusal.of.code : null;
  const read = lines.map((l) => ({ l, r: receiptParts(l, partsOf(l)) }));
  const typed = touched || lost !== null || deliveredBy.trim() !== "" || notes.trim() !== "";

  // a colleague may have received some of it meanwhile. Not while an answer is awaited or was lost: what was sent stays on the screen
  const figures = useFocusRefresh(() => !!userId && !inFlight.current && !unjudged.current && !lost && !conflict && !done && !preview, () => { unjudged.current = true; }, taken);
  // while it may have been recorded, the dialog of a closed session does not say that nothing was
  const unsure = lost !== null;
  useEffect(() => (unsure ? holdUnanswered() : undefined), [unsure]);

  // whether it was recorded: only then, or when it was not, can more be said than «maybe»
  useEffect(() => {
    if (!lost || !userId || pending) return;
    return watchKept(lost, setFound);
    // `held`: another tab had this id judged since
  }, [lost, userId, pending, held]);
  const stopAsking = useRef(() => {});
  useEffect(() => () => stopAsking.current(), []);
  const ask = (at: { companyId: string; invoiceId: string; requestId: string }) => askKeptHere(at, (stop) => { stopAsking.current = stop; });
  /** the form opens on what is left of the warehouse, once the page is read again */
  function openAnew(at: string, said: string) {
    notify.success(said);
    setLost(null); setFound(undefined); setConflict(null); setRefusal(null); setTouched(false); fill({}); setSent([]); setChecked(false);
    setReopen({ at });
    unjudged.current = false;
    refresh();
  }
  /** «تجاهل الطلب المحفوظ»: asked again at the press, and only a request without a note is let go */
  async function drop() {
    if (inFlight.current || !lost) return;
    edited();
    inFlight.current = true;
    setDropping(true);
    const was = await ask(lost);
    inFlight.current = false;
    setDropping(false);
    if (was !== null) return was ? setFound(was) : setProblem(t("form.dropUnproven"));
    dropPending(tabStore(), lost);
    hold(browserStore(), lost); // it may still be on its way
    setId(lost.warehouseId, lost.requestId);
    openAnew(lost.warehouseId, t("form.dropped"));
  }

  function edited() { setErrors(NO_ERRORS); setProblem(null); }
  const change = (l: ReceiptLine, by: (parts: ReceiptPart[]) => ReceiptPart[]) => { edited(); setTouched(true); setForm((f) => setParts(f, f.chosen!, l.invoiceLineId, by)); };
  const edit = (l: ReceiptLine, key: string, next: Partial<ReceiptPart>) => change(l, (ps) => ps.map((p) => (p.key === key ? { ...p, ...next } : p)));
  /** another unit: all that is left stays all that is left, a quantity typed by hand stays as typed */
  const changeUnit = (l: ReceiptLine, p: ReceiptPart, unitId: string) => edit(l, p.key, { unitId, ...(p.qty !== "" && p.qty === restIn(l, p.unitId) ? { qty: restIn(l, unitId) } : {}) });
  const addPart = (l: ReceiptLine) => { const key = `n${++nextKey.current}`; change(l, (ps) => [...ps, { key, unitId: l.unitId, qty: "", batchNo: "", expiryDate: "" }]); };
  const dropPart = (l: ReceiptLine, key: string) => change(l, (ps) => ps.filter((p) => p.key !== key));
  function pick(id: string) {
    edited(); setSent([]); setChecked(false); setConflict(null);
    if (kept(id)) setReading({ id, picked: true }); // nothing else goes to this warehouse before a request kept for it is judged
    else setForm((f) => choose(f, taken, id));
  }
  const unitName = (l: ReceiptLine, id: string) => { const u = l.units.find((x) => x.unitId === id); return u ? nameOf(u, locale) : ""; };
  const lineError = (l: ReceiptLine) => {
    if (lost) return undefined; // what was sent is not judged by what is left since
    const r = read.find((x) => x.l === l)!.r;
    // a batch not written yet is said when the person sends, not while the page opens
    if (r === "invalid" || r === "over" || r === "twice" || (r === "batch" && checked)) return r === "over" ? l.remainingBase === "0" ? t("form.lineDone") : t("form.over", { remaining: `${fmtNum(l.remaining)} ${unitName(l, l.unitId)}` }) : t(`form.${r}`);
    const said = sent.flatMap((id, i) => (id === l.invoiceLineId && errors.lines[i + 1] ? [errors.lines[i + 1]] : []));
    return said.length > 0 ? [...new Set(said)].join(" · ") : undefined;
  };

  async function submit(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    if (inFlight.current || conflict) return;
    if (reopen || (!lost && (!warehouse || !usable))) return;
    edited();
    if (reading) { setUnread(false); return setReading({ ...reading }); } // it could not be read: nothing else goes before it is
    setRefusal(null);
    let body = lost;
    if (!body) {
      setChecked(true);
      if (read.some((x) => typeof x.r === "string")) return setProblem(t("form.fix"));
      const lines = read.flatMap((x) => (typeof x.r === "string" ? [] : x.r));
      if (lines.length === 0) return setProblem(t("form.none"));
      if (!date) return setErrors({ ...NO_ERRORS, fields: { doc_date: tr("note_date.required") } });
      body = { companyId, requestId: ids[warehouse!.warehouseId] ?? newId(), invoiceId: load.invoiceId, warehouseId: warehouse!.warehouseId, by: userId, noteDate: date, deliveredBy, notes, lines };
    }
    const going = body.lines, store = userId ? tabStore() : null, tabs = userId ? browserStore() : null;
    inFlight.current = true;
    setPending(true);
    setMet(null);
    // sent before under this id, from another tab or in a request that was let go: if it was recorded, this press adds nothing to it unasked
    const before = lost ? null : heldId(tabs, place);
    if (before) {
      const was = await ask({ ...body, requestId: before });
      if (was) {
        release(tabs, { ...body, requestId: before });
        setId(body.warehouseId, null);
        setMet(was);
        inFlight.current = false;
        setPending(false);
        return refresh();
      }
      body = { ...body, requestId: before };
    }
    const at = body.warehouseId;
    setId(at, body.requestId);
    // before it goes: the page may not be there when the answer comes
    keepPending(store, { body, lost: true });
    hold(tabs, body);
    setFound(undefined);
    /** nothing was done with this press; an earlier one under its id may still have no answer */
    const undone = () => { if (!lost && !before) release(tabs, body!); };
    try {
      const res = await postReceiptAction(body);
      const reason = res.ok ? null : (res.detail as { reason?: unknown } | undefined)?.reason;
      // the server had no answer from the database: as lost as one that did not reach the page
      if (reason === "network") throw new Error("lost");
      if (reason === "other_user") {
        // another member signed in since: nothing goes in one's name for the other. A request that may be recorded waits in the tab for its own; what was only typed stays here
        if (lost) {
          setLost(null); setOther(true); setReopen({ at: asked }); setTouched(false); fill({});
        } else {
          dropPending(store, body);
          undone();
          setMet("switched"); // on the page: the notes of the member before leave with them
        }
        setIds({});
        unjudged.current = false;
        inFlight.current = false;
        setPending(false);
        return refresh();
      }
      const judged = judges(res);
      unjudged.current = !judged;
      if (judged) { dropPending(store, body); release(tabs, body); setLost(null); } else if (!lost) { keepPending(store, { body, lost: false }); undone(); }
      if (res.ok) {
        setId(at, null);
        created(); // the note exists: receiving this purchase opens on what is left next time
        const doc = { id: res.data.id, label: res.data.number, href: carryBranch(receiptHref(companyId, res.data.id), window.location.search) };
        notify.success(t("note.saved"), { doc });
        notify.warnings(res.warnings.map((w) => {
          const d = (w.detail ?? {}) as { item_id?: unknown; expiry_date?: unknown };
          const item = all.find((l) => l.itemId === d.item_id);
          return t(t.has(`warning.${w.code}`) ? `warning.${w.code}` : "warning.other", { item: item ? nameOf(item, locale) : "", expiry_date: typeof d.expiry_date === "string" ? fmtIsoDate(d.expiry_date) : "" });
        }), doc, { op: "post" });
        if (prices && res.data.suggestions.length > 0) { setDone(res.data); inFlight.current = false; setPending(false); return; }
        router.push(doc.href);
        return; // the button stays blocked while the page changes
      }
      setSent(going.map((g) => g.invoiceLineId));
      if (requestConflict(res) || recordedIn(res)) {
        // its id made a note of other content, or one that was cancelled: said and locked here and now; the next request is the person's to start
        setId(at, null);
        const note = recordedIn(res) ?? found ?? null;
        setConflict({ note });
        if (lost && found && note?.status === "posted") { // as the page promised
          const doc = { id: note.id, label: note.label ?? found.label, href: carryBranch(receiptHref(companyId, note.id), window.location.search) };
          created();
          notify.warning(t("form.openedOther"), doc);
          router.push(doc.href);
          inFlight.current = false;
          return setPending(false);
        }
      } else {
        const said = say(res, going.map((g) => g.invoiceLineId));
        setErrors({ ...said, form: null });
        const named = Object.entries(said.lines).map(([n, text]) => { const l = all.find((x) => x.invoiceLineId === going[Number(n) - 1]?.invoiceLineId); return l ? `«${nameOf(l, locale)}»: ${text}` : text; });
        setRefusal({ text: named.length > 0 ? [...new Set(named)].join(" · ") : said.form ?? te("UNKNOWN"), of: res });
      }
      if (judged) refresh(); // what is left now
    } catch (err) {
      const stale = isStaleActionError(err);
      if (!stale) setLost(body);
      else if (!lost) { keepPending(store, { body, lost: false }); undone(); } // an older page: the server did not run it
      setProblem(te(stale ? "staleVersion" : "network"));
    }
    inFlight.current = false;
    setPending(false);
  }

  if (done) {
    return (
      <Stack gap="lg">
        <Text testId="receipt-posted">{t("form.posted", { number: done.number })}</Text>
        <Actions><Button variant="primary" href={carryBranch(receiptHref(companyId, done.id), window.location.search)}>{t("form.openNote")}</Button></Actions>
        <PriceSuggestions companyId={companyId} suggestions={done.suggestions} canEdit={!!prices?.canEdit} usdRate={prices?.usdRate ?? null}
          names={new Map(all.flatMap((l) => l.units.map((u) => [`${l.itemId}:${u.unitId}`, `${nameOf(l, locale)} — ${nameOf(u, locale)}`] as const)))} />
      </Stack>
    );
  }
  return (
    <Form onSubmit={submit} gap="lg">
      <LeaveGuard when={!pending && !conflict && typed} messages={ui.leave} />
      {usable ? <Text>{t("form.intro")}</Text> : null}
      <ErrorAlert error={problem} />
      <ErrorAlert error={refusal?.text ?? errors.form} refusal={refusal?.of ?? errors.refusal ?? null} testId="receipt-refusal" />
      {other ? <Alert tone="warning"><span data-testid="receipt-other-member">{t("form.lostOther")}</span></Alert> : null}
      {met === "switched" ? <Alert tone="warning"><span data-testid="receipt-switched" ref={intoView}>{t("form.otherMember")}</span></Alert> : null}
      {met && met !== "switched" ? (
        <Alert tone="warning" action={<Button variant="ghost" href={carryBranch(receiptHref(companyId, met.id), window.location.search)}>{t("form.openNote")}</Button>}>
          <span data-testid="receipt-kept-recorded" ref={intoView}>{t("form.keptRecorded", { number: met.label ?? "", state: met.status })}</span>
        </Alert>
      ) : null}
      {conflict ? (
        <Alert tone="warning" action={<>
          <Button variant="ghost" href={conflict.note ? carryBranch(receiptHref(companyId, conflict.note.id), window.location.search) : receiptsHref(companyId)}>{t(conflict.note ? "form.openNote" : "form.openList")}</Button>
          <Button type="button" variant="ghost" onClick={() => openAnew(form.chosen!, t("form.startedNew"))}>{t("form.startNew")}</Button>
        </>}>
          <span data-testid="receipt-conflict" ref={intoView}>{t("form.conflict", { number: conflict.note?.label ?? "", state: conflict.note?.status ?? "unknown" })}</span>
        </Alert>
      ) : null}
      {held && held !== ids[form.chosen ?? ""] && usable && !still && !met ? <Alert tone="warning"><span data-testid="receipt-held">{t("form.heldElsewhere")}</span></Alert> : null}
      {reading ? <Alert tone="warning"><span data-testid="receipt-restoring">{t(unread ? "form.notRestored" : "form.restoring")}</span></Alert> : null}
      {lost && !pending ? (
        <Alert tone="warning" action={found === null ? <Button type="button" variant="ghost" pending={dropping} pendingLabel={t("form.dropping")} onClick={drop}>{t("form.drop")}</Button> : undefined}>
          {found ? t("form.lostRecorded", { number: found.label, state: found.status, goods: found.goods.map((g) => `${nameOf(g, locale)}: ${fmtNum(g.qty)} ${nameOf({ nameAr: g.unitAr, nameEn: g.unitEn }, locale)}`).join(locale === "ar" ? "، " : ", ") }) : found === null ? t("form.lostAbsent") : noRight ? t("form.lostNoRight", { why: noRight }) : t("form.lost")}
        </Alert>
      ) : null}
      {usable ? (<>
      <Card>
        <Stack>
          {others.length > 0 && !still ? (
            <SearchSelect label={t("form.warehouse")} hint={t("form.warehouseHint")} messages={ui.select} value={warehouse!.warehouseId} onChange={pick}
              options={[warehouse!, ...others].map((w) => ({ value: w.warehouseId, label: nameOf(w, locale) }))} />
          ) : <Text>{t("form.warehouse")}: <bdi>{nameOf(warehouse!, locale)}</bdi></Text>}
          <DataTable label={t("note.lines")} rows={lines} rowKey={(l) => l.invoiceLineId} editable gridFrom="lg" rowError={lineError} errorSummary={ui.tableErrors}
            rowAttrs={(l) => ({ "data-testid": `receive-${l.code}` })} columns={[
              { key: "item", header: t("columns.item"), kind: "name", cell: (l) => <Text as="span"><bdi>{nameOf(l, locale)}</bdi> <Text as="span" variant="code">{unbroken(l.code)}</Text> <Text as="span" variant="meta">{unitName(l, l.unitId)}</Text></Text> },
              { key: "ordered", header: t("columns.ordered"), kind: "num", cell: (l) => <bdi dir="ltr">{fmtNum(l.ordered)}</bdi> },
              { key: "received", header: t("columns.received"), kind: "num", cell: (l) => <bdi dir="ltr">{fmtNum(l.received)}</bdi> },
              { key: "short", header: t("columns.short"), kind: "num", hidden: !lines.some((l) => Number(l.short) > 0), cell: (l) => <bdi dir="ltr">{fmtNum(l.short)}</bdi> },
              { key: "remaining", header: t("columns.remaining"), kind: "num", cell: (l) => <bdi dir="ltr">{fmtNum(l.remaining)}</bdi> },
              { key: "now", header: t("columns.now"), size: "l", cell: (l) => {
                const name = nameOf(l, locale), ps = partsOf(l);
                return (
                  <Stack>
                    {ps.map((p, i) => {
                      const nth = ps.length > 1 ? ` ${i + 1}` : "";
                      return (
                        <Stack key={p.key}>
                          <Row>
                            <CellInput label={`${t("form.qty")} ${name}${nth}`} inputMode="decimal" dir="ltr" value={p.qty} disabled={still} onChange={(x) => edit(l, p.key, { qty: x.target.value })} />
                            {l.units.length > 1
                              ? <Select label={`${t("form.unit")} ${name}${nth}`} labelHidden value={p.unitId} disabled={still} onChange={(x) => changeUnit(l, p, x.target.value)} options={l.units.map((u) => ({ value: u.unitId, label: nameOf(u, locale) }))} />
                              : <Text variant="meta">{unitName(l, p.unitId)}</Text>}
                          </Row>
                          {l.trackBatches ? (
                            <Row>
                              <TextInput label={t("form.batchNo")} dir="ltr" autoComplete="off" maxLength={60} value={p.batchNo} disabled={still} onChange={(x) => edit(l, p.key, { batchNo: x.target.value })} />
                              <DateInput label={t("form.expiry")} value={p.expiryDate} messages={ui.date} disabled={still} onChange={(v) => edit(l, p.key, { expiryDate: v })} />
                            </Row>
                          ) : null}
                          {ps.length > 1 ? <Button type="button" variant="ghost" icon="trash" disabled={still} onClick={() => dropPart(l, p.key)}>{t("form.dropPart", { n: i + 1 })}</Button> : null}
                        </Stack>
                      );
                    })}
                    {l.trackBatches || l.units.length > 1 ? <Button type="button" variant="ghost" icon="plus" disabled={still} onClick={() => addPart(l)}>{t(l.trackBatches ? "form.addBatch" : "form.addUnit")}</Button> : null}
                  </Stack>
                );
              } },
            ]} />
          <Row>
            <DateInput label={t("form.date")} value={date} onChange={(v) => { edited(); setDate(v); }} messages={ui.date} min={warehouse!.earliestDate ?? load.invoiceDate ?? undefined} max={today} error={errors.fields.doc_date} required disabled={still} />
            <TextInput label={t("form.deliveredBy")} maxLength={120} autoComplete="off" value={deliveredBy} disabled={still} onChange={(e) => { edited(); setDeliveredBy(e.target.value); }} />
          </Row>
          <TextInput label={t("form.notes")} maxLength={400} value={notes} disabled={still} onChange={(e) => { edited(); setNotes(e.target.value); }} />
        </Stack>
      </Card>
      {figures ? <Text variant="meta" testId="receipt-figures">{t(figures === "reading" ? "form.figuresReading" : "form.figuresStale")}</Text> : null}
      <StickyBar><Button variant="primary" type="submit" block pending={pending} disabled={dropping || conflict !== null || (reading !== null && !unread)} pendingLabel={t("form.submitting")}>{t("form.submit")}</Button></StickyBar>
      </>) : (
        <Card>
          <Stack>
            {/* no goods to write here: another warehouse is the person's to choose, and nothing is filled in before */}
            <Text testId="receive-nothing">{closed ?? (!form.chosen ? t("form.chooseFirst") : warehouse ? t("form.warehouseDone", { warehouse: nameOf(warehouse, locale) }) : t("form.warehouseEmpty"))}</Text>
            {others.length > 0 ? (
              <SearchSelect key={form.chosen ?? ""} label={t(form.chosen ? "form.otherWarehouse" : "form.warehouse")} hint={t("form.warehouseHint")} messages={ui.select} value="" placeholder={t("form.pickWarehouse")} onChange={pick}
                options={others.map((w) => ({ value: w.warehouseId, label: nameOf(w, locale) }))} />
            ) : null}
          </Stack>
        </Card>
      )}
    </Form>
  );
}

/** The form that opens on what is left after each note (FreshForm); a refused or failed one keeps what was typed. */
export function ReceiptForm(props: Parameters<typeof ReceiptFormBody>[0]) {
  return <FreshForm><ReceiptFormBody {...props} /></FreshForm>;
}
