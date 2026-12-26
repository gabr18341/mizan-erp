import { createClient } from "@supabase/supabase-js";
import type { SupabaseClient } from "@supabase/supabase-js";
import { expect, test } from "@playwright/test";
import type { Page } from "@playwright/test";
import { clickHydrated } from "./hydration";
import { pickOption, selectField } from "./search-select";
import { SUPABASE_URL, dbSkipReason, probeSupabase } from "./support";

// T009 C against a real database (CI: local stack; elsewhere it names why it skips): the customer's order number from the quote to the posted invoice, on its
// page, its paper, its link, the lists' search and the files; the date on the supplier's own invoice and the due date it gives; a drawn picture and a PDF
// attached, opened and removed, and closed to another company and to a share link.
const PASSWORD = "E2e-pass-" + Date.now();
const stamp = () => `${Date.now()}${Math.floor(Math.random() * 1000)}`;
const E2E_EMAIL = process.env.E2E_EMAIL ?? "e2e@mizan.test";
const emailOf = (tag: string) => { const [local, domain] = E2E_EMAIL.split("@"); return `${local}+e2e-${tag}${stamp()}@${domain}`; };

let skipReason: string | null = "BLOCKER: Supabase was not probed";
test.beforeAll(async () => { skipReason = dbSkipReason(await probeSupabase()); });

const must = <T,>(r: { data: T; error: { message: string; details?: string } | null }, what: string): T => {
  if (r.error) throw new Error(`${what}: ${r.error.message} ${r.error.details ?? ""}`);
  return r.data;
};
type Id = { id: string };
type World = { companyId: string; base: string; db: SupabaseClient; rpc: (name: string, args: object) => Promise<Id>; one: (table: string, cols: string, where: object) => Promise<Id & Record<string, unknown>> };

async function world(page: Page): Promise<World> {
  const email = emailOf("docs");
  await page.goto("/signup");
  await page.getByLabel("البريد الإلكتروني").fill(email);
  await page.getByLabel("كلمة المرور").fill(PASSWORD);
  await page.getByRole("button", { name: "أنشئ الحساب" }).click();
  await page.waitForURL("**/onboarding", { timeout: 20_000 });
  await page.getByLabel("اسم الشركة").fill("بقالة النيل");
  await page.getByLabel("اسم الفرع").fill("الفرع الرئيسي");
  await page.getByRole("button", { name: "التالي" }).click();
  await page.getByRole("button", { name: "أنشئ الشركة" }).click();
  await expect(page).toHaveURL(/\/[0-9a-f-]{36}$/, { timeout: 20_000 });
  const companyId = page.url().split("/").pop()!;
  const db = createClient(SUPABASE_URL, process.env.NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY ?? "", { auth: { persistSession: false } });
  if ((await db.auth.signInWithPassword({ email, password: PASSWORD })).error) throw new Error("fixture sign-in");
  return {
    companyId, base: `/${companyId}`, db,
    rpc: async (name, args) => must(await db.rpc(name, { p_company_id: companyId, ...args }), name) as Id,
    one: async (table, cols, where) => must(await db.from(table).select(cols).eq("company_id", companyId).match(where as Record<string, unknown>).limit(1).single(), table) as unknown as Id & Record<string, unknown>,
  };
}
type Item = { id: string; code: string; unit: string; wh: string; branch: string };
/** An item at 5,000 a piece, 100 pieces in stock; `unit` = its item_units row. */
async function item(w: World): Promise<Item> {
  const wh = await w.one("warehouses", "id,branch_id,code", { kind: "normal" }), piece = await w.one("units", "id", { name_ar: "حبة" }), list = await w.one("price_lists", "id", { is_default: true });
  const code = `DOC${stamp().slice(-6)}`;
  const it = await w.rpc("item_upsert", { p_item: { code, name_ar: "أرز النيل", kind: "stock", base_unit_id: piece.id, price_currency: "SDG", track_batches: false, is_weighed: false,
    units: [{ unit_id: piece.id, factor: 1 }], prices: [{ price_list_id: list.id, unit_id: piece.id, price: 5000 }] } });
  await w.rpc("opening_stock_apply", { p_rows: [{ warehouse_code: wh.code, item_code: code, unit: "حبة", qty: "100", unit_cost: "3000" }] });
  return { id: it.id, code, unit: (await w.one("item_units", "id", { item_id: it.id })).id, wh: wh.id, branch: wh.branch_id as string };
}
/** A photographed paper this test draws: 2400 x 1800. */
const drawing = async (page: Page) => Buffer.from(await page.evaluate(() => {
  const el = document.createElement("canvas");
  el.width = 2400; el.height = 1800;
  const g = el.getContext("2d")!;
  g.fillStyle = "#fff"; g.fillRect(0, 0, 2400, 1800);
  g.fillStyle = "#222";
  for (let y = 100; y < 1700; y += 60) g.fillRect(150, y, 700 + ((y * 7) % 1300), 14);
  return el.toDataURL("image/png").split(",")[1];
}), "base64");
const PDF = Buffer.from("%PDF-1.4\n1 0 obj<</Type/Catalog/Pages 2 0 R>>endobj\n2 0 obj<</Type/Pages/Kids[]/Count 0>>endobj\ntrailer<</Root 1 0 R>>\n%%EOF\n");
async function attach(page: Page, file: { name: string; mimeType: string; buffer: Buffer }) {
  const field = page.getByLabel(/^أضف مرفقاً/);
  await expect(field).toBeEnabled({ timeout: 20_000 });
  await field.setInputFiles(file);
  await expect(page.getByTestId("attachment").filter({ hasText: file.name.replace(/\.\w+$/, "") })).toBeVisible({ timeout: 30_000 });
}
// the company's day, not UTC's: from 22:00 UTC the company is in tomorrow already, and counts one day more
const iso = (days: number) => new Intl.DateTimeFormat("en-CA", { timeZone: "Africa/Khartoum" }).format(new Date(Date.now() + days * 86_400_000));
const shown = (day: string) => day.split("-").reverse().join("/");

