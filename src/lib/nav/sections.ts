import type { IconName } from "@/components/ui/Icon";
import type { ShellData, ShellPermissions } from "@/types/platform";

/**
 * The one list of the app's areas and their sections: the hub pages (their cards) and the side menu read it, so a section
 * appears in both or in neither. `can` only decides what is shown; every page checks again and the RPCs decide (D5).
 * Labels are full message keys (the hub pages and the menu translate them the same way); `desc` is the hub card's line.
 */
export type NavSection = { key: string; href: string; icon: IconName; label: string; desc: string; /** false: on the hub only, not in the side menu (it lives in another area of the menu) */ menu?: false };
export type NavArea = { id: "home" | "expense" | "pos" | "sales" | "purchases" | "hr" | "inventory" | "accounting" | "settings" | "posPin" | "approvalPin" | "twoStep"; href: string; icon: IconName; label: string; sections: NavSection[] };

type StockArea = "transfers" | "writeOffs" | "counts" | "vouchers" | "opening";

/** Who may open a stock document area: the same hints as its pages (inventory/stock-ctx). */
export function canOpenStock(c: ShellPermissions, area: StockArea): boolean {
  if (area === "transfers" || area === "writeOffs") return c.stockTransfer || c.stockAdjust;
  if (area === "counts") return c.stockCount || c.stockCountPost;
  // manual vouchers (side task SV): the RPCs read for any of the three (voucher, voucher.post, cost.view); preparing needs inventory.voucher
  if (area === "vouchers") return c.stockVoucher || c.stockVoucherPost || c.costView;
  return c.stockOpening && c.costView;
}

/**
 * Who approves anything on the back office with an approval PIN (member_set_pin): a discount or a credit over the limit (sales), a
 * price override, a write-off or a transfer shortage (inventory.adjust). The approval-PIN page is offered to them (nav round N2).
 */
export function canApproveAnything(c: ShellPermissions): boolean {
  return !!(c.discountApprove || c.creditOverride || c.priceOverride || c.stockAdjust);
}

/**
 * The way into the till (nav round N2): «نقطة البيع» for every holder of pos.use. Its page shows this device's state (register it,
 * waiting for approval, open the till, revoked). A menu area of its own and a card on the Sales hub, never a Sales section (a
 * cashier has pos.use alone and no Sales area).
 */
export function posEntry(companyId: string, c: ShellPermissions): NavSection | null {
  return c.posUse ? { key: "pos", href: `/${companyId}/pos`, icon: "terminal", label: "nav.pos", desc: "sales.hub.posDesc" } : null;
}

/** Who reads the deliveries (private.delivery_reader, delivery_notes_select): who hands goods over, or reads the branch's sales invoices (T012). */
export function canReadDeliveries(c: ShellPermissions): boolean {
  return !!(c.deliveryPost || c.salesCreate || c.salesPost || c.salesCancel || c.receiptPost || c.posUse || c.reports);
}

/** Who reads the receipt papers of purchases (receipt_notes_select): who receives goods, or may read the purchase itself (T013). */
export function canReadGoodsReceipts(c: ShellPermissions): boolean {
  return !!(c.goodsReceiptPost || (c.costView && (c.purchaseInvoice || c.purchaseOrder || c.purchaseReturn)));
}

/** Who reads the returns (sales_returns_select: a sales permission in the branch); nav round N4 item 3. */
export function canReadReturns(c: ShellPermissions): boolean {
  return !!(c.returnPost || c.salesCreate || c.salesPost || c.salesCancel || c.receiptPost);
}

/**
 * Who reads the customers' receipts: vouchers_select needs cash.vouchers.post, cash.expense.post or reports.profit.view (every default
 * holder of sales.receipt.post has one of them); a collector without one would see an empty list, so it is not offered to him.
 */
export function canReadReceipts(c: ShellPermissions): boolean {
  return (c.receiptPost || c.vouchers || c.reports) && (c.vouchers || c.expense || c.reports);
}

