import { describe, expect, it, vi } from "vitest";
import { ok } from "@/lib/actions/result";
import { makeBillingService } from "../service";
import type { BillingRepo } from "../repository";
import type { SubscriptionOverview } from "../types";

const overview: SubscriptionOverview = {
  company: { id: "c1", name: "بقالة الأمل", status: "trial", state: "trial", planCode: null, endsAt: "", writeUntil: "", referenceCode: "MZ-C1",
    maxBranches: 3, maxUsers: 10, extraBranches: 0, extraUsers: 0 },
  usage: { branches: 1, users: 1, terminals: 0 },
  plans: [{ code: "dukkan", name: "دكان", nameEn: null, maxBranches: 1, maxUsers: 3, maxTerminals: 1, priceMonthly: 12, priceYearly: 100,
    extraBranchMonthly: 5, extraUserMonthly: 2, currency: "USD" }],
  methods: [],
  whatsappNumber: null,
  requests: [{ id: "r1", number: "SR-000007", status: "pending", planCode: "dukkan", period: "month", extraBranches: 1, extraUsers: 0, currency: "USD",
    total: 17, amountPaid: 17, methodName: "بنكك", transactionNo: "TX-9", transferDate: "2027-01-19", rejectReason: null, receiptNumber: null,
    periodStart: null, periodEnd: null, createdAt: "", decidedAt: null, mode: "renew", periodPrice: 17, quote: null, approvedQuote: null }],
  current: null,
  currentQueued: false,
  now: "2027-01-19T09:00:00Z",
  credit: { balances: [], movements: [] },
};

function make(repo: Partial<BillingRepo>) {
  const send = vi.fn().mockResolvedValue({ sent: true });
  return { svc: makeBillingService(repo as BillingRepo, send), send };
}

describe("notifyNewRequest (owner decision 6b)", () => {
  it("mails the request details with the /admin link", async () => {
    const { svc, send } = make({ overview: vi.fn().mockResolvedValue(ok(overview)) });
    await svc.notifyNewRequest("c1", { id: "r1", number: "SR-000007", status: "pending", total: 17, currency: "USD", replayed: false }, "https://app.test");
    expect(send).toHaveBeenCalledWith(expect.objectContaining({
      number: "SR-000007", companyName: "بقالة الأمل", planName: "دكان", transactionNo: "TX-9", adminUrl: "https://app.mizan-erp-sd.com/admin#requests",
    }));
  });
  it("a replayed request is not mailed again", async () => {
    const { svc, send } = make({ overview: vi.fn() });
    expect(await svc.notifyNewRequest("c1", { id: "r1", number: "x", status: "pending", total: 1, currency: "USD", replayed: true }, null))
      .toEqual({ sent: false, reason: "replayed" });
    expect(send).not.toHaveBeenCalled();
  });
  it("never throws, whatever fails", async () => {
    const { svc } = make({ overview: vi.fn().mockRejectedValue(new Error("db down")) });
    const err = vi.spyOn(console, "error").mockImplementation(() => {});
    await expect(svc.notifyNewRequest("c1", { id: "r1", number: "x", status: "pending", total: 1, currency: "USD", replayed: false }, null))
      .resolves.toEqual({ sent: false, reason: "unexpected" });
    err.mockRestore();
  });
});

describe("submit payload", () => {
  it("maps the form to the RPC keys", async () => {
    const submit = vi.fn().mockResolvedValue(ok(null));
    const { svc } = make({ submit });
    await svc.submit({ companyId: "c1", requestId: "q1", planCode: "dukkan", period: "year", extraBranches: 1, extraUsers: 2, paymentMethodId: "m1",
      transactionNo: "TX", transferDate: "2027-01-19", amount: 184, receiptPath: "c1/x.jpg" });
    expect(submit).toHaveBeenCalledWith("c1", { request_id: "q1", plan_code: "dukkan", period: "year", extra_branches: 1, extra_users: 2,
      payment_method_id: "m1", transaction_no: "TX", transfer_date: "2027-01-19", amount: 184, receipt_path: "c1/x.jpg" });
  });
  it("nothing due (T005 Task 10c): no payment key is sent", async () => {
    const submit = vi.fn().mockResolvedValue(ok(null));
    const { svc } = make({ submit });
    await svc.submit({ companyId: "c1", requestId: "q1", planCode: "dukkan", period: "month", extraBranches: 0, extraUsers: 0 });
    expect(submit).toHaveBeenCalledWith("c1", { request_id: "q1", plan_code: "dukkan", period: "month", extra_branches: 0, extra_users: 0 });
  });
});
