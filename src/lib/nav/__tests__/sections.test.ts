import { describe, expect, it } from "vitest";
import ar from "@/i18n/ar.json";
import en from "@/i18n/en.json";
import { pageMessages } from "@/i18n/server-only";
import type { ShellPermissions } from "@/types/platform";
import { activeNav, canApproveAnything, canOpenSettingsHub, hrSections, inventorySections, navAreas, navTrail, posEntry, settingsSections } from "../sections";

const shell = (on: Partial<ShellPermissions>) => ({ company: { id: "c" } as never, can: new Proxy(on, { get: (o, k) => (o as Record<string, boolean>)[k as string] ?? false }) as ShellPermissions });
const can = (on: Partial<ShellPermissions>) => shell(on).can;

describe("the side menu's areas", () => {
  it("shows Home alone when no permission could be read (I3)", () => {
    expect(navAreas(shell({})).map((a) => a.id)).toEqual(["home"]);
  });

  it("lists the areas a member may open, in order, each with only its allowed sections", () => {
    const areas = navAreas(shell({ expense: true, salesCreate: true, salesPost: true, inventory: true, stockTransfer: true, reports: true, settings: true }));
    expect(areas.map((a) => a.id)).toEqual(["home", "expense", "sales", "inventory", "accounting", "settings"]);
    expect(areas.find((a) => a.id === "sales")!.sections.map((s) => s.key)).toEqual(["newSale", "invoices", "quotes", "returns", "receipts", "reports"]);
    expect(areas.find((a) => a.id === "accounting")!.sections.map((s) => s.key)).toEqual(["reports"]);
    const inv = areas.find((a) => a.id === "inventory")!.sections.map((s) => s.key);
    expect(inv).toContain("transfers");
    expect(inv).not.toContain("counts");
  });

  it("keeps a section in one area of the menu: the inventory settings under الإعدادات, the warehouses under المخزون", () => {
    const areas = navAreas(shell({ inventory: true, settings: true }));
    const keys = (id: string) => areas.find((a) => a.id === id)!.sections.map((s) => s.key);
    expect(keys("inventory")).not.toContain("settings");
    expect(keys("inventory")).toContain("warehouses");
    expect(keys("settings")).toContain("inventory");
    expect(keys("settings")).not.toContain("warehouses");
    // the hub pages still show both cards
    expect(inventorySections("c", can({ inventory: true })).map((s) => s.key)).toContain("settings");
    expect(settingsSections("c", can({ settings: true })).map((s) => s.key)).toContain("warehouses");
  });
});

describe("the menu and the page trail are translated in the browser", () => {
  // every right on, and the menus of who has no Settings hub (their own PIN, approval PIN and two-step entries)
  const all = { company: { id: "c" } as never, can: new Proxy({}, { get: () => true }) as ShellPermissions };
  const menus = [navAreas(all), navAreas(shell({ posUse: true, stockAdjust: true }))];
  const paths = menus[0].flatMap((a) => [a.href, ...a.sections.flatMap((s) => [s.href, `${s.href}/new`, `${s.href}/x`, `${s.href}/x/return`, `${s.href}/x/statement`])]);
  const labels = [...new Set([...menus.flatMap((m) => m.flatMap((a) => [a.label, ...a.sections.map((s) => s.label)])), ...paths.flatMap((p) => navTrail(menus[0], p).map((c) => c.label))])];
  it.each([["ar", ar], ["en", en]] as const)("%s: each of their labels is in the catalogue the page sends", (_l, messages) => {
    expect(labels).toEqual(expect.arrayContaining(["settings.audit.title", "settings.approvalPin.title", "shell.crumbReturn"]));
    const sent = pageMessages(messages);
    expect(labels.filter((k) => typeof k.split(".").reduce<unknown>((o, x) => (o as Record<string, unknown> | undefined)?.[x], sent) !== "string")).toEqual([]);
  });
});

