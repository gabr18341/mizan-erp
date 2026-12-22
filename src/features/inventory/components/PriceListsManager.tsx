"use client";

import { RecordedBefore } from "@/components/ui/RecordedBefore";
import { useCreateOnce } from "@/lib/hooks/useCreateOnce";
import type { CreateOnce } from "@/lib/hooks/useCreateOnce";
import { useLocale, useTranslations } from "next-intl";
import Link from "next/link";
import { useRouter } from "next/navigation";
import { useState, useSyncExternalStore } from "react";
import type { FormEvent } from "react";
import { Banner } from "@/components/ui/Banner";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { Dialog } from "@/components/ui/Dialog";
import { Field } from "@/components/ui/Field";
import { SearchSelect } from "@/components/ui/SearchSelect";
import { StatusBadge } from "@/components/ui/StatusBadge";
import type { ActionResult } from "@/lib/actions/result";
import { useActionForm } from "@/lib/hooks/useActionForm";
import { useErrorMessages } from "@/lib/hooks/useErrorMessages";
import { useUiMessages } from "@/lib/hooks/useUiMessages";
import { usePendingStall } from "@/components/ui/use-pending-stall";
import { categoryOptions } from "@/lib/inventory/category-tree";
import type { CategoryRow, PriceListRow } from "@/types/inventory";
import { bulkPriceAction, savePriceListAction } from "../actions";
import { emptyGuard, guardOnClose, guardStorageKey, isLocked, lock, mergeGuards, parseGuard, release, storeGuard } from "./bulk-guard";
import type { BulkGuard } from "./bulk-guard";
import { afterApply, bulkReviewHref, classifyBulk } from "./bulk-model";
import { fmtNum, nameOf } from "./format";
import { useIntentKey } from "./stock/doc-client";
import { useKeepBranch } from "@/lib/hooks/useKeepBranch";

const sessionStore = (): Storage | null => { try { return window.sessionStorage; } catch { return null; } };
const GUARD_EVENT = "mizan-bulk-guard";
const subscribeGuard = (cb: () => void) => { window.addEventListener(GUARD_EVENT, cb); return () => window.removeEventListener(GUARD_EVENT, cb); };
const readRawGuard = (companyId: string): string | null => { try { return sessionStore()?.getItem(guardStorageKey(companyId)) ?? null; } catch { return null; } };

