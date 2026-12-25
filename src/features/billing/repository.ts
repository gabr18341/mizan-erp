import "server-only";
import type { PostgrestError, SupabaseClient } from "@supabase/supabase-js";
import { leaveIfClosed } from "@/lib/supabase/read-failed";
import { createServerClient } from "@/lib/supabase/server";
import { signFailure } from "@/features/sales/attachment";
import { fail, ok, toActionError } from "@/lib/actions/result";
import type { ActionResult } from "@/lib/actions/result";
import type { Database, Json } from "@/types/database";
import type { PlanPrice, Period, SubState } from "./price-model";
import { RECEIPT_BUCKET, receiptExtension } from "./receipt-file";
import { quoteFromJson } from "./proration";
import type { CurrentPeriod } from "./proration";
import type {
  AdminBilling, AdminMethod, AdminPlan, AdminRequest, CompanyCredit, CreditMovement, PaymentMethod, RequestRow, RequestStatus, SubscriptionOverview,
} from "./types";

type Db = SupabaseClient<Database>;
type Rpc = { data: Json | null; error: PostgrestError | null; status?: number };
type O = Record<string, unknown>;

// One RPC with the user's session client: RLS and the RPC's own checks decide (never a service role).
async function call(run: (db: Db) => PromiseLike<Rpc>): Promise<ActionResult<Json>> {
  const db = await createServerClient();
  const { data, error, status } = await run(db);
  if (error) {
    leaveIfClosed(error);
    const mapped = toActionError({ ...error, status });
    if (mapped.code === "UNKNOWN") console.error("rpc failed", { code: error.code, status });
    return fail(mapped.code, mapped.detail);
  }
  return ok(data ?? null);
}

const s = (v: unknown) => (typeof v === "string" ? v : v == null ? "" : String(v));
const sn = (v: unknown) => (v == null ? null : String(v));
const n = (v: unknown) => Number(v ?? 0);
const nn = (v: unknown) => (v == null ? null : Number(v));
const arr = (v: unknown): O[] => (Array.isArray(v) ? (v as O[]) : []);

export const toPlan = (p: O): PlanPrice => ({
  code: s(p.code), name: s(p.name), nameEn: sn(p.name_en), maxBranches: n(p.max_branches), maxUsers: nn(p.max_users),
  maxTerminals: nn(p.max_terminals), priceMonthly: n(p.price_monthly), priceYearly: nn(p.price_yearly),
  extraBranchMonthly: nn(p.extra_branch_monthly), extraUserMonthly: nn(p.extra_user_monthly), currency: s(p.currency),
});
const toMethod = (m: O): PaymentMethod => ({
  id: s(m.id), nameAr: s(m.name_ar), nameEn: sn(m.name_en), bankName: sn(m.bank_name), accountHolder: sn(m.account_holder),
  accountNumber: sn(m.account_number), instructionsAr: sn(m.instructions_ar), instructionsEn: sn(m.instructions_en),
});
export const toRequest = (r: O): RequestRow => ({
  id: s(r.id), number: s(r.number), status: s(r.status) as RequestStatus, planCode: s(r.plan_code), period: s(r.period) as Period,
  extraBranches: n(r.extra_branches), extraUsers: n(r.extra_users), currency: s(r.currency), total: n(r.total), amountPaid: n(r.amount_paid),
  methodName: sn(r.payment_method_name), transactionNo: sn(r.transaction_no), transferDate: sn(r.transfer_date), rejectReason: sn(r.reject_reason),
  receiptNumber: sn(r.receipt_number), periodStart: sn(r.period_start), periodEnd: sn(r.period_end), createdAt: s(r.created_at),
  decidedAt: sn(r.decided_at), mode: r.mode === "change" ? "change" : "renew", periodPrice: n(r.period_price ?? r.total),
  quote: quoteFromJson(r.quote), approvedQuote: quoteFromJson(r.approved_quote),
});
const toCurrent = (c: unknown): CurrentPeriod | null => {
  if (!c || typeof c !== "object") return null;
  const o = c as O;
  return {
    requestId: s(o.request_id), number: s(o.number), planCode: s(o.plan_code), period: s(o.period) as Period, extraBranches: n(o.extra_branches),
    extraUsers: n(o.extra_users), periodPrice: n(o.period_price), currency: s(o.currency), periodStart: s(o.period_start), periodEnd: s(o.period_end),
  };
};
const reasonOf = (v: unknown) => (v === "applied" ? "applied" : "downgrade") as "applied" | "downgrade";
const toMovement = (m: O): CreditMovement => ({
  id: s(m.id), amount: n(m.amount), currency: s(m.currency), reason: reasonOf(m.reason), createdAt: s(m.created_at), requestNumber: s(m.request_number),
});
const toCompanyCredit = (x: O): CompanyCredit => ({
  companyId: s(x.company_id), companyName: s(x.company_name), currency: s(x.currency), balance: n(x.balance),
  movements: arr(x.movements).map((m) => ({ amount: n(m.amount), reason: reasonOf(m.reason), createdAt: s(m.created_at), requestNumber: s(m.request_number) })),
});