describe("the current page in the menu", () => {
  const areas = navAreas(shell({ inventory: true, itemsManage: true, salesCreate: true, salesPost: true }));
  it("marks the section the path lies under, the longest match winning", () => {
    expect(activeNav(areas, "/c/inventory/items/import")).toEqual({ area: "inventory", section: "import" });
    expect(activeNav(areas, "/c/inventory/items/123")).toEqual({ area: "inventory", section: "items" });
    expect(activeNav(areas, "/c/sales/new")).toEqual({ area: "sales", section: "newSale" });
  });
  it("marks the area itself on its hub page, and Home only on its own path", () => {
    expect(activeNav(areas, "/c/inventory")).toEqual({ area: "inventory", section: null });
    expect(activeNav(areas, "/c")).toEqual({ area: "home", section: null });
    expect(activeNav(areas, "/c/unknown")).toEqual({ area: null, section: null });
  });
});

describe("the page trail", () => {
  const areas = navAreas(shell({ salesCreate: true, salesPost: true, customersView: true, inventory: true, itemsManage: true, stockTransfer: true, reports: true, settings: true }));
  const trail = (p: string) => navTrail(areas, p).map((c) => `${c.label}@${c.href}`);

  it("is Home alone on the home page", () => {
    expect(trail("/c")).toEqual(["nav.home@/c"]);
  });

  it("names the area and the section the way the menu does", () => {
    expect(trail("/c/sales")).toEqual(["nav.home@/c", "nav.sales@/c/sales"]);
    expect(trail("/c/inventory/items/import")).toEqual(["nav.home@/c", "nav.inventory@/c/inventory", "inventory.sections.import@/c/inventory/items/import"]);
  });

  it("ends with a record's details, a new document or a report", () => {
    expect(trail("/c/inventory/transfers/t1").at(-1)).toBe("shell.crumbDetails@/c/inventory/transfers/t1");
    expect(trail("/c/inventory/transfers/new").at(-1)).toBe("shell.crumbNew@/c/inventory/transfers/new");
    expect(trail("/c/accounting/reports/trial-balance").at(-1)).toBe("shell.crumbReport@/c/accounting/reports/trial-balance");
  });

  it("links a record on the way to its return or its statement (the customers list and the customer's page exist: nav round N1)", () => {
    expect(trail("/c/sales/invoices/i1/return").slice(-2)).toEqual(["shell.crumbDetails@/c/sales/invoices/i1", "shell.crumbReturn@/c/sales/invoices/i1/return"]);
    expect(trail("/c/sales/customers/k1/statement")).toEqual(["nav.home@/c", "nav.sales@/c/sales", "sales.hub.customers@/c/sales/customers",
      "shell.crumbDetails@/c/sales/customers/k1", "shell.crumbStatement@/c/sales/customers/k1/statement"]);
    expect(trail("/c/sales/customers/new").at(-1)).toBe("shell.crumbNew@/c/sales/customers/new");
    expect(trail("/c/sales/customers/k1").slice(-2)).toEqual(["sales.hub.customers@/c/sales/customers", "shell.crumbDetails@/c/sales/customers/k1"]);
  });
});

