import "server-only";
import type { Json } from "@/types/database";
import type { ActionResult } from "@/lib/actions/result";
import { billingRepo } from "./repository";
import type { BillingRepo } from "./repository";
import { sendRequestEmail } from "./mailer";
import { adminRequestsUrl } from "./email-payload";
import { normalizePhone } from "@/lib/whatsapp";
import type { SendResult } from "./mailer";
import type { ApproveInput, MethodInput, PlanInput, RejectInput, SettingsInput, SubmitRequestInput } from "./schemas";

type Res = Promise<ActionResult<Json>>;
export type SubmitResult = { id: string; number: string; status: string; total: number; currency: string; replayed: boolean };

/**
 * Subscriptions service: camelCase inputs -> RPC payloads, and the e-mail after a new request. No permission or business rule here: the
 * RPCs authorize and validate. The repository and the mailer are injected for tests.
 */
export function makeBillingService(repo: BillingRepo, send: typeof sendRequestEmail = sendRequestEmail) {
  return {
    overview: (companyId: string) => repo.overview(companyId),
    uploadReceipt: (companyId: string, file: File) => repo.uploadReceipt(companyId, file),
    signReceipt: (path: string) => repo.signReceipt(path),
    submit: (i: SubmitRequestInput): Res =>
      repo.submit(i.companyId, {
        request_id: i.requestId, plan_code: i.planCode, period: i.period, extra_branches: i.extraBranches, extra_users: i.extraUsers,
        // T005 Task 10c: only the payment keys given (none when nothing is due)
        ...(i.paymentMethodId !== undefined ? { payment_method_id: i.paymentMethodId } : {}),
        ...(i.transactionNo !== undefined ? { transaction_no: i.transactionNo } : {}),
        ...(i.transferDate !== undefined ? { transfer_date: i.transferDate } : {}),
        ...(i.amount !== undefined ? { amount: i.amount } : {}),
        ...(i.receiptPath !== undefined ? { receipt_path: i.receiptPath } : {}),
      }),

    /**
     * The e-mail to the platform team for a request just created (never for a replay). Reads the page data again with the owner's session
     * for the company and plan names; any failure is logged and swallowed (owner decision 6b).
     */
    async notifyNewRequest(companyId: string, result: SubmitResult, origin: string | null): Promise<SendResult> {
      if (result.replayed) return { sent: false, reason: "replayed" };
      try {
        const o = await repo.overview(companyId);
        if (!o.ok) return { sent: false, reason: "overview" };
        const r = o.data.requests.find((x) => x.id === result.id);
        if (!r) return { sent: false, reason: "not_found" };
        const plan = o.data.plans.find((p) => p.code === r.planCode);
        return await send({
          requestId: r.id, number: r.number, companyName: o.data.company.name, referenceCode: o.data.company.referenceCode,
          planName: plan?.name ?? r.planCode, period: r.period, extraBranches: r.extraBranches, extraUsers: r.extraUsers, total: r.total,
          amountPaid: r.amountPaid, currency: r.currency, methodName: r.methodName, transactionNo: r.transactionNo, transferDate: r.transferDate,
          adminUrl: adminRequestsUrl(origin), mode: r.mode, creditUsed: r.quote?.creditUsed ?? 0, creditEarned: r.quote?.creditEarned ?? 0,
        });
      } catch {
        console.error("subscription email failed", { reason: "unexpected" });
        return { sent: false, reason: "unexpected" };
      }
    },

    // ---------------------------------------------------------- platform admins
    adminOverview: () => repo.adminOverview(),
    adminRequests: (filters?: Parameters<BillingRepo["adminRequests"]>[0]) => repo.adminRequests(filters),
    approve: (i: ApproveInput): Res => repo.approve(i.requestId, i.note ?? null),
    reject: (i: RejectInput): Res => repo.reject(i.requestId, i.reason),
    planUpsert: (p: PlanInput): Res =>
      repo.planUpsert({
        code: p.code, name: p.name, name_en: p.nameEn ?? null, max_branches: p.maxBranches, max_users: p.maxUsers, max_terminals: p.maxTerminals,
        price_monthly: p.priceMonthly, price_yearly: p.priceYearly, extra_branch_monthly: p.extraBranchMonthly,
        extra_user_monthly: p.extraUserMonthly, currency: p.currency, is_active: p.isActive, sort: p.sort,
      }),
    methodUpsert: (m: MethodInput): Res =>
      repo.methodUpsert({
        ...(m.id ? { id: m.id } : {}), name_ar: m.nameAr, name_en: m.nameEn ?? null, bank_name: m.bankName ?? null,
        account_holder: m.accountHolder ?? null, account_number: m.accountNumber ?? null, instructions_ar: m.instructionsAr ?? null,
        instructions_en: m.instructionsEn ?? null, is_active: m.isActive, sort: m.sort,
      }),
    // stored as the digits wa.me opens (country code first), never as typed
    settingsSet: (s: SettingsInput): Res => repo.settingsSet({ whatsapp_number: s.whatsappNumber ? normalizePhone(s.whatsappNumber) : null }),
  };
}

export const billingService = makeBillingService(billingRepo);