/** Price lists (retail, wholesale, your own): add, rename, make default, stop, and the bulk percentage update of a list's prices. */
export function PriceListsManager({ companyId, lists, categories, canManage, preview }: {
  companyId: string; lists: PriceListRow[]; categories: CategoryRow[]; canManage: boolean;
  /** Design preview only: open the bulk dialog already at the confirmation step with this count. */
  preview?: { bulk?: { listId: string; categoryId?: string; percent: string; count: number; uncertain?: boolean } };
}) {
  const t = useTranslations("inventory.priceLists");
  const locale = useLocale();
  const router = useRouter();
  const once = useCreateOnce();
  const toggle = useActionForm(savePriceListAction);
  const [editing, setEditing] = useState<PriceListRow | "new" | null>(null);
  const [bulkOpen, setBulkOpen] = useState(!!preview?.bulk);
  const [notice, setNotice] = useState<string | null>(null);
  // The "outcome unknown" guard of the bulk update lives here, per price list, not in the dialog: closing and reopening the dialog
  // (it is remounted each time) must not forget it. It is lifted only when the person confirms they reviewed the prices.
  const [local, setLocal] = useState<BulkGuard>(() => (preview?.bulk?.uncertain ? lock(emptyGuard, preview.bulk.listId) : emptyGuard));
  // m3-6: kept for the tab's session too, so Back, a client navigation or a reload during an unknown outcome does not forget it
  const storedRaw = useSyncExternalStore(subscribeGuard, () => readRawGuard(companyId), () => null);
  const guard = storedRaw === null ? local : mergeGuards(local, parseGuard(storedRaw));
  const updateGuard = (change: (g: BulkGuard) => BulkGuard) => {
    const next = change(guard);
    storeGuard(sessionStore(), companyId, next);
    setLocal(next);
    window.dispatchEvent(new Event(GUARD_EVENT));
  };

  async function patch(l: PriceListRow, body: { isDefault?: boolean; isActive?: boolean }, message: string) {
    setNotice(null);
    const res = await toggle.submit({ companyId, id: l.id, nameAr: l.nameAr, ...body });
    if (res?.ok) { setNotice(message); router.refresh(); }
  }

  return (
    <div className="mz-stack mz-stack--lg">
      <RecordedBefore answer={once.again} />
      {notice ? <Banner tone="info">{notice}</Banner> : null}
      {toggle.error ? <Banner tone="error">{toggle.error}</Banner> : null}
      {canManage ? (
        <div className="mz-row">
          <Button variant="primary" onClick={() => { setNotice(null); setEditing("new"); }}>{t("add")}</Button>
          <Button onClick={() => { setNotice(null); setBulkOpen(true); }}>{t("bulk")}</Button>
        </div>
      ) : null}
      <Card>
        <div className="mz-table-wrap">
          <table className="mz-table mz-table--dense mz-table--cards">
            <thead>
              <tr>
                <th scope="col">{t("nameAr")}</th>
                <th scope="col">{t("nameEn")}</th>
                <th scope="col">{t("status")}</th>
                {canManage ? <th scope="col"><span className="mz-sr">{t("actions")}</span></th> : null}
              </tr>
            </thead>
            <tbody>
              {lists.map((l) => (
                <tr key={l.id} className={l.isActive ? "" : "is-inactive"}>
                  <td className="mz-col-name">{nameOf(l, locale)}{l.isDefault ? <> <span className="mz-tag">{t("default")}</span></> : null}</td>
                  <td data-label={t("nameEn")}><bdi dir="ltr">{l.nameEn ?? "—"}</bdi></td>
                  <td data-label={t("status")}><StatusBadge tone={l.isActive ? "posted" : "cancelled"}>{l.isActive ? t("active") : t("inactive")}</StatusBadge></td>
                  {canManage ? (
                    <td className="mz-actions-cell">
                      <div className="mz-actions">
                        <Button variant="ghost" onClick={() => { setNotice(null); setEditing(l); }}>{t("edit")}<span className="mz-sr"> {l.nameAr}</span></Button>
                        {!l.isDefault && l.isActive ? <Button variant="ghost" disabled={toggle.pending} onClick={() => patch(l, { isDefault: true }, t("madeDefault"))}>{t("makeDefault")}<span className="mz-sr"> {l.nameAr}</span></Button> : null}
                        {!l.isDefault ? <Button variant="ghost" disabled={toggle.pending} onClick={() => patch(l, { isActive: !l.isActive }, l.isActive ? t("stopped") : t("restarted"))}>{l.isActive ? t("stop") : t("restart")}<span className="mz-sr"> {l.nameAr}</span></Button> : null}
                      </div>
                    </td>
                  ) : null}
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      </Card>
      {canManage ? (
        <>
          <ListDialog once={once} lists={lists} key={editing === null ? "closed" : editing === "new" ? "new" : editing.id} companyId={companyId} editing={editing}
            onClose={() => setEditing(null)} onSaved={() => { setEditing(null); setNotice(t("saved")); router.refresh(); }} />
          <BulkPriceDialog key={bulkOpen ? "open" : "shut"} companyId={companyId} lists={lists.filter((l) => l.isActive)} categories={categories} open={bulkOpen}
            initial={preview?.bulk} guard={guard} onLock={(id) => updateGuard((g) => lock(g, id))}
            onReviewed={(id) => { updateGuard((g) => release(g, id)); router.refresh(); }} onClose={() => setBulkOpen(false)} onDone={(n, listId) => { updateGuard((g) => release(g, listId)); setBulkOpen(false); setNotice(t("bulkDone", { count: n })); router.refresh(); }} />
        </>
      ) : null}
    </div>
  );
}

function ListDialog({ companyId, once, lists, editing, onClose, onSaved }: { companyId: string; once: CreateOnce; lists: PriceListRow[]; editing: PriceListRow | "new" | null; onClose: () => void; onSaved: () => void }) {
  const t = useTranslations("inventory.priceLists");
  const c = useTranslations("common");
  const router = useRouter();
  const form = useActionForm(savePriceListAction);
  const list = editing && editing !== "new" ? editing : null;
  const [nameAr, setNameAr] = useState(list?.nameAr ?? "");
  const [nameEn, setNameEn] = useState(list?.nameEn ?? "");

  async function onSubmit(e: FormEvent) {
    e.preventDefault();
    const input = {
      companyId, ...(list ? { id: list.id } : {}), nameAr,
      nameEn: list ? (nameEn.trim() === "" ? null : nameEn) : nameEn.trim() || undefined,
    };
    const res = await form.submit(list ? input : once.send(nameAr, input, { list: lists }));
    if (!list && (once.refused(res) || !res)) router.refresh();
    if (res?.ok) onSaved();
  }
  return (
    <Dialog open={editing !== null} onClose={onClose} title={list ? t("editTitle") : t("addTitle")} closeLabel={c("cancel")}>
      <form onSubmit={onSubmit} className="mz-stack" noValidate>
        {list ? null : <RecordedBefore answer={once.earlierOf()} />}
        {form.error && (list || !once.earlierOf()) ? <Banner tone="error">{form.error}</Banner> : null}
        <Field label={t("nameAr")} value={nameAr} onChange={(e) => setNameAr(e.target.value)} required error={form.fields.nameAr} maxLength={120} />
        <Field label={t("nameEn")} value={nameEn} onChange={(e) => setNameEn(e.target.value)} dir="ltr" error={form.fields.nameEn} maxLength={120} />
        <div className="mz-row">
          <Button variant="primary" type="submit" disabled={form.pending}>{c("save")}</Button>
          <Button onClick={onClose}>{c("cancel")}</Button>
        </div>
      </form>
    </Dialog>
  );
}

type Step = { kind: "edit" } | { kind: "counting" } | { kind: "confirm"; count: number };

/**
 * Bulk percentage update. Two steps: choose the list, the category (optional) and the percent; then a confirmation that states the
 * scope and how many prices will change (counted by reading, before anything is written). item_prices_bulk_update does the work;
 * branch prices are left as they are (stated in the confirmation).
 */
function BulkPriceDialog({ companyId, lists, categories, open, initial, guard, onLock, onReviewed, onClose, onDone }: {
  companyId: string; lists: PriceListRow[]; categories: CategoryRow[]; open: boolean;
  initial?: { listId: string; categoryId?: string; percent: string; count: number; uncertain?: boolean };
  guard: BulkGuard; onLock: (listId: string) => void; onReviewed: (listId: string) => void;
  onClose: () => void; onDone: (updated: number, listId: string) => void;
}) {
  const keepBranch = useKeepBranch();
  const t = useTranslations("inventory.priceLists");
  const c = useTranslations("common");
  const locale = useLocale();
  const form = useActionForm(bulkPriceAction);
  const { message, network } = useErrorMessages();
  const [listId, setListId] = useState(initial?.listId ?? lists.find((l) => l.isDefault)?.id ?? lists[0]?.id ?? "");
  const [categoryId, setCategoryId] = useState(initial?.categoryId ?? "");
  const [percent, setPercent] = useState(initial?.percent ?? "");
  const [step, setStep] = useState<Step>(initial ? { kind: "confirm", count: initial.count } : { kind: "edit" });
  const [countError, setCountError] = useState<string | null>(null);
  // R40 / DB I-5: one request id per confirmation; after an unknown outcome the dialog keeps it, so «retry» is safe (the server answers the
  // first result). The per-list lock of the manager stays as the second line for a closed dialog, whose id is gone.
  const intent = useIntentKey();
  const [retry, setRetry] = useState(false);
  const [notice, setNotice] = useState<"refused" | null>(null);
  const list = lists.find((l) => l.id === listId);
  const category = categories.find((x) => x.id === categoryId);
  const locked = isLocked(guard, listId);
  const busy = form.pending || step.kind === "counting";
  const ui = useUiMessages();
  // m3-5: no answer after a minute: say so, lock the list as "outcome unknown" when it was the apply, and let the dialog close
  const stalled = usePendingStall(busy, () => { if (form.pending) onLock(listId); });
  const locking = busy && !stalled;
  // closed while the apply is still in flight (a native close the dialog could not stop): the outcome is unknown from now on (R2-2)
  const close = () => { if (isLocked(guardOnClose(emptyGuard, listId, form.pending), listId)) onLock(listId); onClose(); };
  const edit = () => { setStep({ kind: "edit" }); setCountError(null); intent.reset(); setRetry(false); };

  async function review(e: FormEvent) {
    e.preventDefault();
    setCountError(null);
    setStep({ kind: "counting" });
    try {
      const sp = new URLSearchParams({ company: companyId, list: listId });
      if (categoryId) sp.set("category", categoryId);
      const res = (await (await fetch(`/api/inventory/price-scope?${sp}`)).json()) as ActionResult<{ count: number }>;
      if (res.ok) setStep({ kind: "confirm", count: res.data.count });
      else { setCountError(message(res)); setStep({ kind: "edit" }); }
    } catch {
      setCountError(network);
      setStep({ kind: "edit" });
    }
  }

  async function apply() {
    setNotice(null);
    const res = await form.submit({ companyId, priceListId: listId, ...(categoryId ? { categoryId } : {}), percent, requestId: intent.get() });
    const next = afterApply(classifyBulk(res), retry);
    if (!next.keepKey) intent.reset();
    if (next.close) { onDone(next.updated ?? 0, listId); return; }
    if (next.notice === "uncertain") onLock(listId);   // the second line: kept if the dialog is closed now
    setRetry(next.keepKey);
    setNotice(next.notice === "refused" ? "refused" : null);
  }

  const pctLabel = fmtNum(percent.replace(/[−–]/g, "-"));
  return (
    <Dialog open={open} onClose={close} title={t("bulkTitle")} closeLabel={c("cancel")} dismissible={!locking}>
      {stalled ? <Banner tone="warn">{ui.stalled}</Banner> : null}
      {step.kind === "confirm" ? (
        <div className="mz-stack">
          {notice === "refused" && form.error ? <Banner tone="error">{t("bulkRefused", { message: form.error })}</Banner> : null}
          {locked ? (
            <Banner tone="warn">
              <span>{t(retry ? "bulkUncertainRetry" : "bulkUncertain")} </span>
              <Link className="mz-link" href={keepBranch(bulkReviewHref(companyId, categoryId || undefined))}>{t("bulkReviewLink")}</Link>
            </Banner>
          ) : null}
          {locked && !retry ? <p className="mz-body">{t("bulkLocked")}</p> : null}
          <div className="mz-card mz-card--ice" data-testid="bulk-confirm">
            <p className="mz-body">
              {t("bulkConfirm", { count: step.count, list: list ? nameOf(list, locale) : "", scope: category ? t("bulkScopeCategory", { category: nameOf(category, locale) }) : t("bulkScopeAll"), percent: pctLabel })}
            </p>
            <p className="mz-body">{t("bulkBranchNote")}</p>
            {step.count === 0 ? <p className="mz-body">{t("bulkNone")}</p> : null}
          </div>
          <div className="mz-row">
            <Button variant="primary" onClick={apply} disabled={form.pending || (locked && !retry) || step.count === 0}>
              {form.pending ? c("loading") : retry ? t("bulkRetry") : t("bulkApply")}
            </Button>
            {locked && !retry ? <Button onClick={() => onReviewed(listId)}>{t("bulkReviewed")}</Button> : null}
            <Button onClick={edit} disabled={form.pending}>{t("bulkBack")}</Button>
            {stalled ? <Button onClick={close}>{c("cancel")}</Button> : null}
          </div>
        </div>
      ) : (
        <form onSubmit={review} className="mz-stack" noValidate>
          {countError ? <Banner tone="error">{countError}</Banner> : null}
          <SearchSelect label={t("bulkList")} messages={ui.select} value={listId} onChange={setListId} error={form.fields.priceListId}
            options={lists.map((l) => ({ value: l.id, label: nameOf(l, locale) }))} />
          <SearchSelect label={t("bulkCategory")} messages={ui.select} value={categoryId} onChange={setCategoryId} error={form.fields.categoryId}
            placeholder={t("bulkScopeAll")} clearable options={categoryOptions(categories.filter((x) => x.isActive), locale)} />
          <Field label={t("bulkPercent")} value={percent} onChange={(e) => setPercent(e.target.value)} inputMode="decimal" dir="ltr" required
            hint={t("bulkPercentHint")} error={form.fields.percent} />
          <div className="mz-row">
            <Button variant="primary" type="submit" disabled={step.kind === "counting" || !listId || percent.trim() === ""}>{step.kind === "counting" ? c("loading") : t("bulkReview")}</Button>
            <Button onClick={close}>{c("cancel")}</Button>
          </div>
        </form>
      )}
    </Dialog>
  );
}
