import type { Period, PlanPrice, SubState } from "./price-model";
import type { CurrentPeriod, Quote } from "./proration";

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
  /** the amount DUE at submit (after proration and credit; T005 Task 10c) */
  total: number;
  amountPaid: number;
  /** null when nothing was due (no transfer) */
  methodName: string | null;
  transactionNo: string | null;
  transferDate: string | null;
  mode: "renew" | "change";
  periodPrice: number;
  /** the calculation shown at submit, and the one recomputed at approval */
  quote: Quote | null;
  approvedQuote: Quote | null;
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
  /** T005 Task 10c: the current paid period (the basis of a change), whether a later period is already paid, the company credit */
  current: CurrentPeriod | null;
  currentQueued: boolean;
  /** the server's clock when the page was read (the quote counts the days left from it) */
  now: string;
  credit: { balances: { currency: string; balance: number }[]; movements: CreditMovement[] };
};

export type CreditMovement = { id: string; amount: number; currency: string; reason: "downgrade" | "applied"; createdAt: string; requestNumber: string };
export type CompanyCredit = {
  companyId: string;
  companyName: string;
  currency: string;
  balance: number;
  movements: { amount: number; reason: "downgrade" | "applied"; createdAt: string; requestNumber: string }[];
};

export type AdminPlan = PlanPrice & { isActive: boolean; sort: number };
export type AdminMethod = PaymentMethod & { isActive: boolean; sort: number };
export type AdminBilling = { plans: AdminPlan[]; methods: AdminMethod[]; whatsappNumber: string | null; pendingCount: number; credits: CompanyCredit[]; creditsTruncated: boolean };

export type AdminRequest = RequestRow & {
  planName: string;
  planPrice: number;
  extraBranchPrice: number;
  extraUserPrice: number;
  maxBranches: number;
  maxUsers: number | null;
  receiptPath: string | null;
  adminNote: string | null;
  baseNumber: string | null;
  /** pending only: what approving now would compute (days moved, the credit now) */
  quoteNow: Quote | null;
  /** fix round 1 (m3): approving now would be refused status/stale (the company's period changed since sending) */
  staleNow: boolean;
  creditBalance: number;
  companyId: string;
  companyName: string;
  companyStatus: string;
  referenceCode: string;
};