export function salesSections(companyId: string, c: ShellPermissions): NavSection[] {
  const base = `/${companyId}/sales`;
  const s = (key: string, href: string, icon: IconName, allowed: boolean): NavSection[] =>
    allowed ? [{ key, href: `${base}/${href}`, icon, label: `sales.hub.${key}`, desc: `sales.hub.${key}Desc` }] : [];
  return [
    // the sale form saves AND posts: create without post would be refused on every press (E4-I4)
    ...s("newSale", "new", "plus", c.salesCreate && c.salesPost),
    ...s("invoices", "invoices", "receipt", c.salesCreate || c.salesPost),
    // quotes (Task 9): sales_quotes_select reads with create or post; making and changing one needs create (its pages and the RPC decide).
    // A cashier with pos.use alone gets no entry: the till is his whole shell
    ...s("quotes", "quotes", "fileOut", c.salesCreate || c.salesPost),
    // the customers list (nav round N1): every member who reads or manages customers; adding and editing need sales.customers.manage
    ...s("customers", "customers", "users", c.customersView || !!c.customersManage),
    ...s("debts", "debts", "wallet", c.customersView),
    ...s("collect", "collect", "cash", c.receiptPost),
    // the documents (nav round N4 item 3): returns and receipts, each list opening its document
    ...s("returns", "returns", "swap", canReadReturns(c)),
    ...s("receipts", "receipts", "fileIn", canReadReceipts(c)),
    ...s("reports", "reports", "chart", c.salesPost || c.reports),
    // the POS sync issues (fix wave 6): rejected device documents and posted sales waiting for a manager (sync_issue_resolve)
    ...s("posReview", "pos-review", "shield", !!c.posSyncResolve),
    // the POS shifts and their Z / X reports (nav N4b, item 8): pos_shifts is read with pos.use or pos.sync.resolve; in the menu for the
    // supervisors and for sellers who also post or read reports (a cashier's shell stays the till alone; the till links the page itself)
    ...s("posShifts", "pos-shifts", "clock", !!c.posSyncResolve || (!!c.posUse && (c.salesPost || c.reports))),
  ];
}

/** Any purchases right (the suppliers list reads with one of them: suppliers_select, 20270120000002 A). */
export function hasPurchases(c: ShellPermissions): boolean {
  return !!(c.suppliersManage || c.purchaseInvoice || c.purchaseOrder || c.purchasePayment || c.purchaseReturn);
}

/** «مصاريف استيراد غير موزعة» (T013 PR 4a), as its RPC lets in: the cost view, and who posts purchases or closes periods. */
export const readsUnallocated = (c: ShellPermissions) => !!(c.costView && (c.purchaseInvoice || c.periods));

/**
 * The purchases area (T005 Task 11). Every purchase document is cost (owner q8): its sections need inventory.cost.view too; a member
 * with a purchases right but no cost view keeps the suppliers (no cost there) and the hub says who can do the rest.
 */
export function purchasesSections(companyId: string, c: ShellPermissions): NavSection[] {
  const base = `/${companyId}/purchases`;
  const s = (key: string, href: string, icon: IconName, allowed: boolean): NavSection[] =>
    allowed ? [{ key, href: `${base}/${href}`, icon, label: `purchases.hub.${key}`, desc: `purchases.hub.${key}Desc` }] : [];
  const cost = c.costView;
  return [
    // «اشتريت بضاعة»: the merchant's quick purchase saves AND posts (purchase_invoice_post)
    ...s("quickBuy", "new", "cart", cost && !!c.purchaseInvoice),
    ...s("invoices", "invoices", "receipt", cost && !!(c.purchaseInvoice || c.purchaseOrder)),
    ...s("orders", "orders", "clipboard", cost && !!(c.purchaseOrder || c.purchaseInvoice)),
    ...s("returns", "returns", "swap", cost && !!(c.purchaseReturn || c.purchaseInvoice || c.purchaseOrder)),
    ...s("claims", "claims", "clipboard", cost && !!(c.purchaseReturn || c.purchaseInvoice || c.purchaseOrder)),
    ...s("unallocated", "unallocated", "swap", readsUnallocated(c)),
    ...s("payables", "payables", "wallet", cost && !!(c.purchasePayment || c.suppliersManage)),
    ...s("payments", "payments", "cash", cost && !!c.purchasePayment),
    ...s("suppliers", "suppliers", "users", hasPurchases(c)),
    ...s("reports", "reports", "chart", cost && hasPurchases(c)),
  ];
}

/**
 * The HR area (T005 Task 12). The branch manager (hr.attendance.manage alone) gets «حضور اليوم» only (carry 3): no employees list, no
 * «الرواتب». Pay is hr.payroll.view's (q9); advances follow report_advances (20270120000009 F).
 */
