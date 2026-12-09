import "server-only";
import { fail, ok } from "@/lib/actions/result";
import type { ActionResult, Warning } from "@/lib/actions/result";
import type { Json } from "@/types/database";
import type { ArAging, CustomerStatement, ItemProfitability, OwnerDashboard, SaleInput, SalesSummary, SummaryGroup } from "@/types/sales";
import { salesRepo } from "./repository";
import type { SalesRepo } from "./repository";

type Res<T = Json> = Promise<ActionResult<T>>;
export type ReportRange = { from?: string; to?: string; branchIds?: string[] };

function filters(r: ReportRange, extra: Record<string, Json> = {}): Json {
  const f: Record<string, Json> = { ...extra };
  if (r.from) f.from = r.from;
  if (r.to) f.to = r.to;
  if (r.branchIds?.length) f.branch_ids = r.branchIds;
  return f;
}

/** The invoice payload of sales_invoice_save_draft (decision B of migration 20270112000002) from the form. */
export function salePayload(i: SaleInput): Json {
  // no tax_id and no price_list_id: absent = the item's tax (S22) and the customer's list (S21), as the server fills them
  return {
    request_id: i.requestId,
    ...(i.draftId ? { id: i.draftId } : {}),
    warehouse_id: i.warehouseId,
    ...(i.customerId ? { customer_id: i.customerId } : {}),
    ...(i.notes ? { notes: i.notes } : {}),
    ...(i.discount && Number(i.discount) > 0 ? { discount: i.discount } : {}),
    lines: i.lines.map((l) => ({ item_id: l.itemId, item_unit_id: l.itemUnitId, qty: Number(l.qty), unit_price: Number(l.unitPrice) })),
    payments: i.payments.map((p) => ({
      method: p.method,
      amount: Number(p.amount),
      currency: p.method === "cash_usd" ? "USD" : "SDG", // required on every payment (invoices of this form are SDG)
      ...(p.cashAccountId ? { cash_account_id: p.cashAccountId } : {}),
      ...(p.reference ? { reference: p.reference } : {}),
      ...(p.attachmentPath ? { attachment_path: p.attachmentPath } : {}),
    })).map((p) => Object.fromEntries(Object.entries(p).filter(([, v]) => v !== undefined)) as Json),
  };
}