describe("the Sales area follows its sections (E5-M3) and no role is shown a section it cannot use (E5-M12)", () => {
  const ids = (on: Partial<ShellPermissions>) => navAreas(shell(on)).map((a) => a.id);
  const keys = (on: Partial<ShellPermissions>, area: string) => navAreas(shell(on)).find((a) => a.id === area)?.sections.map((s) => s.key) ?? null;

  it("a member who only collects receipts, and one who only reads reports, get the Sales area with exactly the sections they can use", () => {
    // nav round N4: the returns list too (sales_returns_select reads for receipt.post); no receipts list without a voucher-reading permission
    expect(keys({ receiptPost: true }, "sales")).toEqual(["collect", "returns"]);
    expect(keys({ reports: true }, "sales")).toEqual(["receipts", "reports"]);
  });
  it("a cashier (sells, no stock, no books) sees Home, Sales and nothing of Inventory, Accounting or Settings", () => {
    expect(ids({ salesCreate: true, salesPost: true, customersView: true })).toEqual(["home", "sales", "twoStep"]);
    expect(keys({ salesCreate: true, salesPost: true, customersView: true }, "sales")).toEqual(["newSale", "invoices", "quotes", "customers", "debts", "returns", "reports"]);
  });
  it("a member who may prepare but not post an invoice gets no «new sale» (the form posts; E4-I4)", () => {
    expect(keys({ salesCreate: true, customersView: true }, "sales")).toEqual(["invoices", "quotes", "customers", "debts", "returns"]);
  });
  it("a storekeeper (stock, no sales, no books) sees Home and Inventory only", () => {
    expect(ids({ inventory: true, stockTransfer: true })).toEqual(["home", "inventory", "twoStep"]);
  });
  it("an accountant sees Accounting and sales reports but no sale entry or collection", () => {
    const on = { accounts: true, journal: true, reports: true, salesPost: false };
    expect(ids(on)).toEqual(["home", "sales", "accounting", "twoStep"]);
    expect(keys(on, "sales")).toEqual(["receipts", "reports"]);
  });
  it("the customers list is offered to whoever reads or manages customers, and to no one else (nav round N1)", () => {
    expect(keys({ customersManage: true }, "sales")).toEqual(["customers"]);
    expect(keys({ customersView: true }, "sales")).toEqual(["customers", "debts"]);
    expect(keys({ salesCreate: true, salesPost: true }, "sales")).toEqual(["newSale", "invoices", "quotes", "returns", "reports"]);
  });
  it("«عروض الأسعار» (Task 9): for who prepares or posts invoices; never for a cashier with pos.use alone", () => {
    const quotes = (on: Partial<ShellPermissions>) => navAreas(shell(on)).find((a) => a.id === "sales")?.sections.find((s) => s.key === "quotes") ?? null;
    expect(quotes({ salesCreate: true })).toMatchObject({ href: "/c/sales/quotes", icon: "fileOut", label: "sales.hub.quotes", desc: "sales.hub.quotesDesc" });
    expect(quotes({ salesPost: true })?.href).toBe("/c/sales/quotes");
    expect(quotes({ posUse: true })).toBeNull();
    expect(ids({ posUse: true })).not.toContain("sales");
    expect(quotes({ customersView: true, reports: true, receiptPost: true })).toBeNull();
  });
  it("trails a quote's page and its edit page (Task 9)", () => {
    const areas = navAreas(shell({ salesCreate: true }));
    expect(activeNav(areas, "/c/sales/quotes/q1/edit")).toEqual({ area: "sales", section: "quotes" });
    expect(navTrail(areas, "/c/sales/quotes/q1/edit").map((c) => `${c.label}@${c.href}`)).toEqual([
      "nav.home@/c", "nav.sales@/c/sales", "sales.hub.quotes@/c/sales/quotes", "shell.crumbDetails@/c/sales/quotes/q1", "shell.crumbDetails@/c/sales/quotes/q1/edit",
    ]);
    expect(navTrail(areas, "/c/sales/quotes/new").map((c) => c.label).at(-1)).toBe("shell.crumbNew");
  });
  it("a member with no permission at all gets Home alone", () => {
    expect(ids({})).toEqual(["home"]);
  });
});

