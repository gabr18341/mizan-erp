import type { BranchRow, InviteProgress, MemberEntry, MemberRow, ShellData } from "@/types/platform";

// Fabricated sample data for design previews only. Never read from or written to the database.
const B1 = "11111111-1111-4111-8111-111111111111";
const B2 = "22222222-2222-4222-8222-222222222222";
const C = "33333333-3333-4333-8333-333333333333";

export const sampleShell: ShellData = {
  userId: "44444444-4444-4444-8444-444444444444",
  trialDaysLeft: 12,
  company: { id: C, name: "بقالة الأمل", status: "trial", trialEndsAt: "2026-12-10T00:00:00Z" },
  companies: [{ id: C, name: "بقالة الأمل", status: "trial" }],
  role: "owner",
  allBranches: true,
  branches: [
    { id: B1, code: "MAIN", nameAr: "الفرع الرئيسي", nameEn: "Main branch", isActive: true },
    { id: B2, code: "KH", nameAr: "فرع الخرطوم", nameEn: "Khartoum branch", isActive: true },
  ],
  can: {
    settings: true, members: true, terminals: true, accounts: true, journal: true, periods: true,
    accountingSettings: true, opening: true, vouchers: true, expense: true, rates: true, reports: true,
    inventory: true, itemsManage: true, pricesManage: true, costView: true,
    stockTransfer: true, stockCount: true, stockCountPost: true, stockAdjust: true, stockOpening: true, stockVoucher: true, stockVoucherPost: true, deliveryPost: true, goodsReceiptPost: true, salesCreate: true, salesPost: true, receiptPost: true, returnPost: true, customersView: true, customersManage: true, salesCancel: true, auditView: true,
  },
};

export const sampleBranches: Pick<BranchRow, "id" | "nameAr" | "nameEn">[] = sampleShell.branches;

export const sampleMembers: MemberRow[] = [
  { id: "m1", userId: sampleShell.userId, email: null, role: "owner", status: "active", allBranches: true, branchIds: [] },
  { id: "m2", userId: "u2", email: "cashier.omdurman@nile-trading.example", role: "cashier", status: "active", allBranches: false, branchIds: [B2] },
  { id: "m3", userId: null, email: "accountant@example.test", role: "accountant", status: "invited", allBranches: true, branchIds: [] },
];

/** The members page of T010: one invitation in each state it can be in, and members who came in, or have not yet. */
export const sampleInviteMembers: MemberRow[] = [
  sampleMembers[0],
  { ...sampleMembers[1] },
  { id: "m4", userId: "u4", email: "store@example.test", role: "storekeeper", status: "active", allBranches: false, branchIds: [B2] },
  ...(["sent", "failed", "opened", "signup", "expired", "unsent", "confirmed", "capped", "full"] as const).map((k, i): MemberRow => ({
    id: `i-${k}`, userId: null, email: ["sara", "omer", "huda", "khalid", "mona", "yasir", "amna", "ali", "nour"][i] + ".accounts@nile-trading.example", role: ["cashier", "accountant", "storekeeper", "cashier", "hr", "branch_manager", "cashier", "cashier", "cashier"][i],
    status: "invited", allBranches: i === 1 || i === 4, branchIds: i === 1 || i === 4 ? [] : [B2],
  })),
];
const live = { expiresAt: "2026-12-31T09:00:00Z", expired: false, emailStatus: "sent" as const, emailAt: "2026-12-24T09:12:00Z", openedAt: null, codeAt: null, provedAt: null, capped: false };
export const sampleProgress: { invites: Record<string, InviteProgress>; members: Record<string, MemberEntry> } = {
  invites: {
    "i-sent": live, "i-full": { ...live, capped: true }, "i-failed": { ...live, emailStatus: "failed" }, "i-opened": { ...live, openedAt: "2026-12-24T10:40:00Z" },
    "i-signup": { ...live, openedAt: "2026-12-24T10:40:00Z", codeAt: "2026-12-24T10:43:00Z" },
    "i-confirmed": { ...live, openedAt: "2026-12-24T10:40:00Z", codeAt: "2026-12-24T10:43:00Z", provedAt: "2026-12-24T10:44:00Z" },
    "i-expired": { ...live, expired: true, expiresAt: "2026-12-20T08:00:00Z" }, "i-capped": { ...live, emailStatus: "none", emailAt: null, capped: true }, "i-unsent": { ...live, emailStatus: "none", emailAt: null },
  },
  members: {
    m1: { name: "أحمد الطيب", acceptedAt: null, firstSeenAt: null, lastSignInAt: "2026-12-24T06:05:00Z" },
    m2: { name: "سارة أحمد", acceptedAt: "2026-12-18T12:30:00Z", firstSeenAt: "2026-12-18T12:31:00Z", lastSignInAt: "2026-12-24T07:15:00Z" },
    m4: { name: null, acceptedAt: "2026-12-24T08:20:00Z", firstSeenAt: null, lastSignInAt: "2026-12-24T08:19:00Z" },
  },
};