export function makeSalesService(repo: SalesRepo) {
  /**
   * Posts a draft. A post of an invoice that is already posted is the same success (another press won the race). Any other refusal keeps
   * the draft's id for the form (it saves that draft again on the next press: no second, hidden draft) and the context of an approval.
   */
  async function postDraft(companyId: string, id: string, approval: Json | null, saveWarnings: Warning[] = []): Res<{ id: string; number: string | null }> {
    const posted = await repo.postInvoice(companyId, id, approval);
    if (posted.ok) {
      const p = posted.data as { id: string; number: string | null };
      const seen = new Set(posted.warnings.map((w) => w.code));
      return ok({ id: p.id, number: p.number }, [...posted.warnings, ...saveWarnings.filter((w) => !seen.has(w.code))]);
    }
    if (posted.code === "DOCUMENT_NOT_DRAFT" && (posted.detail as { status?: string } | undefined)?.status === "posted") {
      const now = await repo.invoice(companyId, id);
      return ok({ id, number: now?.number ?? null });
    }
    return fail(posted.code, { ...(posted.detail as object | undefined), draftId: id });
  }

  async function data<T>(r: Promise<ActionResult<Json>>): Promise<T | null> {
    const res = await r;
    return res.ok ? (res.data as unknown as T) : null;
  }

  return {
    currentUserId: () => repo.currentUserId(),

    dashboard: (companyId: string, branchIds?: string[]) => data<OwnerDashboard>(repo.dashboard(companyId, filters({ branchIds }))),
    salesSummary: (companyId: string, group: SummaryGroup, range: ReportRange) =>
      repo.salesSummary(companyId, filters(range, { group_by: group })) as Res<unknown> as Res<SalesSummary>,
    itemProfitability: (companyId: string, range: ReportRange) =>
      repo.itemProfitability(companyId, filters(range)) as Res<unknown> as Res<ItemProfitability>,
    arAging: (companyId: string) => data<ArAging>(repo.arAging(companyId)),
    statement: (companyId: string, customerId: string, from: string | null, to: string | null) =>
      repo.statement(companyId, customerId, from, to) as Res<unknown> as Res<CustomerStatement>,

    customers: repo.customers,
    taxes: repo.taxes,
    priceLists: repo.priceLists,
    customer: repo.customer,
    warehouses: repo.warehouses,
    cashBoxes: repo.cashBoxes,
    invoices: repo.invoices,
    invoice: repo.invoice,

    /**
     * «اعتمد البيع»: save the draft and post it, as ONE idempotent step. The request id makes a second press (a double click, a retry after a
     * lost answer) find the same draft (the RPC replays it), and a post of an invoice that is already posted is the same success, not an
     * error: whatever the timing, one press or two make ONE invoice.
     */
    async confirmSale(i: SaleInput): Res<{ id: string; number: string | null }> {
      const saved = await repo.saveInvoiceDraft(i.companyId, salePayload(i));
      if (!saved.ok) {
        // the draft of an earlier attempt was posted meanwhile (its answer was lost): that sale is the success
        if (i.draftId && saved.code === "DOCUMENT_NOT_DRAFT" && (saved.detail as { status?: string } | undefined)?.status === "posted") {
          const now = await repo.invoice(i.companyId, i.draftId);
          return ok({ id: i.draftId, number: now?.number ?? null });
        }
        return i.draftId ? fail(saved.code, { ...(saved.detail as object | undefined), draftId: i.draftId }) : saved;
      }
      const doc = saved.data as { id: string; number: string | null; status: string };
      if (doc.status === "posted") return ok({ id: doc.id, number: doc.number });
      if (doc.status !== "draft") return fail("DOCUMENT_NOT_DRAFT", { status: doc.status, id: doc.id });
      return postDraft(i.companyId, doc.id, null, saved.warnings);
    },

    /** The draft posted again with the approvals its refusal asked for (no save in between: the tokens are bound to the draft's version). */
    postSaleDraft: (companyId: string, invoiceId: string, approval: { discount_token?: string; credit_token?: string }) =>
      postDraft(companyId, invoiceId, approval as Json),

    /** A draft left by a refused sale the user gives up (sales.invoice.cancel at its branch; a draft is cancelled without a reason). */
    cancelDraft: (companyId: string, invoiceId: string) => repo.cancelInvoice(companyId, invoiceId),

    /** approval_request_v2 for a sales invoice: the permission follows the context's reason (discount / credit), never the browser. */
    async requestApproval(companyId: string, approverMemberId: string, pin: string, context: { type: "sales_invoice"; id: string; reason: string }): Res<{ token: string }> {
      const permission = context.reason.startsWith("credit:") ? "sales.credit.override" : "sales.discount.approve";
      const res = await repo.approvalRequest(companyId, approverMemberId, pin, permission, context as Json);
      if (!res.ok) return res;
      const d = res.data as { ok?: boolean; approval_token?: string; locked_until?: string } | null;
      if (!d?.ok || !d.approval_token) return fail("INVALID_APPROVER", d?.locked_until ? { locked_until: d.locked_until, reason: "pin" } : { reason: "pin" });
      return ok({ token: d.approval_token });
    },
    approvers: (companyId: string, branchId: string, kind: "discount" | "credit") =>
      repo.approvers(companyId, branchId, kind === "credit" ? "sales.credit.override" : "sales.discount.approve"),

    /**
     * A return refunds exactly its total, and only the server knows it to the cent (each line's share of the invoice's discounts and tax).
     * The form sends what it computed; when the server says payments/sum_mismatch for a single refund, it is sent again once with the
     * server's total (same request id: nothing was written by the refused call).
     */
    async postReturn(companyId: string, payload: Json): Res {
      const res = await repo.postReturn(companyId, payload);
      if (res.ok || res.code !== "VALIDATION_FAILED") return res;
      const errors = (res.detail as { errors?: { field?: string; code?: string; total?: number }[] } | undefined)?.errors ?? [];
      const p = payload as { payments?: { amount: number }[] };
      if (errors.length !== 1 || errors[0].field !== "payments" || errors[0].code !== "sum_mismatch" || typeof errors[0].total !== "number" || p.payments?.length !== 1) return res;
      return repo.postReturn(companyId, { ...p, payments: [{ ...p.payments[0], amount: errors[0].total }] } as Json);
    },
    postReceipt: (companyId: string, payload: Json) => repo.postReceipt(companyId, payload),
    uploadPaymentAttachment: repo.uploadPaymentAttachment,

    /** The live share token of a document (the client puts it into /share/<token> on its own origin). */
    async shareToken(companyId: string, docType: "sales_invoice" | "sales_return" | "customer_receipt", docId: string): Res<{ token: string }> {
      const res = await repo.shareLink(companyId, docType, docId);
      if (!res.ok) return res;
      return ok({ token: String(res.data) });
    },

    /** What a debt reminder links to: the customer's oldest invoice with something still owed, and its share token. */
    async reminder(companyId: string, customerId: string): Res<{ token: string | null; number: string | null }> {
      const inv = await repo.oldestOpenInvoice(companyId, customerId);
      if (!inv) return ok({ token: null, number: null });
      const res = await repo.shareLink(companyId, "sales_invoice", inv.id);
      if (!res.ok) return res;
      return ok({ token: String(res.data), number: inv.number });
    },
  };
}

export type SalesService = ReturnType<typeof makeSalesService>;
export const salesService = makeSalesService(salesRepo);