describe("the member's own POS PIN (fix wave 3 round 1, I-3)", () => {
  it("is reachable by every POS member, but a cashier gets it as its own entry, never the Settings hub (CI d30e4de)", () => {
    expect(settingsSections("c", can({ posUse: true })).map((s) => s.href)).toEqual(["/c/settings/pos-pin"]);
    expect(settingsSections("c", can({})).map((s) => s.key)).not.toContain("posPin");
    // a cashier (pos.use and nothing of the company's settings): no «الإعدادات» area, a direct link to the PIN page
    const cashier = navAreas(shell({ posUse: true, salesCreate: true, salesPost: true }));
    expect(cashier.map((a) => a.id)).not.toContain("settings");
    expect(cashier.filter((a) => a.id === "posPin").map((a) => `${a.label}@${a.href}`)).toEqual(["settings.posPin.title@/c/settings/pos-pin"]);
    expect(cashier.some((a) => a.href === "/c/settings")).toBe(false);
    expect(canOpenSettingsHub(can({ posUse: true }))).toBe(false);
    // its trail is Home → the PIN page: the back link leads Home, not to a hub the cashier cannot open
    expect(navTrail(cashier, "/c/settings/pos-pin").map((c) => `${c.label}@${c.href}`)).toEqual(["nav.home@/c", "settings.posPin.title@/c/settings/pos-pin"]);
    expect(activeNav(cashier, "/c/settings/pos-pin")).toEqual({ area: "posPin", section: null });
  });

  it("stays a section of the Settings hub for a member who may open the hub", () => {
    for (const on of [{ settings: true }, { members: true }, { terminals: true }] as Partial<ShellPermissions>[]) {
      expect(canOpenSettingsHub(can(on))).toBe(true);
      const areas = navAreas(shell({ ...on, posUse: true }));
      expect(areas.map((a) => a.id)).toContain("settings");
      expect(areas.map((a) => a.id)).not.toContain("posPin");
      expect(areas.find((a) => a.id === "settings")!.sections.map((s) => s.key)).toContain("posPin");
      expect(navTrail(areas, "/c/settings/pos-pin").map((c) => c.href)).toEqual(["/c", "/c/settings", "/c/settings/pos-pin"]);
    }
  });
});

describe("the POS review board (fix wave 6)", () => {
  const areas = (on: Partial<ShellPermissions>) => navAreas(shell(on));
  it("is a Sales section for holders of pos.sync.resolve only, even with no other sales right", () => {
    const sales = areas({ posSyncResolve: true }).find((a) => a.id === "sales");
    // nav N4b: and the POS shifts with their Z reports (pos_shifts is read with pos.sync.resolve)
    expect(sales?.sections.map((s) => s.href)).toEqual(["/c/sales/pos-review", "/c/sales/pos-shifts"]);
    expect(areas({ salesCreate: true, salesPost: true }).find((a) => a.id === "sales")!.sections.map((s) => s.key)).not.toContain("posReview");
    // no POS review for an approver; since nav round N2 an approver gets their own approval-PIN entry (and nothing else)
    expect(areas({ discountApprove: true }).map((a) => a.id)).toEqual(["home", "approvalPin", "twoStep"]);
  });
  it("nav N4b: the POS shifts for supervisors and for sellers who post or read reports, never in a cashier's shell", () => {
    const keys = (on: Partial<ShellPermissions>) => areas(on).find((a) => a.id === "sales")?.sections.map((s) => s.key) ?? [];
    expect(keys({ posUse: true, salesCreate: true, salesPost: true })).toContain("posShifts");
    expect(keys({ posUse: true, reports: true })).toContain("posShifts");
    expect(keys({ posUse: true })).not.toContain("posShifts");
    expect(keys({ salesCreate: true, salesPost: true })).not.toContain("posShifts");
    expect(navTrail(areas({ posSyncResolve: true }), "/c/sales/pos-shifts/s1").map((c) => c.label)).toEqual([
      "nav.home", "nav.sales", "sales.hub.posShifts", "shell.crumbDetails",
    ]);
  });
  it("marks itself and trails an issue as its details", () => {
    const a = areas({ posSyncResolve: true });
    expect(activeNav(a, "/c/sales/pos-review/x1")).toEqual({ area: "sales", section: "posReview" });
    expect(navTrail(a, "/c/sales/pos-review/x1").map((c) => `${c.label}@${c.href}`)).toEqual([
      "nav.home@/c", "nav.sales@/c/sales", "sales.hub.posReview@/c/sales/pos-review", "shell.crumbDetails@/c/sales/pos-review/x1",
    ]);
  });
});

