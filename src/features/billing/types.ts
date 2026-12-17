import type { Period, PlanPrice, SubState } from "./price-model";

export type RequestStatus = "pending" | "approved" | "rejected";

export type PaymentMethod = {
  id: string;
  nameAr: string;
  nameEn: string | null;
  bankName: string | null;
  accountHolder: string | null;
  accountNumber: string | null;
  instructionsAr: string | null;
  instructionsEn: string | null;
};

export type RequestRow = {
  id: string;
  number: string;
  status: RequestStatus;
  planCode: string;
  period: Period;
  extraBranches: number;
  extraUsers: number;
  currency: string;
  total: number;
  amountPaid: number;
  methodName: string;
  transactionNo: string;
  transferDate: string;
  rejectReason: string | null;
  receiptNumber: string | null;
  periodStart: string | null;
  periodEnd: string | null;
  createdAt: string;
  decidedAt: string | null;
};

/** subscription_overview: everything the «الاشتراك» page shows (settings.manage). */
export type SubscriptionOverview = {
  company: {
    id: string;
    name: string;
    status: string;
    state: SubState;
    planCode: string | null;
    endsAt: string;
    writeUntil: string;
    referenceCode: string;
    maxBranches: number;
    maxUsers: number | null;
    extraBranches: number;
    extraUsers: number;
  };
  usage: { branches: number; users: number; terminals: number };
  plans: PlanPrice[];
  methods: PaymentMethod[];
  whatsappNumber: string | null;
  requests: RequestRow[];
};

export type AdminPlan = PlanPrice & { isActive: boolean; sort: number };
export type AdminMethod = PaymentMethod & { isActive: boolean; sort: number };
export type AdminBilling = { plans: AdminPlan[]; methods: AdminMethod[]; whatsappNumber: string | null; pendingCount: number };

export type AdminRequest = RequestRow & {
  planName: string;
  planPrice: number;
  extraBranchPrice: number;
  extraUserPrice: number;
  maxBranches: number;
  maxUsers: number | null;
  receiptPath: string;
  adminNote: string | null;
  companyId: string;
  companyName: string;
  companyStatus: string;
  referenceCode: string;
};
