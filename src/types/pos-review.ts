// The back-office board of the POS sync issues (fix wave 6): what the device could not post (kind 'rejected') and what posted but waits
// for a manager's decision (kind 'review'). Read from public.sync_issues under RLS (pos.sync.resolve at the issue's branch) and acted on
// with sync_issue_resolve (migration 20270112000006). Never cost: the device payload carries none.

export type IssueKind = "rejected" | "review";
export type IssueStatus = "open" | "resolved" | "discarded";
export type IssueDocType = "invoice" | "shift" | "cash_movement" | "shift_close";
/** retry: posted again; discard: a rejected document dropped; reviewed: a review accepted; attached: a SHIFT_UNKNOWN review closed when its shift arrived */
export type IssueResolution = "retry" | "discard" | "reviewed" | "attached" | "superseded";
/** The board's views: open rejected documents, open reviews, and everything closed. */
export type IssueTab = "rejected" | "review" | "done";

/** A member as the board names them: the invite e-mail, else the role's name. */
export type IssuePerson = { email: string | null; role: string };

export type IssueRow = {
  id: string;
  branchId: string;
  terminalId: string;
  /** "<code> · <name>" of the terminal, or null when it cannot be read */
  terminal: string | null;
  docType: IssueDocType;
  kind: IssueKind;
  status: IssueStatus;
  createdAt: string;
  /** the server's codes: the refusal (rejected) or every review code (review) */
  codes: string[];
  /** the device's invoice number, or the posted invoice's */
  number: string | null;
  /** the document's money figure: an invoice's total, a movement's amount, a shift's opening cash, a close's counted cash (SDG) */
  amount: string | null;
  /** the cashier the document acts for (an invoice's or shift's named cashier; a movement's or close's shift cashier when known) */
  cashierMemberId: string | null;
  uploaderMemberId: string;
  invoiceId: string | null;
  resolution: IssueResolution | null;
  resolvedAt: string | null;
  resolvedByMemberId: string | null;
  resolutionNote: string | null;
};

/** The shift a document belongs to, as the server knows it (null fields: it has not arrived). */
export type IssueShift = { id: string; cashierMemberId: string; openedAt: string; status: string; closedAt: string | null } | null;

export type IssueDetail = IssueRow & {
  clientUuid: string;
  errorCode: string;
  errorDetail: unknown;
  /** what the device sent, never changed by the server */
  devicePayload: Record<string, unknown>;
  shift: IssueShift;
};

/** Names of what a device document refers to (items, units, customers, batches, accounts), by id. Never cost. */
export type IssueNames = {
  items: Record<string, { code: string; nameAr: string; nameEn: string | null; trackBatches: boolean }>;
  /** item_unit id -> its unit's name and item */
  itemUnits: Record<string, { itemId: string; nameAr: string; nameEn: string | null }>;
  customers: Record<string, { code: string; name: string }>;
  batches: Record<string, { batchNo: string; expiry: string | null }>;
  accounts: Record<string, { code: string; nameAr: string }>;
};

export type IssueCounts = { rejected: number; review: number };
