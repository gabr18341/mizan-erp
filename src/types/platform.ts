// View models returned by platformService reads and consumed by pages and components.
export type CompanyStatus = "trial" | "active" | "past_due" | "read_only" | "suspended";
export type MemberStatus = "invited" | "active" | "suspended";
export type TerminalStatus = "pending" | "active" | "revoked";

export type CompanySummary = { id: string; name: string; status: CompanyStatus };

export type BranchRow = {
  id: string;
  code: string;
  nameAr: string;
  nameEn: string | null;
  address: string | null;
  /** T009 */
  city?: string | null;
  phone: string | null;
  isActive: boolean;
  /** settings.max_discount_pct: the largest discount (percent of the invoice) a cashier gives without approval at this branch; null = 0 */
  maxDiscountPct?: string | null;
};

/** A normal warehouse (the transit warehouse is not listed: only transfers manage it). */
export type WarehouseRow = {
  id: string;
  branchId: string;
  code: string;
  nameAr: string;
  nameEn: string | null;
  /** T009: where it is; printed on the orders delivered to it and on its transfers */
  address?: string | null;
  /** the branch's default warehouse for sales (at most one per branch) */
  isDefaultSales: boolean;
  isActive: boolean;
};

export type MemberRow = {
  id: string;
  userId: string | null;
  email: string | null;
  role: string;
  status: MemberStatus;
  allBranches: boolean;
  branchIds: string[];
};

/** How far the person of an open invite got (member_invites, members.manage; T010). Times are ISO. */
export type InviteProgress = {
  expiresAt: string | null; expired: boolean;
  /** «none»: no e-mail was sent for this link (one issued before T010) */
  emailStatus: "none" | "sent" | "failed"; emailAt: string | null;
  openedAt: string | null;
  /** the page of this link asked for a code for him */
  codeAt: string | null;
  /** he read this link with his mailbox proved, and has not joined yet */
  provedAt: string | null;
  /** the address had its invitation e-mails of the day: a new link would go without one */
  capped: boolean;
};
/** What is known of a member's entry (member_invites, members.manage; T010). `acceptedAt`: null for who joined before T010 or never by an invite. */
export type MemberEntry = { /** the name he gave (profiles.full_name) */ name: string | null; acceptedAt: string | null; firstSeenAt: string | null; lastSignInAt: string | null };

/** member_invite_preview: what the holder of an invitation's link is told (T010). */
export type InvitePreview =
  | { state: "unknown" }
  | { state: "expired" | "cancelled" | "replaced"; companyName: string }
  /** `companyId`: only to a member of that company */
  | { state: "accepted"; companyName: string; companyId?: string }
  | {
      state: "open"; companyName: string; role: string; invitedEmail: string; inviterName: string | null; expiresAt: string;
      viewer: "none" | "invited" | "other" | "member"; companyId?: string;
      /**
       * only to the invited person himself (viewer «invited»): has his account a password that he chose, his name, and whether a code of this mailbox opened his
       * session after the invitation was sent and within the hour
       */
      hasPassword?: boolean; name?: string | null; proved?: boolean;
      /** his password was set in this very session, after that proof: nothing is left to ask */
      passwordFresh?: boolean;
      /** no password, because the one typed on another page before the mailbox was proved was not kept */
      passwordDropped?: boolean;
    };

/** my_invitations: the open invitations of the signed-in person's own confirmed e-mail, with no link (T010). */
export type OwnInvitation = { memberId: string; companyName: string; role: string; invitedEmail: string; inviterName: string | null; inviterEmail: string | null; expiresAt: string;
  /** a code or a link of this mailbox opened this session after the invitation was sent, and within the hour */
  proved: boolean };
export type OwnInvitations = { invitations: OwnInvitation[]; hasPassword: boolean; /** set in this very session: see InvitePreview */ passwordFresh: boolean; passwordDropped: boolean; name: string | null };

export type TerminalRow = {
  id: string;
  code: string;
  name: string;
  status: TerminalStatus;
  branchId: string;
  lastSeenAt: string | null;
};

/** maxTerminals / maxUsers: null = unlimited. */
export type PlanRow = { code: string; name: string; maxBranches: number; maxTerminals: number | null; maxUsers: number | null };

/** admin_member_find (fix round 1, I4): a member as support sees it to reset their PINs; nothing financial */
export type AdminMemberMatch = {
  member_id: string;
  role: string;
  status: string;
  full_name: string | null;
  email: string | null;
  has_pin: boolean;
  has_pos_pin: boolean;
};

export type AdminCompanyRow = {
  id: string;
  name: string;
  status: CompanyStatus;
  planCode: string | null;
  trialEndsAt: string | null;
  subscriptionEndsAt: string | null;
  maxBranches: number;
  /** null = unlimited */
  maxTerminals: number | null;
  maxUsers: number | null;
};

/**
 * What the app shell needs for one company. UX hints only: `can*` flags decide which links to show;
 * the RPCs and RLS remain the authority.
 */
