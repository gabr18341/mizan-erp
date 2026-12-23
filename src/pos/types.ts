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
  /** the item's category (pos_items_json sends it; optional for fixtures and an older payload): the till's category chips */
  category_id?: string | null;
  kind: "stock" | "service";
  base_unit_id: string;
  price_currency: "SDG" | "USD";
  tax_id: string | null;
  track_batches: boolean;
  is_weighed: boolean;
  scale_code: string | null;
  is_active: boolean;
  /**
   * T009 (migration 20270123000015); absent from an older server or a device's cache of before: sold as before, in the base unit, with no lowest price and
   * no picture. sale_unit_id: units.id; min_sale_price: per base unit, in price_currency; thumb_path: the object the till keeps a copy of (item-thumbs.ts).
   */
  is_sellable?: boolean;
  sale_unit_id?: string | null;
  min_sale_price?: number | string | null;
  thumb_path?: string | null;
  units: { id: string; unit_id: string; factor: number | string; barcodes: string[]; prices: { price_list_id: string; price: number | string }[] }[];
};

/** A unit of measure. allows_fractions (R54) is optional: pos_common_json does not send it yet (see client-service fractionError). */
export type ServerUnit = { id: string; name_ar: string; name_en: string | null; is_active: boolean; allows_fractions?: boolean };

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
  /**
   * M5 (migration 20270121000005): what a later receipt may print of its buyer. Optional: an older server, or a device's cache written before
   * M5, has none of them (customerLegal in local-repository.ts reads an absent key as unknown / null). The server never sends the national ID,
   * the e-mail or the contact person, and the device never keeps them.
   */
  customer_type?: "individual" | "company";
  tax_number?: string | null;
  commercial_registration?: string | null;
  /** T009 (20270123000002): where his WhatsApp messages go; absent from an older server or cache, null = to `phone` */
  whatsapp?: string | null;
  /** T009 (20270123000019): what the till's search finds him by besides; absent from an older server or cache */
  phone2?: string | null;
  name_en?: string | null;
};

export type ServerUser = {
  member_id: string;
  user_id: string;
  name: string | null;
  role: string;
  /** the member's OFFLINE POS PIN (bcrypt), present only for a member who set one (pos_pin_set); without it the member can
   * neither sign in on the till nor approve offline */
  pos_pin_hash?: string;
  permissions: ServerPermission[];
};

/** An active item category of the company (pos_common_json `categories`, migration 20270113000024): the till's filter chips. */
export type ServerCategory = { id: string; name_ar: string; name_en: string | null; parent_id: string | null };

/** An account a drawer movement may book against (bootstrap / delta `cash_counters`). */
export type CashCounter = { account_id: string; kind: "expense" | "cash" | "bank"; code: string; name_ar: string; name_en: string | null };

export type ServerTax = { id: string; name_ar: string; rate: number | string; is_inclusive: boolean; is_active: boolean };