export type Submitted = { id: string; number: string; status: string; planCode: string; period: string; extraBranches: number; extraUsers: number; paymentMethodId: string | null; transactionNo: string | null;
  transferDate: string | null; amount: number; receiptPath: string | null };

export const billingRepo = {
  async overview(companyId: string): Promise<ActionResult<SubscriptionOverview>> {
    const res = await call((db) => db.rpc("subscription_overview", { p_company_id: companyId }));
    if (!res.ok) return res;
    const d = (res.data ?? {}) as O;
    const c = (d.company ?? {}) as O;
    const u = (d.usage ?? {}) as O;
    return ok({
      company: {
        id: s(c.id), name: s(c.name), status: s(c.status), state: s(c.state) as SubState, planCode: sn(c.plan_code), endsAt: s(c.ends_at),
        writeUntil: s(c.write_until), referenceCode: s(c.reference_code), maxBranches: n(c.max_branches), maxUsers: nn(c.max_users),
        extraBranches: n(c.extra_branches), extraUsers: n(c.extra_users),
      },
      usage: { branches: n(u.branches), users: n(u.users), terminals: n(u.terminals) },
      plans: arr(d.plans).map(toPlan),
      methods: arr(d.methods).map(toMethod),
      whatsappNumber: sn(d.whatsapp_number),
      requests: arr(d.requests).map(toRequest),
      current: toCurrent(d.current),
      currentQueued: d.current_queued === true,
      now: s(d.now),
      credit: {
        balances: arr(((d.credit ?? {}) as O).balances).map((b) => ({ currency: s(b.currency), balance: n(b.balance) })),
        movements: arr(((d.credit ?? {}) as O).movements).map(toMovement),
      },
    });
  },

  submit: (companyId: string, payload: Json) =>
    call((db) => db.rpc("subscription_request_submit", { p_company_id: companyId, p_payload: payload })),

  /** What a request id asked for, to compare with what the form sends again after a lost answer (the RPC answers the id alone). */
  async submitted(companyId: string, requestId: string): Promise<Submitted | null> {
    const db = await createServerClient();
    const { data: r, error } = await db.from("subscription_requests")
      .select("id,number,status,plan_code,period,extra_branches,extra_users,payment_method_id,transaction_no,transfer_date,amount_paid,receipt_path").eq("company_id", companyId).eq("request_id", requestId).maybeSingle();
    if (error) {
      console.error("read failed", { what: "subscription request", code: error.code });
      throw new Error("read failed: subscription request");
    }
    return r && { id: r.id, number: r.number, status: r.status, planCode: r.plan_code, period: r.period, extraBranches: r.extra_branches, extraUsers: r.extra_users, paymentMethodId: r.payment_method_id,
      transactionNo: r.transaction_no, transferDate: r.transfer_date, amount: Number(r.amount_paid ?? 0), receiptPath: r.receipt_path };
  },

  /** Stores the transfer receipt under the company's folder; the bucket's insert policy checks settings.manage. Returns the path. */
  async uploadReceipt(companyId: string, file: File): Promise<ActionResult<{ path: string }>> {
    const db = await createServerClient();
    const path = `${companyId}/${crypto.randomUUID()}.${receiptExtension(file.type)}`;
    const { error } = await db.storage.from(RECEIPT_BUCKET).upload(path, file, { contentType: file.type, upsert: false });
    if (error) {
      console.error("upload failed", { what: "subscription receipt" });
      return fail("INSUFFICIENT_PERMISSION");
    }
    return ok({ path });
  },

  /** A 60-second link signed with the user's session: the select policy lets the company's settings managers and platform admins only. */
  async signReceipt(path: string): Promise<ActionResult<{ url: string }>> {
    const db = await createServerClient();
    const { data, error } = await db.storage.from(RECEIPT_BUCKET).createSignedUrl(path, 60);
    if (error || !data?.signedUrl) {
      const why = error ? signFailure(error as { message?: string; status?: number | string; statusCode?: number | string }) : "failed";
      if (why === "failed") console.error("sign failed", { what: "subscription receipt" });
      return fail(why === "not_found" ? "NOT_FOUND" : "UNKNOWN");
    }
    return ok({ url: data.signedUrl });
  },

  // ------------------------------------------------------------ platform admins (each RPC checks platform_admins)
  async adminOverview(): Promise<ActionResult<AdminBilling>> {
    const res = await call((db) => db.rpc("admin_billing_overview"));
    if (!res.ok) return res;
    const d = (res.data ?? {}) as O;
    return ok({
      plans: arr(d.plans).map((p): AdminPlan => ({ ...toPlan(p), isActive: p.is_active === true, sort: n(p.sort) })),
      methods: arr(d.methods).map((m): AdminMethod => ({ ...toMethod(m), isActive: m.is_active === true, sort: n(m.sort) })),
      whatsappNumber: sn(((d.settings ?? {}) as O).whatsapp_number),
      pendingCount: n(d.pending_count),
      credits: arr(d.credits).map(toCompanyCredit),
      creditsTruncated: d.credits_truncated === true,
    });
  },

  async adminRequests(filters: { status?: RequestStatus; requestId?: string; limit?: number } = {}): Promise<ActionResult<{ items: AdminRequest[]; pendingCount: number }>> {
    const res = await call((db) => db.rpc("admin_subscription_requests", {
      p_filters: { ...(filters.status ? { status: filters.status } : {}), ...(filters.requestId ? { request_id: filters.requestId } : {}), limit: filters.limit ?? 50 },
    }));
    if (!res.ok) return res;
    const d = (res.data ?? {}) as O;
    return ok({
      pendingCount: n(d.pending_count),
      items: arr(d.items).map((r): AdminRequest => ({
        ...toRequest(r), planName: s(r.plan_name), planPrice: n(r.plan_price), extraBranchPrice: n(r.extra_branch_price),
        extraUserPrice: n(r.extra_user_price), maxBranches: n(r.max_branches), maxUsers: nn(r.max_users), receiptPath: sn(r.receipt_path),
        adminNote: sn(r.admin_note), baseNumber: sn(r.base_number), quoteNow: quoteFromJson(r.quote_now), staleNow: r.stale_now === true, creditBalance: n(r.credit_balance), companyId: s(r.company_id), companyName: s(r.company_name), companyStatus: s(r.company_status),
        referenceCode: s(r.reference_code),
      })),
    });
  },

  approve: (requestId: string, note: string | null) =>
    call((db) => db.rpc("admin_subscription_request_approve", { p_request_id: requestId, p_note: note ?? "" })),
  reject: (requestId: string, reason: string) =>
    call((db) => db.rpc("admin_subscription_request_reject", { p_request_id: requestId, p_reason: reason })),
  planUpsert: (plan: Json) => call((db) => db.rpc("admin_plan_upsert", { p_plan: plan })),
  methodUpsert: (method: Json) => call((db) => db.rpc("admin_payment_method_upsert", { p_method: method })),
  settingsSet: (settings: Json) => call((db) => db.rpc("admin_platform_settings_set", { p_settings: settings })),
};

export type BillingRepo = typeof billingRepo;