export function hrSections(companyId: string, c: ShellPermissions): NavSection[] {
  const s = (key: string, href: string, icon: IconName, allowed: boolean): NavSection[] =>
    allowed ? [{ key, href: `/${companyId}/hr/${href}`, icon, label: `hr.hub.${key}`, desc: `hr.hub.${key}Desc` }] : [];
  const reads = !!(c.hrView || c.hrEmployees);
  return [
    ...s("attendance", "attendance", "clock", !!c.hrAttendance),
    ...s("employees", "employees", "users", reads),
    ...s("advances", "advances", "wallet", !!(c.hrView || c.hrAdvances || c.hrPayrollView)),
    ...s("payroll", "payroll", "cash", !!c.hrPayrollView),
    ...s("reports", "reports", "chart", reads || !!c.hrPayrollView),
    ...s("settings", "settings", "settings", !!c.hrEmployees),
  ];
}

export function inventorySections(companyId: string, c: ShellPermissions): NavSection[] {
  const s = (key: string, href: string, icon: IconName, extra: Partial<NavSection> = {}): NavSection =>
    ({ key, href: href.startsWith("/") ? href : `/${companyId}/inventory/${href}`, icon, label: `inventory.sections.${key}`, desc: `inventory.sections.${key}Desc`, ...extra });
  return [
    s("items", "items", "box"),
    s("categories", "categories", "folder"),
    s("units", "units", "ruler"),
    s("priceLists", "price-lists", "tag"),
    s("labels", "labels", "barcode"),
    ...(c.itemsManage ? [s("import", "items/import", "upload")] : []),
    // T011: everything that entered or left the warehouses, for every inventory member (the RPC keeps his branches)
    s("slips", "slips", "swap"),
    // T012: what was sold and is still in the warehouses; a cashier alone reads it from an invoice, not from the menu
    ...(c.deliveryPost || c.salesCreate || c.salesPost ? [s("deliveries", "deliveries", "truck")] : []),
    // T013: what was bought and is still to arrive: the storekeeper's way in, and the purchases readers' (their page's own rule)
    ...(canReadGoodsReceipts(c) ? [s("receipts", "receipts", "fileIn")] : []),
    // stock documents (T003 9b)
    ...(canOpenStock(c, "transfers") ? [s("transfers", "transfers", "truck"), s("writeOffs", "write-offs", "trash")] : []),
    // manual stock vouchers (side task SV)
    ...(canOpenStock(c, "vouchers") ? [s("issueVouchers", "issue-vouchers", "fileOut"), s("receiptVouchers", "receipt-vouchers", "fileIn")] : []),
    ...(canOpenStock(c, "counts") ? [s("counts", "counts", "clipboard")] : []),
    ...(canOpenStock(c, "opening") ? [s("opening", "opening", "layers")] : []),
    // every inventory member reads the warehouses; settings.manage adds and edits (the page and the RPC decide)
    s("warehouses", "warehouses", "warehouse"),
    // quantities for every inventory member, the valuation only with inventory.cost.view (its page decides)
    s("reports", "reports", "chart"),
    // the inventory settings: in the menu under الإعدادات
    s("settings", `/${companyId}/settings/inventory`, "settings", { menu: false }),
  ];
}

export function accountingSections(companyId: string, c: ShellPermissions): NavSection[] {
  const s = (key: string, icon: IconName, allowed: boolean): NavSection[] =>
    allowed ? [{ key, href: `/${companyId}/accounting/${key}`, icon, label: `accounting.sections.${key}`, desc: `accounting.sections.${key}Desc` }] : [];
  return [
    ...s("accounts", "tree", c.accounts),
    ...s("journals", "book", c.journal),
    ...s("vouchers", "swap", c.vouchers),
    ...s("cash", "bank", c.accounts),
    ...s("periods", "calendar", c.periods),
    ...s("taxes", "percent", c.accountingSettings),
    // which account each automatic operation posts to (nav round N4 item 2): accounting.accounts.manage, owner-only keys said on the page
    ...s("mappings", "swap", c.accounts),
    ...s("opening", "layers", c.opening),
    ...s("reports", "chart", c.reports),
  ];
}

