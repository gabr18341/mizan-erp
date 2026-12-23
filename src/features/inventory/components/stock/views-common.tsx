// Shared parts of the stock document views (server): the page context, links that carry the current branch, who/when steps.
import { getLocale, getTranslations } from "next-intl/server";
import type { TimelineStep } from "@/components/ui/DocumentHeader";
import { hrefWithBranch } from "@/lib/branch/current-branch";
import type { DocumentPlace } from "@/lib/branch/document-default";
import type { BranchScope } from "@/lib/branch/list-scope";
import type { DocNames, Me } from "@/types/stock";
import type { EditorLine } from "./DocLinesEditor";
import { qtyDecimalsFor } from "./stock-qty";
import { fmtIsoDate, fmtWhen, itemLabel, personLabel, unbroken, unitLabel } from "./stock-format";

/** What every document page knows about the caller and the company. */
export type StockCtx = {
  companyId: string; me: Me | null; /** the list is narrowed to the shell's branch: it says so (R42) */ scope?: BranchScope | null; branch: string | null; branchNames: Record<string, string>; accessible: Set<string> | "all";
  /** The member works on every branch (otherwise other branches' warehouses and names are not readable). */
  allBranches: boolean;
  /** the branch a NEW document starts in (documentBranchId: the shell's branch, else the main one) */
  documentBranch: string | null;
  can: { transfer: boolean; count: boolean; countPost: boolean; adjust: boolean; opening: boolean; costView: boolean; voucher: boolean; voucherPost: boolean };
  /** O22: unit id -> allows_fractions (the decimals of a quantity box in that unit). */
  fractions: Record<string, boolean>;
  /** The company's time zone and its calendar day NOW (yyyy-mm-dd), both read and computed on the server for this render: the day of every date field and rule of a stock document (never the device's clock). */
  timezone: string; today: string;
};

export const placeOf = (ctx: StockCtx): DocumentPlace => ({ branchId: ctx.documentBranch, shell: ctx.documentBranch, names: ctx.branchNames });
export const base = (ctx: StockCtx, path: string) => hrefWithBranch(`/${ctx.companyId}/inventory/${path}`, ctx.branch);
/** "warehouse — branch", or the warehouse alone when the branch is not one the member can see (its name is not readable). */
export const withBranch = (warehouse: string, ctx: StockCtx, branchId: string) => (ctx.branchNames[branchId] ? `${warehouse} — ${ctx.branchNames[branchId]}` : warehouse);
/** A stock paper's warehouse and its branch, as rows of its box (no branch the member does not see). */
export const warehouseRows = (term: string, warehouse: string, ctx: StockCtx, branchId: string, branchTerm: string) => [
  { term, value: <bdi>{warehouse}</bdi> }, ...(ctx.branchNames[branchId] ? [{ term: branchTerm, value: <bdi>{ctx.branchNames[branchId]}</bdi> }] : []),
];
export const covers = (ctx: StockCtx, branchId: string) => ctx.accessible === "all" || ctx.accessible.has(branchId);

export async function words() {
  const [locale, tc, roles] = await Promise.all([getLocale(), getTranslations("inventory.stock.common"), getTranslations("roles")]);
  return { locale, tc, who: { you: tc("you"), someone: tc("someone"), role: (r: string) => (roles.has(r) ? roles(r) : r) } };
}

export function step(key: string, label: string, names: DocNames, by: string | null | undefined, at: string | null | undefined, ctx: StockCtx, who: Parameters<typeof personLabel>[3]): TimelineStep {
  return { key, label, who: personLabel(names, by, ctx.me, who), when: fmtWhen(at) };
}

export function toEditorLines(lines: { id: string; itemId: string; unitId: string; qty: string; batchId: string | null; note: string | null; reason?: string; factor?: string }[], names: DocNames, locale: string, fractions: Record<string, boolean>, docReason?: string): EditorLine[] {
  return lines.map((l) => {
    const item = names.items[l.itemId];
    return {
      key: l.id, itemId: l.itemId, itemLabel: itemLabel(names, l.itemId, locale), itemCode: item?.code ?? "", unitId: l.unitId,
      units: [{ value: l.unitId, label: unitLabel(names, l.unitId, locale) }], qty: l.qty, batchId: l.batchId ?? "", trackBatches: !!item?.trackBatches,
      batches: l.batchId ? [{ id: l.batchId, batchNo: names.batches[l.batchId]?.batchNo ?? "", expiryDate: names.batches[l.batchId]?.expiryDate ?? null, qty: null }] : [],
      isWeighed: !!item?.isWeighed, baseUnitId: item?.baseUnitId ?? null,
      // R54: the saved line's own factor (another unit chosen later has none here: the server decides)
      factors: l.factor ? { [l.unitId]: l.factor } : {}, baseUnitName: item?.baseUnitId ? unitLabel(names, item.baseUnitId, locale) : undefined,
      decimals: qtyDecimalsFor({ isWeighed: !!item?.isWeighed, baseUnitId: item?.baseUnitId ?? null }, l.unitId, fractions), note: l.note ?? "", reason: l.reason && l.reason !== docReason ? l.reason : "",
    };
  });
}


/** The tone of a stock document's status on paper (unified printing): a draft or a count still being counted, a cancelled / reversed / undone document, or a done one. */
export const printTone = (status: string): "ok" | "draft" | "void" =>
  status === "draft" || status === "in_progress" ? "draft" : status === "cancelled" || status === "reversed" || status === "undone" ? "void" : "ok";

/** A batch on a printed stock document: its number and its expiry when it has one. */
export function printBatch(names: DocNames, id: string | null) {
  const b = id ? names.batches[id] : undefined;
  if (!b) return "—";
  return <><bdi dir="ltr">{unbroken(b.batchNo)}</bdi>{b.expiryDate ? <> · <bdi dir="ltr">{fmtIsoDate(b.expiryDate)}</bdi></> : null}</>;
}

/** What every sheet of a stock document says beside its page number: its number, and its status when it is not in force. */
export const printRunning = (status: string, label: string, number: string) => (printTone(status) === "ok" ? number : `${label} · ${number}`);

/** The steps of a stock document on paper: the reader of a paper is not «you», so my own steps carry my e-mail (or role) like anyone's. */
export const printTrail = (timeline: TimelineStep[], names: DocNames, ctx: StockCtx, who: Parameters<typeof personLabel>[3]): TimelineStep[] =>
  timeline.map((s) => (s.who === who.you && ctx.me ? { ...s, who: personLabel(names, names.people[ctx.me.userId] ? ctx.me.userId : ctx.me.memberId, null, who) } : s));

/** An item on a printed stock document: its name, then its code left-to-right (unified printing). */
export function printItem(names: DocNames, itemId: string, locale: string) {
  const code = names.items[itemId]?.code;
  return <><bdi>{itemLabel(names, itemId, locale)}</bdi>{code ? <> <bdi dir="ltr">{unbroken(code)}</bdi></> : null}</>;
}