describe("the way into the till and the approval PIN (nav round N2)", () => {
  it("gives every POS member «نقطة البيع» as an area of its own, never a Sales section", () => {
    // the real cashier's shell also has inventory (derived from pos.use): home, pos, inventory, posPin, twoStep
    expect(navAreas(shell({ posUse: true, inventory: true })).map((a) => a.id)).toEqual(["home", "pos", "inventory", "posPin", "twoStep"]);
    // navAreas alone, with pos.use only
    const cashier = navAreas(shell({ posUse: true }));
    expect(cashier.map((a) => a.id)).toEqual(["home", "pos", "posPin", "twoStep"]);
    expect(cashier.find((a) => a.id === "pos")!.href).toBe("/c/pos");
    expect(navTrail(cashier, "/c/pos").map((c) => `${c.label}@${c.href}`)).toEqual(["nav.home@/c", "nav.pos@/c/pos"]);
    expect(activeNav(cashier, "/c/pos")).toEqual({ area: "pos", section: null });
    expect(posEntry("c", can({}))).toBeNull();
    expect(navAreas(shell({ salesCreate: true, salesPost: true })).map((a) => a.id)).not.toContain("pos");
  });
  it("offers the approval-PIN page to whoever approves anything: in the Settings hub, or as its own entry", () => {
    for (const k of ["discountApprove", "creditOverride", "priceOverride", "stockAdjust"] as const) expect(canApproveAnything(can({ [k]: true }))).toBe(true);
    expect(canApproveAnything(can({ posUse: true, salesCreate: true }))).toBe(false);
    expect(settingsSections("c", can({ settings: true, discountApprove: true })).map((s) => s.href)).toContain("/c/settings/approval-pin");
    const manager = navAreas(shell({ terminals: true, discountApprove: true }));
    expect(manager.map((a) => a.id)).not.toContain("approvalPin");
    expect(navTrail(manager, "/c/settings/approval-pin").map((c) => c.href)).toEqual(["/c", "/c/settings", "/c/settings/approval-pin"]);
    const adjuster = navAreas(shell({ inventory: true, stockAdjust: true }));
    expect(adjuster.filter((a) => a.id === "approvalPin").map((a) => a.href)).toEqual(["/c/settings/approval-pin"]);
  });
});

describe("the audit log (nav N4b item 10)", () => {
  it("is a Settings section for audit.view holders, and opens the hub for an accountant who has nothing else there", () => {
    const settings = (on: Partial<ShellPermissions>) => navAreas(shell(on)).find((a) => a.id === "settings");
    expect(settings({ auditView: true, accounts: true })?.sections.map((s) => s.href)).toEqual(["/c/settings/audit"]);
    expect(settings({ settings: true, auditView: true })?.sections.map((s) => s.key)).toContain("audit");
    expect(settings({ settings: true })?.sections.map((s) => s.key)).not.toContain("audit");
    expect(settings({ posUse: true })).toBeUndefined();
  });
});

