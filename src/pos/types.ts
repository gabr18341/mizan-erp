// The device side of the POS (TRD 04): the shapes the server sends (pos_bootstrap / pos_delta), the documents the device
// keeps and uploads (pos_sync), and the local IndexedDB rows. Amounts are decimal STRINGS everywhere (TRD 04 §2).

export type Dec = string;
export type PaymentMethod = "cash" | "bank" | "credit" | "cash_usd";

// ---------------------------------------------------------------- what the server sends
export type ServerPermission =
  | "pos.use"
  | "pos.price.override"
  | "pos.sync.resolve"
  | "sales.discount.approve"
  | "sales.credit.override";

export type ServerItem = {
  id: string;
  code: string;
  name_ar: string;
  name_en: string | null;
  kind: "stock" | "service";
  base_unit_id: string;
  price_currency: "SDG" | "USD";
  tax_id: string | null;
  track_batches: boolean;
  is_weighed: boolean;
  scale_code: string | null;
  is_active: boolean;
  units: { id: string; unit_id: string; factor: number | string; barcodes: string[]; prices: { price_list_id: string; price: number | string }[] }[];
};

export type ServerCustomer = {
  id: string;
  code: string | null;
  name: string;
  phone: string | null;
  currency: "SDG" | "USD";
  price_list_id: string | null;
  credit_limit: number | string | null;
  payment_terms_days: number | null;
  is_cash_customer: boolean;
  is_active: boolean;
  balance: number | string;
};

export type ServerUser = {
  member_id: string;
  user_id: string;
  name: string | null;
  role: string;
  pin_hash: string | null;
  permissions: ServerPermission[];
};

export type ServerTax = { id: string; name_ar: string; rate: number | string; is_inclusive: boolean; is_active: boolean };

export type PosCommon = {
  terminal: { id: string; code: string; name: string; branch_id: string };
  company: { id: string; name: string; base_currency: string; timezone: string; settings: Record<string, unknown> };
  subscription_ends_at: string | null;
  branch: { id: string; code: string; name_ar: string; name_en: string | null; address: string | null; phone: string | null; settings: Record<string, unknown> };
  warehouse: { id: string; code: string; name_ar: string } | null;
  cash_account_id: string | null;
  rates: { USD: number | string | null };
  taxes: ServerTax[];
  units: { id: string; name_ar: string; name_en: string | null; is_active: boolean }[];
  price_lists: { id: string; name_ar: string; name_en: string | null; is_default: boolean }[];
  users: ServerUser[];
  quick_buttons: { id: string; item_id: string; item_unit_id: string | null; position: number; label: string | null }[];
  open_shift: { id: string; opened_at: string; opening_cash: number | string; cashier_member_id: string } | null;
  server_time: string;
};

export type PosBootstrap = PosCommon & {
  items: ServerItem[];
  stock: { item_id: string; qty: number | string; batches: { batch_id: string; batch_no: string; expiry_date: string | null; qty: number | string }[] }[];
  customers: ServerCustomer[];
};

export type PosIssueState = {
  issue_id: string;
  client_uuid: string;
  doc_type: "invoice" | "shift" | "cash_movement" | "shift_close";
  kind: "rejected" | "review";
  status: "open" | "resolved" | "discarded";
  invoice_id: string | null;
  invoice_number: string | null;
};

export type PosDelta = PosCommon & {
  items: ServerItem[];
  deleted_items: string[];
  customers: ServerCustomer[];
  issues: PosIssueState[];
};

// ---------------------------------------------------------------- what the device uploads (TRD 04 §4-§6)
export type PosInvoiceLine = {
  item_id: string;
  item_unit_id: string;
  qty: Dec;
  unit_price: Dec;
  discount: Dec;
  tax_id: string | null;
  tax_amount: Dec;
  line_total: Dec;
  weight_from_barcode: boolean;
};

export type PosPayment = { method: PaymentMethod; amount: Dec; currency: "SDG" | "USD"; reference?: string };

export type PosInvoice = {
  client_uuid: string;
  number: string;
  shift_client_uuid?: string;
  cashier_member_id: string;
  approver_member_id?: string;
  client_created_at: string;
  customer_id: string | null;
  currency: "SDG";
  rate_used?: { USD: Dec; effective_at: string };
  lines: PosInvoiceLine[];
  discount: Dec;
  totals: { subtotal: Dec; discount_total: Dec; tax_total: Dec; total: Dec };
  payments: PosPayment[];
  change_due: Dec;
  type: "invoice";
  share_token: string;
};

export type PosShiftDoc = { client_uuid: string; cashier_member_id: string; opened_at: string; opening_cash: Dec };
export type PosCashMovementDoc = { client_uuid: string; shift_client_uuid: string; kind: "in" | "out"; amount: Dec; reason?: string; created_at: string };
export type PosShiftCloseDoc = { shift_client_uuid: string; closed_at: string; counted_cash: Dec; expected_cash: Dec };

export type PosBatch = {
  shifts?: PosShiftDoc[];
  cash_movements?: PosCashMovementDoc[];
  invoices?: PosInvoice[];
  shift_closes?: PosShiftCloseDoc[];
};

export type SyncStatus = "posted" | "duplicate" | "rejected" | "discarded";
export type SyncResult = {
  client_uuid: string;
  status: SyncStatus;
  id?: string;
  number?: string;
  issue_id?: string;
  error_code?: string;
  warnings?: { code: string; detail?: unknown }[];
};
export type SyncResponse = { results: SyncResult[]; server_time: string };

// ---------------------------------------------------------------- local rows
export type OutboxKind = "shift" | "cash_movement" | "invoice" | "shift_close";
export type OutboxStatus = "pending" | "sending" | "synced" | "rejected" | "discarded";

/** One document waiting for (or done with) the upload. The key is the document's client_uuid (UUIDv7: time ordered). */
export type OutboxEntry = {
  key: string;
  kind: OutboxKind;
  doc: PosInvoice | PosShiftDoc | PosCashMovementDoc | PosShiftCloseDoc;
  status: OutboxStatus;
  attempts: number;
  lastError?: string;
  issueId?: string;
  serverId?: string;
  syncedAt?: string;
  /** for the credit check: the customer and the credit amount of an invoice */
  customerId?: string | null;
  credit?: Dec;
};

export type LocalItem = Omit<ServerItem, "units"> & { units: { id: string; unit_id: string; factor: Dec }[] };
export type LocalBarcode = { barcode: string; item_id: string; item_unit_id: string };
export type LocalPrice = { item_unit_id: string; price_list_id: string; item_id: string; price: Dec };
export type LocalCustomer = Omit<ServerCustomer, "credit_limit" | "balance"> & { credit_limit: Dec | null; balance: Dec; snapshot_at: string };
export type LocalUser = ServerUser;
export type LocalShift = { client_uuid: string; cashier_member_id: string; opened_at: string; opening_cash: Dec; status: "open" | "closed"; closed_at?: string };
export type HeldCart = { id: string; saved_at: string; cart: unknown };