export type ShellData = {
  /** Whole days left of the trial (negative once ended); null when the company is not on trial. */
  trialDaysLeft: number | null;
  userId: string;
  company: CompanySummary & { trialEndsAt: string; subscriptionEndsAt?: string | null };
  /**
   * T005 Task 10b: the renewal banner, decided on the server (src/features/billing/price-model renewalBanner, so the shell ships no billing
   * code): within 7 days of the end, in the grace, read-only or suspended; null otherwise. `days` = days left (to the end, or of the grace).
   */
  renewal?: { key: "trialEnding" | "ending" | "grace" | "readOnly" | "suspended"; tone: "warn" | "error"; days: number } | null;
  companies: CompanySummary[];
  role: string;
  allBranches: boolean;
  /** `createdAt` orders them for «the main branch» (the oldest one, the branch onboarding creates): see documentBranchId */
  branches: (Pick<BranchRow, "id" | "code" | "nameAr" | "nameEn" | "isActive"> & { createdAt?: string })[];
  can: ShellPermissions;
  /** true when the effective permissions could not be read: every hint is false (the most restrictive menu) and the shell says so */
  permissionsUnavailable?: true;
  /** T010: he accepted an invitation and opens the company for the first time: the shell says so once (member_first_seen) */
  firstVisit?: true;
};

/** Permission hints from the caller's EFFECTIVE permissions (role defaults + company overrides; UX only, the RPCs authorize every call). */
export type ShellPermissions = {
  settings: boolean;
  members: boolean;
  terminals: boolean;
  /** pos.use: the member sets their own offline POS PIN in the settings (fix wave 3 round 1) */
  posUse?: boolean;
  /** pos.sync.resolve: the POS sync-issue board «مراجعة نقطة البيع» (fix wave 6) */
  posSyncResolve?: boolean;
  /** audit.view: the audit log «سجل التدقيق» (audit_log_list; nav N4b item 10) */
  auditView?: boolean;
  /** sales.discount.approve / sales.credit.override / pos.price.override: closing a POS review of a discount / credit / typed price */
  discountApprove?: boolean;
  creditOverride?: boolean;
  priceOverride?: boolean;
  /** accounting.accounts.manage */
  accounts: boolean;
  /** accounting.journal.post */
  journal: boolean;
  /** accounting.period.close */
  periods: boolean;
  /** accounting.settings.manage (taxes) */
  accountingSettings: boolean;
  /** accounting.opening */
  opening: boolean;
  /** cash.vouchers.post */
  vouchers: boolean;
  /** cash.expense.post */
  expense: boolean;
  /** rates.manage */
  rates: boolean;
  /** reports.profit.view */
  reports: boolean;
  /**
   * T003 Task 9: the inventory area is offered to members who hold any inventory permission or use the POS (the catalog is
   * readable by every member; a cashier looks prices up). Which actions appear is decided by the three flags below.
   */
  inventory: boolean;
  /** inventory.items.manage (items, categories, units, import) */
  itemsManage: boolean;
  /** inventory.prices.manage (price lists, branch prices, bulk update) */
  pricesManage: boolean;
  /** inventory.cost.view: the only permission that may see item costs (cost is absent from the page otherwise). */
  costView: boolean;
  /** inventory.transfer: transfers, and write-off drafts (T003 9b) */
  stockTransfer: boolean;
  /** inventory.count */
  stockCount: boolean;
  /** inventory.count.post */
  stockCountPost: boolean;
  /** inventory.adjust: approves write-offs and transfer shortages */
  stockAdjust: boolean;
  /** inventory.opening (the opening stock screen also needs costView) */
  stockOpening: boolean;
  /** inventory.voucher: prepares manual stock issue / receipt vouchers (save, cancel); reading them also needs this, voucherPost or costView */
  stockVoucher: boolean;
  /** inventory.voucher.post: carries a voucher out (overridable per role in the inventory settings) */
  stockVoucherPost: boolean;
  /** inventory.delivery.post: hands sold goods over against a numbered note, and reverses one (T012; overridable per role) */
  deliveryPost?: boolean;
  /** inventory.receipt.post: receives the goods of purchases, and reads their numbered papers (T013; overridable per role). Not receiptPost, which collects from customers */
  goodsReceiptPost?: boolean;
  /** T004 sales: prepare an invoice, post it, collect from customers, take returns, read customers and their debts. */
  salesCreate: boolean;
  salesPost: boolean;
  receiptPost: boolean;
  returnPost: boolean;
  customersView: boolean;
  /** sales.customers.manage: adds and edits customers, stops and reactivates them (nav round N1) */
  customersManage?: boolean;
  /** sales.invoice.cancel: cancels an invoice, and the draft a refused sale left */
  salesCancel: boolean;
  /**
   * T005 Task 11 purchases: purchases.suppliers.manage, purchases.invoice.post, purchases.order.create, purchases.payment.post,
   * purchases.return.post, purchases.rate.override. Every purchase figure is cost (owner q8): the screens also need costView.
   */
  suppliersManage?: boolean;
  purchaseInvoice?: boolean;
  purchaseOrder?: boolean;
  purchasePayment?: boolean;
  purchaseReturn?: boolean;
  purchaseRate?: boolean;
  /**
   * T005 Task 12 HR: hr.view, hr.employees.manage, hr.attendance.manage, hr.advances.manage, hr.payroll.view, hr.payroll.prepare,
   * hr.payroll.post. Pay is read with hrPayrollView only (q9): the branch manager (attendance alone) sees «حضور اليوم» only.
   */
  hrView?: boolean;
  hrEmployees?: boolean;
  hrAttendance?: boolean;
  hrAdvances?: boolean;
  hrPayrollView?: boolean;
  hrPayrollPrepare?: boolean;
  hrPayrollPost?: boolean;
};

/** One POS quick button of a branch (pos_quick_buttons; nav round N4 item 6), with what the editor shows of its item. */
export type QuickButton = {
  itemId: string; itemUnitId: string | null; label: string | null; code: string; name: string; itemActive: boolean;
  /** the item's units (to change the button's unit); empty when not readable */
  units: { id: string; name: string }[];
};