export type PosCommon = {
  /** last_number: the highest invoice number of this terminal the server knows (the device continues after max(local, it)) */
  terminal: { id: string; code: string; name: string; branch_id: string; last_number?: number };
  /**
   * logo_path (Task 6): the object in company-logos the till keeps for offline printing (logo-cache.ts); null = no logo.
   * M3 (migration 20270121000003): the legal identity the receipt prints (null = not set). Optional: an older server, or a device's cache
   * written before M3, has none of them (receipt-core.ts companyIdentity reads an absent key as null).
   */
  company: {
    id: string; name: string; base_currency: string; timezone: string; logo_path: string | null; settings: Record<string, unknown>;
    legal_name?: string | null; name_en?: string | null; tax_number?: string | null; commercial_registration?: string | null;
    address?: string | null; city?: string | null; country?: string | null; phone?: string | null; email?: string | null;
  };
  subscription_ends_at: string | null;
  branch: { id: string; code: string; name_ar: string; name_en: string | null; address: string | null; phone: string | null; settings: Record<string, unknown> };
  warehouse: { id: string; code: string; name_ar: string } | null;
  cash_account_id: string | null;
  rates: { USD: number | string | null };
  taxes: ServerTax[];
  units: ServerUnit[];
  price_lists: { id: string; name_ar: string; name_en: string | null; is_default: boolean }[];
  users: ServerUser[];
  cash_counters?: CashCounter[];
  quick_buttons: { id: string; item_id: string; item_unit_id: string | null; position: number; label: string | null }[];
  /** absent from an older server: the till then shows no category chips (only «all» and «favourites») */
  categories?: ServerCategory[];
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
  /** how the back office closed it (fix wave 6 round 1; absent from an older server): retry, discard (a rejected document),
   *  reviewed (a review accepted), attached (a SHIFT_UNKNOWN review closed when its shift arrived) */
  resolution?: "retry" | "discard" | "reviewed" | "attached" | "superseded" | null;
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
  shift_client_uuid: string;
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
  /**
   * M7 (fix round 1): the buyer as the receipt prints him, kept on the LOCAL invoice at the sale (the cached customer's name, tax number and
   * commercial registration then; null = the cash customer or none), so a reprint never prints newer data. Local only: protocol.ts
   * (syncPayloadOf) leaves it out of the upload, pos_sync's payload is unchanged. Absent on an invoice of an older build (the print falls
   * back to the cache: receipt-core receiptBuyer). Not indexed (no Dexie version change).
   */
  printedCustomer?: PrintedCustomer | null;
  /**
   * T007 Task 3 (T7-A1): the seller as the receipt prints it, kept on the LOCAL invoice at the sale (the cached company's name and legal
   * identity then), so a reprint never prints a profile filled or changed later. Local only, like printedCustomer: protocol.ts
   * LOCAL_ONLY_KEYS leaves it out of the upload (the server stamps its own seller at pos_sync: the accepted limit of T7-A1). Absent on an
   * invoice of an older build: the print then shows the cached company NAME only (receipt-core receiptSeller). Not indexed.
   */
  printedSeller?: PrintedSeller;
};

/** T7-A1: what a POS invoice keeps of its seller for its prints (the cached company's fields at the sale; never its email or bank). */
export type PrintedSeller = {
  name: string; legal_name: string | null; name_en: string | null; tax_number: string | null; commercial_registration: string | null;
  address: string | null; city: string | null; country: string | null; phone: string | null;
};

/** M7: what a POS invoice keeps of its buyer for its prints (never a national ID: the server never sends it to a till). */
export type PrintedCustomer = { name: string; taxNumber: string | null; commercialRegistration: string | null };

export type PosShiftDoc = { client_uuid: string; cashier_member_id: string; opened_at: string; opening_cash: Dec };
export type PosCashMovementDoc = {
  client_uuid: string; shift_client_uuid: string; kind: "in" | "out"; amount: Dec; counter_account_id: string; reason?: string; created_at: string;
};
export type PosShiftCloseDoc = { shift_client_uuid: string; closed_at: string; counted_cash: Dec; expected_cash: Dec };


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
  /** the last error: a server code (rejected), or why the head of the queue keeps failing (protocol STUCK_CODES) */
  lastError?: string;
  /** the server's error_detail of a rejection (shown to the cashier through its code only) */
  issueId?: string;
  /** posted but held for review: the review codes the server listed (protocol REVIEW_CODES) */
  reviewCodes?: string[];
  /** the review was closed on the server: accepted by the manager ('reviewed') or closed when its shift arrived ('attached') */
  reviewOutcome?: "reviewed" | "attached";
  /** a refused shift close another close of the same shift replaced (resolution 'superseded'): never posted, nothing to do */
  superseded?: boolean;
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
export type LocalShift = { client_uuid: string; cashier_member_id: string; opened_at: string; opening_cash: Dec; status: "open" | "closed"; closed_at?: string;
  /** closed on the server (a supervisor's online close) or its open discarded there: the till learned it from bootstrap / delta (O41) */
  closed_remotely?: boolean };
/** member: who parked it (round 1, minor 2): another member's cart is resumed without its approvals; absent on carts of an older build */
export type HeldCart = { id: string; saved_at: string; cart: unknown; member?: string };