test.describe("document fields and attachments (T009)", () => {
  test.beforeEach(() => test.skip(skipReason !== null, skipReason ?? ""));

  test("the customer's order number: typed on the quote, carried to the invoice, on its page, its paper, its link, found in both lists and in the file", async ({ page, browser }) => {
    test.setTimeout(150_000);
    const w = await world(page);
    const it = await item(w);
    const line = { item_id: it.id, item_unit_id: it.unit, qty: 1, unit_price: 5000 };
    const quote = await w.rpc("sales_quote_save", { p_quote: { branch_id: it.branch, lines: [line] } });
    const plain = (await w.rpc("sales_quote_save", { p_quote: { branch_id: it.branch, lines: [line] } })) as Id & { number: string }; // for the search to leave out
    await page.goto(`${w.base}/sales/quotes/${quote.id}/edit`);
    await page.getByLabel("رقم أمر شراء العميل").fill("PO-٧٧٣١");
    await clickHydrated(page.getByRole("button", { name: "احفظ العرض" }));
    await expect(page.getByTestId("quote-po")).toHaveText("PO-7731", { timeout: 20_000 });
    const number = (await w.one("sales_quotes", "id,number,customer_po_number", { id: quote.id }));
    expect(number.customer_po_number).toBe("PO-7731");
    await page.goto(`${w.base}/sales/quotes?q=7731`);
    await expect(page.getByTestId(`quote-${number.number}`)).toContainText("PO-7731", { timeout: 20_000 });
    await expect(page.getByTestId(`quote-${plain.number}`)).toHaveCount(0);

    const draft = must(await w.db.rpc("sales_quote_to_invoice", { p_company_id: w.companyId, p_quote_id: quote.id }), "convert") as string;
    await page.goto(`${w.base}/sales/new?draft=${draft}`);
    await expect(page.getByLabel("رقم أمر شراء العميل")).toHaveValue("PO-7731", { timeout: 20_000 });
    await expect(page.getByTestId("sale-total")).toContainText("5,000", { timeout: 20_000 });
    await page.getByRole("combobox", { name: "طريقة الدفع" }).selectOption("cash");
    await expect(page.getByTestId("sale-remaining")).toHaveText("المدفوع يساوي الإجمالي");
    await clickHydrated(page.getByRole("button", { name: "اعتمد البيع" }));
    await expect(page).toHaveURL(/\/sales\/invoices\/[0-9a-f-]{36}/, { timeout: 30_000 });
    await expect(page.getByTestId("invoice-po")).toHaveText("PO-7731", { timeout: 20_000 });
    const inv = await w.one("sales_invoices", "id,number,status", { id: draft });
    expect(inv.status).toBe("posted");

    await page.goto(`${w.base}/sales/invoices`);
    await page.getByLabel(/^ابحث برقم أمر شراء العميل/).fill("po-77");
    await page.getByRole("button", { name: "ابحث", exact: true }).click(); // a plain GET form: it has no handler to wait for, and searches before the page's code runs
    await expect(page).toHaveURL(/q=po-77/, { timeout: 20_000 });
    await expect(page.getByTestId(`invoice-${inv.number}`)).toContainText("PO-7731", { timeout: 20_000 });
    expect(await (await page.request.get(`/api/sales/export/invoices?company=${w.companyId}&q=PO-77`)).text()).toContain("PO-7731");
    expect(await (await page.request.get(`/api/sales/export/invoices?company=${w.companyId}&q=nothing`)).text()).not.toContain("PO-7731");
    await page.goto(`${w.base}/sales/invoices?q=${encodeURIComponent("لا شيء")}`);
    await expect(page.getByText("لا فاتورة بهذا الرقم.")).toBeVisible({ timeout: 20_000 });

    // a paper of his on the invoice and on the quote
    for (const url of [`${w.base}/sales/invoices/${draft}`, `${w.base}/sales/quotes/${quote.id}`]) {
      await page.goto(url);
      await attach(page, { name: "أمر الشراء.pdf", mimeType: "application/pdf", buffer: PDF });
    }
    const papers = must(await w.db.from("document_attachments").select("document_type,document_id").eq("company_id", w.companyId).order("created_at"), "papers");
    expect(papers).toEqual([{ document_type: "sales_invoice", document_id: draft }, { document_type: "sales_quote", document_id: quote.id }]);

    const token = must(await w.db.rpc("share_link_create", { p_company_id: w.companyId, p_doc_type: "sales_invoice", p_doc_id: draft }), "share") as unknown as string;
    const guest = await (await browser.newContext()).newPage();
    await guest.goto(`/share/${token}`);
    await expect(guest.locator("article.mz-pd")).toContainText("PO-7731", { timeout: 20_000 });
    await expect(guest.locator("article.mz-pd")).toContainText("رقم أمر شراء العميل");
    await guest.context().close();
  });

  test("the supplier's invoice date gives the due date and nothing else; a photo and a PDF of his invoice are attached, opened and removed", async ({ page, browser }) => {
    test.setTimeout(150_000);
    const w = await world(page);
    const it = await item(w);
    await w.rpc("supplier_upsert", { p_supplier: { name: "مورد الخرطوم", currency: "SDG", payment_terms_days: 30 } });
    await page.goto(`${w.base}/purchases/invoices/new`);
    await pickOption(selectField(page, "المورد"), "مورد الخرطوم");
    const picker = page.getByRole("combobox", { name: "ابحث عن صنف أو امسح الباركود" });
    await picker.fill(it.code);
    await picker.press("Enter");
    await page.getByLabel("سعر شراء أرز النيل").fill("2500");
    const theirs = page.getByRole("textbox", { name: /^تاريخ فاتورة المورد/ });
    // a day that does not exist, or is left unfinished: nothing is saved or posted without it, and the field says so
    let sent = 0;
    page.on("request", (r) => { if (r.method() === "POST" && r.url().includes("/purchases/invoices/new")) sent += 1; });
    for (const [text, button] of [["31/11/2026", "رحّل الفاتورة"], ["14/11", "احفظ كمسودة"]] as const) {
      const before = sent;
      await theirs.fill(text);
      await page.getByRole("button", { name: button }).click();
      await expect(theirs).toHaveAttribute("aria-invalid", "true");
      await expect(theirs).toBeFocused();
      await page.waitForTimeout(500);
      expect(sent).toBe(before);
    }
    await expect(page.getByTestId("purchase-posted")).toHaveCount(0);
    await theirs.fill(shown(iso(3)));
    await theirs.blur();
    await page.getByRole("button", { name: "رحّل الفاتورة" }).click();
    await expect(page.getByText("تاريخ فاتورة المورد بعد اليوم — صحّحه.")).toBeVisible({ timeout: 20_000 });
    await theirs.fill(shown(iso(-40)));
    await theirs.blur();
    await page.getByRole("button", { name: "رحّل الفاتورة" }).click();
    await expect(page.getByTestId("purchase-posted")).toBeVisible({ timeout: 30_000 });
    const inv = await w.one("purchase_invoices", "id,number,invoice_date,due_date,supplier_invoice_date,journal_entry_id", {});
    expect(inv).toMatchObject({ supplier_invoice_date: iso(-40), due_date: iso(-10) });
    expect((await w.one("journal_entries", "id,entry_date", { id: inv.journal_entry_id })).entry_date).toBe(inv.invoice_date);
    const aging = must(await w.db.rpc("report_ap_aging", { p_company_id: w.companyId }), "aging") as unknown as { rows: { d0_30: number; overdue: number }[] };
    expect(aging.rows[0]).toMatchObject({ d0_30: 2500, overdue: 2500 });

    await page.goto(`${w.base}/purchases/invoices/${inv.id}`);
    await expect(page.getByTestId("pinv-supplier-date")).toHaveText(shown(iso(-40)), { timeout: 20_000 });
    await expect(page.getByTestId("pinv-due")).toHaveText(shown(iso(-10)));
    // a supplier without terms: nothing stored, due on his date, on the page and in the list as in the aging
    const free = await w.rpc("supplier_upsert", { p_supplier: { name: "مورد بلا مدة", currency: "SDG" } });
    const buy = await w.rpc("purchase_invoice_save_draft", { p_invoice: { warehouse_id: it.wh, supplier_id: free.id, supplier_invoice_date: iso(-70),
      lines: [{ item_id: it.id, unit_id: (await w.one("units", "id", { name_ar: "حبة" })).id, qty: 1, unit_cost: 100 }] } });
    await w.rpc("purchase_invoice_post", { p_invoice_id: buy.id, p_request_id: crypto.randomUUID() });
    const noTerms = await w.one("purchase_invoices", "id,number,due_date,known_due_date", { id: buy.id });
    expect(noTerms).toMatchObject({ due_date: null, known_due_date: iso(-70) });
    const owed = must(await w.db.rpc("report_ap_aging", { p_company_id: w.companyId, p_filters: { supplier_id: free.id } }), "aging") as unknown as { rows: { items: object[] }[] };
    expect(owed.rows[0].items[0]).toMatchObject({ due_date: null, effective_due_date: iso(-70), days_past_due: 70 });
    await page.goto(`${w.base}/purchases/invoices`);
    await expect(page.getByTestId(`pinv-${noTerms.number}`)).toContainText(shown(iso(-70)), { timeout: 20_000 });
    await page.goto(`${w.base}/purchases/invoices/${buy.id}`);
    await expect(page.getByTestId("pinv-due")).toHaveText(shown(iso(-70)), { timeout: 20_000 });
    await page.goto(`${w.base}/purchases/invoices/${inv.id}`);
    await attach(page, { name: "فاتورة المورد.png", mimeType: "image/png", buffer: await drawing(page) });
    await attach(page, { name: "إيصال.pdf", mimeType: "application/pdf", buffer: PDF });
    const rows = must(await w.db.from("document_attachments").select("id,path,mime_type,size_bytes").eq("company_id", w.companyId).order("created_at"), "rows") as { id: string; path: string; mime_type: string; size_bytes: number }[];
    expect(rows.map((r) => r.mime_type)).toEqual(["image/webp", "application/pdf"]);
    expect(rows[0].path).toMatch(new RegExp(`^${w.companyId}/purchase_invoice/${inv.id}/`));
    expect(rows[0].size_bytes).toBeLessThan(500_000);
    await clickHydrated(page.getByRole("button", { name: /^اعرض فاتورة المورد/ }));
    await expect(page.getByTestId("attachment-image")).toHaveAttribute("data-state", "image", { timeout: 20_000 });
    expect(await page.getByTestId("attachment-image").locator("img").evaluate((i: HTMLImageElement) => i.decode().then(() => i.naturalWidth))).toBe(1600);
    // never on the paper
    await expect(page.locator("article.mz-pd")).not.toContainText("فاتورة المورد.webp");

    // a line that hangs: the files there still open; after its time the upload is ended, and «try again» leaves and makes one row
    let held = 0;
    await page.route("**/api/attachments/add", async (route) => { if (held++ > 0) await route.continue(); });
    await page.clock.install();
    await page.reload();
    const field = page.getByLabel(/^أضف مرفقاً/);
    await expect(field).toBeEnabled({ timeout: 20_000 });
    await field.setInputFiles({ name: "معلّق.pdf", mimeType: "application/pdf", buffer: PDF });
    await expect(page.getByTestId("attachment-status")).toContainText("جارٍ رفع الملف");
    await expect.poll(() => held).toBe(1);
    await page.getByRole("button", { name: /^اعرض فاتورة المورد/ }).click();
    await expect(page.getByTestId("attachment-image")).toBeVisible({ timeout: 20_000 });
    await page.clock.fastForward(181_000);
    await expect(page.getByTestId("attachment-error")).toBeVisible({ timeout: 20_000 });
    await page.getByRole("button", { name: "حاول مرة أخرى" }).click();
    await expect(page.getByTestId("attachment").filter({ hasText: "معلّق" })).toBeVisible({ timeout: 30_000 });
    expect(held).toBe(2);
    expect(must(await w.db.from("document_attachments").select("id").eq("company_id", w.companyId), "rows")).toHaveLength(3);
    await page.unroute("**/api/attachments/add");
    // no line at all: the page, the message and the file stay, for adding and for removing; back on the line, the same file goes
    await page.context().setOffline(true);
    await field.setInputFiles({ name: "بلا شبكة.pdf", mimeType: "application/pdf", buffer: PDF });
    await expect(page.getByTestId("attachment-error")).toBeVisible({ timeout: 20_000 });
    await page.getByRole("button", { name: /^أزل معلّق/ }).click();
    await page.getByRole("button", { name: "نعم، أزله" }).click();
    await expect(page.getByTestId("attachment-error")).toHaveCount(2, { timeout: 20_000 });
    await page.waitForTimeout(1500); // where the page used to be left for the browser's own
    await expect(page.getByTestId("attachment")).toHaveCount(3);
    await page.context().setOffline(false);
    await page.getByRole("button", { name: "حاول مرة أخرى" }).click();
    await expect(page.getByTestId("attachment").filter({ hasText: "بلا شبكة" })).toBeVisible({ timeout: 30_000 });
    // a removal that was done and whose answer was lost: said to be removed
    await page.route("**/api/attachments/remove", async (route) => { await route.fetch(); await route.abort(); });
    await page.getByRole("button", { name: /^أزل بلا شبكة/ }).click();
    await page.getByRole("button", { name: "نعم، أزله" }).click();
    await expect(page.getByText("أُزيل المرفق.")).toBeVisible({ timeout: 20_000 });
    await expect(page.getByTestId("attachment")).toHaveCount(3);
    await page.unroute("**/api/attachments/remove");

    // another company reads neither the row nor the file, and puts nothing under this invoice
    const other = await (await browser.newContext()).newPage();
    const x = await world(other);
    expect(must(await x.db.from("document_attachments").select("id"), "their rows")).toEqual([]);
    expect((await x.db.storage.from("document-attachments").download(rows[0].path)).error).not.toBeNull();
    expect((await x.db.storage.from("document-attachments").upload(`${w.companyId}/purchase_invoice/${inv.id}/${crypto.randomUUID()}.pdf`, PDF, { contentType: "application/pdf" })).error).not.toBeNull();
    await other.context().close();
    // a page that calls itself a PDF is refused by the bucket's own list of types, whoever sends it
    expect((await w.db.storage.from("document-attachments").upload(`${w.companyId}/purchase_invoice/${inv.id}/${crypto.randomUUID()}.pdf`, Buffer.from("<html>"), { contentType: "text/html" })).error).not.toBeNull();

    await page.getByRole("button", { name: /^أزل إيصال/ }).click();
    await page.getByRole("button", { name: "نعم، أزله" }).click();
    await expect(page.getByText("أُزيل المرفق.")).toBeVisible({ timeout: 20_000 });
    await expect(page.getByTestId("attachment")).toHaveCount(2, { timeout: 20_000 });
    expect((await w.db.storage.from("document-attachments").download(rows[1].path)).error).not.toBeNull();
    expect(await (await page.request.get(`/api/purchases/export/invoices?company=${w.companyId}`)).text()).toContain(`${iso(-40)},${iso(-10)}`);
  });
});