describe("the purchases area (T005 Task 11)", () => {
  it("is offered to a member with a purchases right, its documents only with the cost view (q8)", () => {
    const owner = navAreas(shell({ costView: true, purchaseInvoice: true, purchaseOrder: true, purchasePayment: true, purchaseReturn: true, suppliersManage: true }));
    expect(owner.map((a) => a.id)).toContain("purchases");
    expect(owner.find((a) => a.id === "purchases")!.sections.map((s) => s.key)).toEqual(["quickBuy", "invoices", "orders", "returns", "claims", "unallocated", "payables", "payments", "suppliers", "reports"]);
    // a branch manager whose cost view was withdrawn keeps the suppliers only (no cost there); the hub says who can do the rest
    const noCost = navAreas(shell({ purchaseInvoice: true, purchaseOrder: true, suppliersManage: true }));
    expect(noCost.find((a) => a.id === "purchases")!.sections.map((s) => s.key)).toEqual(["suppliers"]);
    // a cashier has no purchases area
    expect(navAreas(shell({ posUse: true })).map((a) => a.id)).not.toContain("purchases");
  });
  it("sits between sales and inventory and marks «اشتريت بضاعة» on its page", () => {
    const areas = navAreas(shell({ salesCreate: true, salesPost: true, inventory: true, costView: true, purchaseInvoice: true }));
    expect(areas.map((a) => a.id)).toEqual(["home", "sales", "purchases", "inventory", "twoStep"]);
    expect(activeNav(areas, "/c/purchases/new")).toEqual({ area: "purchases", section: "quickBuy" });
  });
});

describe("the HR area (T005 Task 12, carry 3)", () => {
  it("gives the branch manager «حضور اليوم» alone: no employees list, no «الرواتب»", () => {
    const keys = hrSections("c", can({ hrAttendance: true })).map((s) => s.key);
    expect(keys).toEqual(["attendance"]);
    const area = navAreas(shell({ hrAttendance: true })).find((a) => a.id === "hr");
    expect(area?.sections.map((s) => s.key)).toEqual(["attendance"]);
  });
  it("offers payroll to hr.payroll.view only, the settings to hr.employees.manage", () => {
    expect(hrSections("c", can({ hrView: true, hrEmployees: true, hrAttendance: true, hrAdvances: true, hrPayrollView: true })).map((s) => s.key))
      .toEqual(["attendance", "employees", "advances", "payroll", "reports", "settings"]);
    expect(hrSections("c", can({ hrPayrollView: true, hrPayrollPost: true })).map((s) => s.key)).toEqual(["advances", "payroll", "reports"]);
    expect(hrSections("c", can({ hrView: true })).map((s) => s.key)).not.toContain("payroll");
  });
  it("has no HR area without an HR right", () => {
    expect(navAreas(shell({ salesCreate: true, salesPost: true })).some((a) => a.id === "hr")).toBe(false);
  });
});

describe("the member's own two-step verification in the menu (sidebar fix: no button in the foot)", () => {
  it("is an entry of its own for a member with no Settings hub (a cashier), with Home as its trail", () => {
    const cashier = navAreas(shell({ posUse: true, salesCreate: true, salesPost: true }));
    expect(cashier.filter((a) => a.id === "twoStep").map((a) => `${a.label}@${a.href}`)).toEqual(["settings.twoStep.title@/c/settings/two-step"]);
    expect(navTrail(cashier, "/c/settings/two-step").map((c) => `${c.label}@${c.href}`)).toEqual(["nav.home@/c", "settings.twoStep.title@/c/settings/two-step"]);
    expect(activeNav(cashier, "/c/settings/two-step")).toEqual({ area: "twoStep", section: null });
  });
  it("stays a card of the Settings hub, never a menu entry, for a member who may open the hub", () => {
    for (const on of [{ settings: true }, { members: true }, { terminals: true }, { auditView: true }] as Partial<ShellPermissions>[]) {
      const areas = navAreas(shell(on));
      expect(areas.map((a) => a.id)).not.toContain("twoStep");
      expect(areas.find((a) => a.id === "settings")!.sections.map((s) => s.key)).not.toContain("twoStep");
      expect(settingsSections("c", can(on)).map((s) => s.href)).toContain("/c/settings/two-step");
    }
  });
  it("is not added when the menu is Home alone (I3)", () => {
    expect(navAreas(shell({})).map((a) => a.id)).toEqual(["home"]);
  });
});