export function settingsSections(companyId: string, c: ShellPermissions): NavSection[] {
  const s = (key: string, icon: IconName, allowed: boolean, extra: Partial<NavSection> = {}): NavSection[] =>
    allowed ? [{ key, href: `/${companyId}/settings/${key}`, icon, label: `settings.${key}.title`, desc: `settings.${key}Desc`, ...extra }] : [];
  return [
    // the legal identity printed on the documents (Mizan missing fields M3): changed by the owner (company_profile_update, settings.manage)
    ...s("companyProfile", "clipboard", c.settings, { href: `/${companyId}/settings/company-profile` }),
    ...s("branches", "store", c.settings),
    // WhatsApp texts, scale labels, the receipt (nav round N4 item 5): changed by the owner (company_update_settings)
    ...s("company", "building", c.settings),
    // the plan, its limits and renewal by bank transfer (T005 Task 10b): the owner (settings.manage; subscription_overview authorizes it)
    ...s("subscription", "receipt", c.settings),
    ...s("members", "users", c.members),
    ...s("terminals", "terminal", c.terminals),
    // every POS member's OWN offline POS PIN (never set on the shared till: fix wave 3 round 1, I-3)
    ...s("posPin", "lock", !!c.posUse, { href: `/${companyId}/settings/pos-pin` }),
    // every approver's OWN approval PIN (nav round N2): the secret of the back-office approval dialogs, apart from the POS PIN
    ...s("approvalPin", "shield", canApproveAnything(c), { href: `/${companyId}/settings/approval-pin` }),
    // every member's OWN two-step verification (T005 Task 13b): a card of the hub for who opens it; an entry of its own in the menu for the others (navAreas)
    ...s("twoStep", "shield", canOpenSettingsHub(c), { href: `/${companyId}/settings/two-step`, menu: false }),
    // T003 9c: permissions per role, negative stock; read by inventory members, changed by the owner
    ...s("inventory", "box", c.settings),
    // the audit log (nav N4b item 10): audit_log_list, audit.view (owner, accountant, external accountant by default)
    ...s("audit", "eye", !!c.auditView),
    // the warehouses screen lives in the inventory area; this is the owner's way to it from the settings hub
    ...s("warehouses", "warehouse", c.settings, { href: `/${companyId}/inventory/warehouses`, menu: false }),
  ];
}

/**
 * Who may open the company's Settings hub: a member with a company setting to manage (branches and company data, members
 * and roles, the POS terminals), or the audit log to read (nav N4b). The member's own POS PIN alone does not open it (CI run on d30e4de: a cashier was shown
 * «الإعدادات» and a hub page): such a member gets the PIN page as its own entry of the menu instead.
 */
export function canOpenSettingsHub(c: ShellPermissions): boolean {
  return !!(c.settings || c.members || c.terminals || c.auditView);
}

/** The side menu: the areas this member may open, in order; an area without a section it may open is left out. */
export function navAreas(shell: Pick<ShellData, "company" | "can">): NavArea[] {
  const id = shell.company.id;
  const c = shell.can;
  const areas: NavArea[] = [{ id: "home", href: `/${id}`, icon: "home", label: "nav.home", sections: [] }];
  // The merchant's «دفعت مصروف» needs no accounting vocabulary.
  if (c.expense) areas.push({ id: "expense", href: `/${id}/expense`, icon: "wallet", label: "nav.expense", sections: [] });
  // the till: its page registers this device or opens it (nav round N2)
  const pos = posEntry(id, c);
  if (pos) areas.push({ id: "pos", href: pos.href, icon: pos.icon, label: pos.label, sections: [] });
  // Sales: who sells, collects or follows debts (the till alone is the POS, not this area).
  // the area exists when it has a section to show; the Sales hub page uses the same rule (E5-M3)
  if (salesSections(id, c).length > 0) {
    areas.push({ id: "sales", href: `/${id}/sales`, icon: "receipt", label: "nav.sales", sections: salesSections(id, c) });
  }
  // Purchases (T005 Task 11): who buys, pays suppliers or keeps their accounts
  if (purchasesSections(id, c).length > 0) {
    areas.push({ id: "purchases", href: `/${id}/purchases`, icon: "cart", label: "nav.purchases", sections: purchasesSections(id, c) });
  }
  // HR (T005 Task 12): attendance, employees, advances, payroll
  if (hrSections(id, c).length > 0) areas.push({ id: "hr", href: `/${id}/hr`, icon: "user", label: "nav.hr", sections: hrSections(id, c) });
  if (c.inventory) areas.push({ id: "inventory", href: `/${id}/inventory`, icon: "box", label: "nav.inventory", sections: inventorySections(id, c) });
  if (c.accounts || c.journal || c.reports || c.vouchers || c.periods) {
    areas.push({ id: "accounting", href: `/${id}/accounting`, icon: "ledger", label: "nav.accounting", sections: accountingSections(id, c) });
  }
  if (canOpenSettingsHub(c)) {
    areas.push({ id: "settings", href: `/${id}/settings`, icon: "settings", label: "nav.settings", sections: settingsSections(id, c) });
  } else if (c.posUse) {
    // a POS member with no company setting (a cashier): only their own PIN, never the Settings hub; its back link leads Home
    areas.push({ id: "posPin", href: `/${id}/settings/pos-pin`, icon: "lock", label: "settings.posPin.title", sections: [] });
  }
  if (!canOpenSettingsHub(c) && canApproveAnything(c)) {
    // an approver with no company setting: their own approval PIN as an entry of its own (the hub holds it for the others)
    areas.push({ id: "approvalPin", href: `/${id}/settings/approval-pin`, icon: "shield", label: "settings.approvalPin.title", sections: [] });
  }
  if (!canOpenSettingsHub(c) && areas.length > 1) {
    // every member's OWN two-step verification (T005 Task 13b) as an entry of its own for who has no Settings hub (a cashier); the hub
    // holds it for the others. It used to be a button in the menu's foot, whose long label pushed the menu sideways. Not shown when the
    // menu is Home alone (I3: permissions unread).
    areas.push({ id: "twoStep", href: `/${id}/settings/two-step`, icon: "shield", label: "settings.twoStep.title", sections: [] });
  }
  return areas.map((a) => ({ ...a, sections: a.sections.filter((s) => s.menu !== false) }));
}

