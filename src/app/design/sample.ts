import type { BranchRow, MemberRow, ShellData } from "@/types/platform";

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
    stockTransfer: true, stockCount: true, stockCountPost: true, stockAdjust: true, stockOpening: true, stockVoucher: true, stockVoucherPost: true, salesCreate: true, salesPost: true, receiptPost: true, returnPost: true, customersView: true, customersManage: true, salesCancel: true, auditView: true,
  },
};

export const sampleBranches: Pick<BranchRow, "id" | "nameAr" | "nameEn">[] = sampleShell.branches;

export const sampleMembers: MemberRow[] = [
  { id: "m1", userId: sampleShell.userId, email: null, role: "owner", status: "active", allBranches: true, branchIds: [] },
  { id: "m2", userId: "u2", email: "cashier@example.test", role: "cashier", status: "active", allBranches: false, branchIds: [B2] },
  { id: "m3", userId: null, email: "accountant@example.test", role: "accountant", status: "invited", allBranches: true, branchIds: [] },
];