/**
 * Which link of the menu is the current page: the longest href the path equals or lies under (so /inventory/items/import
 * marks «استيراد», not «الأصناف»). Home only on its own path. Returns the area and, when one matches, the section.
 */
export function activeNav(areas: NavArea[], pathname: string): { area: string | null; section: string | null } {
  const under = (href: string) => pathname === href || pathname.startsWith(`${href}/`);
  let best: { area: string; section: string | null; len: number } | null = null;
  for (const a of areas) {
    const areaHit = a.id === "home" ? pathname === a.href : under(a.href);
    if (areaHit && (!best || a.href.length > best.len)) best = { area: a.id, section: null, len: a.href.length };
    for (const s of a.sections) {
      if (under(s.href) && (!best || s.href.length >= best.len)) best = { area: a.id, section: s.key, len: s.href.length };
    }
  }
  return best ? { area: best.area, section: best.section } : { area: null, section: null };
}

/** One step of the page trail: where it leads and its message key. */
export type Crumb = { href: string; label: string };

/** Last steps the menu does not name: a new document, a return, a customer's statement (anything else is a record or a report). */
const EXTRA_CRUMB: Record<string, string> = { new: "shell.crumbNew", return: "shell.crumbReturn", "cancel-rest": "shell.crumbCancelRest", print: "shell.crumbPrint", statement: "shell.crumbStatement", categories: "shell.crumbCategories" };

/**
 * The trail shown above every page: Home, then the area and the section of the menu the path lies under, then what lies
 * deeper (a record's details, a new document, a report). A deeper step gets a link only when a page stands there (a
 * record right under its section); folders without a page of their own are skipped. Labels are
 * message keys. The step before the last is where the back button leads.
 */
export function navTrail(areas: NavArea[], pathname: string): Crumb[] {
  const home = areas.find((a) => a.id === "home");
  if (!home) return [];
  const crumbs: Crumb[] = [{ href: home.href, label: home.label }];
  const path = pathname.replace(/\/+$/, "") || "/";
  if (path === home.href) return crumbs;
  const under = (href: string) => path === href || path.startsWith(`${href}/`);
  const longest = <T extends { href: string }>(xs: T[]) => xs.filter((x) => under(x.href)).sort((a, b) => b.href.length - a.href.length)[0];
  const area = longest(areas.filter((a) => a.id !== "home"));
  if (!area) return crumbs;
  crumbs.push({ href: area.href, label: area.label });
  const section = longest(area.sections);
  if (section) crumbs.push({ href: section.href, label: section.label });
  const base = section?.href ?? area.href;
  const rest = path.slice(base.length).split("/").filter(Boolean);
  rest.forEach((seg, i) => {
    const href = `${base}/${rest.slice(0, i + 1).join("/")}`;
    const extra = EXTRA_CRUMB[seg];
    if (i === rest.length - 1) {
      crumbs.push({ href, label: extra ?? (section?.key === "reports" ? "shell.crumbReport" : "shell.crumbDetails") });
    } else if (i === 0 && section && !extra) {
      crumbs.push({ href, label: "shell.crumbDetails" });
    }
  });
  return crumbs;
}
