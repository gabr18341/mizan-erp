import { createClient } from "@supabase/supabase-js";
import { expect, test } from "@playwright/test";
import type { Page } from "@playwright/test";
import { PASSWORD, claimWorld, must, storekeeper } from "./claims-world";
import type { ClaimWorld } from "./claims-world";
import { clickHydrated } from "./hydration";
import { expectNotice } from "./notice";
import { SUPABASE_URL, dbSkipReason, probeSupabase, readBody } from "./support";

// A claim on an import that asks the supplier for the freight of the lost goods too (T013 PR 5a) against a real database (CI: local stack; elsewhere it names why it skips): the freight is
// that of today though the dialog stayed on the page, an answer to a part, the supplier's paper, a lost answer that is one claim, a phone, and a storekeeper who reads none of it.
let skipReason: string | null = "BLOCKER: Supabase was not probed";
test.beforeAll(async () => { skipReason = dbSkipReason(await probeSupabase()); });
const today = () => new Intl.DateTimeFormat("en-CA", { timeZone: "Africa/Khartoum" }).format();
const rpc = async (w: ClaimWorld, fn: string, args: Record<string, unknown>) => must(await w.db.rpc(fn, { p_company_id: w.id, ...args }), fn) as Record<string, unknown>;

/** 50 at 40 dollars under CIF at 2,500; 48 arrived. Two are left: 80.00 dollars, and of an expense of 1,868,000 by quantity 74,720 pounds, 29.89 dollars. */
async function importWorld(page: Page, distributed: boolean): Promise<ClaimWorld & { entry: string }> {
  const w = await claimWorld(page);
  const supplier = (await rpc(w, "supplier_upsert", { p_supplier: { name: "مصنع التصدير", currency: "USD" } })).id as string;
  const d = await rpc(w, "purchase_invoice_save_draft", { p_invoice: { request_id: crypto.randomUUID(), warehouse_id: w.warehouse, supplier_id: supplier, exchange_rate: 2500, receipt_mode: "later", lines: [{ item_id: w.rice, unit_id: w.unit, qty: 50, unit_cost: 40, warehouse_id: null }] } });
  const posted = await rpc(w, "purchase_invoice_post", { p_invoice_id: d.id, p_request_id: crypto.randomUUID() });
  must(await w.db.rpc("purchase_import_set", { p_company_id: w.id, p_invoice_id: d.id, p_import: { is_import: true, incoterm: "CIF" } }), "import");
  const line = must(await w.db.from("purchase_invoice_lines").select("id").eq("invoice_id", d.id as string).single(), "line") as { id: string };
  await rpc(w, "receipt_note_post", { p_note: { request_id: crypto.randomUUID(), invoice_id: d.id, warehouse_id: w.warehouse, lines: [{ invoice_line_id: line.id, qty: 48 }] } });
  const branch = must(await w.db.from("warehouses").select("branch_id").eq("id", w.warehouse).single(), "branch") as { branch_id: string };
  const accounts = must(await w.db.from("accounts").select("id,code").eq("company_id", w.id).in("code", ["5122", "3214"]), "accounts") as { id: string; code: string }[], acc = (c: string) => accounts.find((a) => a.code === c)!.id;
  const e = await rpc(w, "journal_save_draft", { p_entry: { branch_id: branch.branch_id, entry_date: today(), description: "ناقل سري", lines: [{ account_id: acc("5122"), debit: 1868000 }, { account_id: acc("3214"), credit: 1868000 }] } });
  const entry = (await rpc(w, "journal_post", { p_entry_id: e.id })).number as string;
  const source = must(await w.db.from("journal_lines").select("id").eq("entry_id", e.id as string).eq("account_id", acc("5122")).single(), "expense") as { id: string };
  if (distributed) await rpc(w, "expense_distribution_post", { p_distribution: { request_id: crypto.randomUUID(), invoice_id: d.id, sources: [{ journal_line_id: source.id, basis: "quantity" }] } });
  return { ...w, supplier, invoice: d.id as string, number: posted.number as string, lines: [line.id], entry };
}
const claims = async (w: ClaimWorld) => must(await w.db.from("purchase_claims").select("id,number,status,goods_amount,freight_amount,open_amount,open_freight").eq("company_id", w.id).order("created_at"), "claims") as { id: string; number: string; status: string; goods_amount: number; freight_amount: number; open_amount: number; open_freight: number }[];
const invoicePage = (w: ClaimWorld) => `/${w.id}/purchases/invoices/${w.invoice}`;
const closing = (page: Page) => page.getByRole("dialog", { name: "إغلاق ما لن يصل" });
const BOX = "المطالبة تشمل الشحن والمصاريف", LEFT = "ما لن يصل من أرز النيل";

test("typed, closed, the expense distributed, opened again: the new freight is shown and is the one recorded; he accepts 109.30; his paper; all undone", async ({ page }) => {
  test.skip(skipReason !== null, skipReason ?? "");
  test.setTimeout(300_000);
  const w = await importWorld(page, false), dialog = closing(page);
  await page.goto(invoicePage(w));
  await clickHydrated(page.getByRole("button", { name: "أغلق الباقي" }));
  await expect(dialog.getByLabel(BOX)).toBeChecked({ timeout: 20_000 }); // the terms are CIF
  await expect(dialog.getByText("لم يُوزَّع على هذه البضاعة مصروف بعد", { exact: false })).toBeVisible();
  await dialog.getByLabel(LEFT).fill("1");
  await dialog.getByLabel(LEFT).fill("2"); // touched: the row is kept from now on
  await dialog.getByLabel("سبب أرز النيل").selectOption("damaged");
  await dialog.getByRole("button", { name: "رجوع" }).last().click();
  await expect(dialog).toBeHidden();

  // on the same page, without a reload
  await page.getByRole("button", { name: "وزّع مصروفًا" }).click();
  const share = page.getByRole("dialog", { name: "توزيع مصاريف على الشحنة" }), source = share.getByTestId("source-5122");
  const pick = share.getByRole("combobox", { name: "أضف مصروفًا" });
  await expect(pick.or(source).first()).toBeVisible({ timeout: 20_000 });
  if (!(await source.count())) { await pick.fill(w.entry); await page.getByRole("option").filter({ hasText: w.entry }).first().click(); }
  await source.getByRole("combobox").selectOption("quantity");
  await share.getByRole("button", { name: "سجّل التوزيع" }).click();
  await expect(page.getByTestId("distribution-saved")).toBeVisible({ timeout: 20_000 });
  await expect(share).toBeHidden({ timeout: 20_000 });
  await expect(page.getByTestId(/^distribution-EXD-/).first()).toBeVisible({ timeout: 20_000 }); // the page was read again

  await page.getByRole("button", { name: "أغلق الباقي" }).click();
  await expect(dialog.getByLabel(LEFT)).toHaveValue("2");
  await expect(dialog.getByLabel("سبب أرز النيل")).toHaveValue("damaged");
  await expect(dialog.getByText("يُطلب منه فوق ثمن البضاعة", { exact: false })).toContainText("29.89", { timeout: 20_000 });
  await expect(dialog.getByText("يُطلب منه فوق ثمن البضاعة", { exact: false })).toContainText("109.89");
  await dialog.getByRole("button", { name: "سجّل المطالبة" }).click();
  await expect(dialog).toBeHidden({ timeout: 20_000 });
  const [claim, ...others] = await claims(w);
  expect(others).toEqual([]);
  expect([Number(claim.goods_amount), Number(claim.freight_amount), Number(claim.open_amount)]).toEqual([80, 29.89, 109.89]);
  const said = await expectNotice(page, "success", claim.number);
  await expect(said).toContainText("109.89");
  await expect(said).toContainText("29.89");

  // its page, and his answer to a part
  await page.goto(`/${w.id}/purchases/claims/${claim.id}`);
  await expect(page.getByTestId("claim-freight")).toContainText("29.89", { timeout: 20_000 });
  await expect(page.locator("#main")).toContainText("شحن ومصاريف الكمية الناقصة");
  await clickHydrated(page.getByRole("button", { name: "سجّل رد المورد" }));
  const answer = page.getByRole("dialog", { name: `رد المورد على المطالبة ${claim.number}` });
  await expect(answer.getByText("منه شحن ومصاريف", { exact: false })).toContainText("29.89", { timeout: 20_000 });
  await answer.getByText("رفض", { exact: true }).click();
  await expect(answer.getByText("ألغِ المطالبة، ثم سجّلها بلا شحن", { exact: false })).toBeVisible();
  await answer.getByText("وافق", { exact: true }).click();
  await answer.getByLabel("المبلغ", { exact: false }).fill("109.30");
  await answer.getByRole("button", { name: "سجّل الرد" }).click();
  await expect(page.getByTestId("claim-open")).toContainText("0.59", { timeout: 20_000 });
  await expect(page.getByTestId("answer-1")).toContainText("29.73");

  // the credit note: both parts in dollars, on the page and on the paper; no pounds, no kind of expense, nobody else's name
  await page.getByTestId("answer-1").getByRole("link", { name: /^PRT-/ }).click();
  await expect(page.getByTestId("return-total")).toContainText("109.3", { timeout: 20_000 });
  await expect(page.locator("#main")).toContainText("الشحن والمصاريف");
  await page.emulateMedia({ media: "print" });
  const paper = await page.locator("#main").innerText();
  for (const has of ["قيمة البضاعة", "79.57", "الشحن والمصاريف", "29.73", "109.30"]) expect(paper, has).toContain(has);
  for (const never of ["273,250", "74,720", "1,868,000", "2,500", "ناقل سري", "شحن بحري"]) expect(paper, never).not.toContain(never);
  await page.emulateMedia({ media: "screen" });
  const whole = await page.content(); // nor in what the page carries with it
  for (const never of ["273250", "1868000", "ناقل سري"]) expect(whole, never).not.toContain(never);
  // and his statement says the total he accepted alone
  await page.goto(`/${w.id}/purchases/suppliers/${w.supplier}/statement`);
  await expect(page.locator("#main")).toContainText(claim.number, { timeout: 20_000 });
  const statement = await page.locator("#main").innerText();
  expect(statement).toContain("109.3");
  for (const never of ["29.73", "29.89", "79.57", "ناقل سري"]) expect(statement, never).not.toContain(never);

  // undone: the answer, then the claim; two are awaited again with their expense
  const standing = must(await w.db.from("purchase_claim_settlements").select("id").eq("claim_id", claim.id).single(), "answer") as { id: string };
  await rpc(w, "purchase_claim_settlement_cancel", { p_settlement_id: standing.id, p_reason: "تجربة", p_request_id: crypto.randomUUID() });
  await rpc(w, "purchase_claim_cancel", { p_claim_id: claim.id, p_reason: "تجربة", p_request_id: crypto.randomUUID() });
  const cost = must(await w.db.from("purchase_line_costs").select("expense_transit,goods_transit").eq("line_id", w.lines[0]).single(), "cost");
  expect(cost).toEqual({ expense_transit: 74720, goods_transit: 200000 });
});

test("the answer is lost and the page reloaded: the box stands as it was sent, and the same press makes one claim", async ({ page }) => {
  test.skip(skipReason !== null, skipReason ?? "");
  test.setTimeout(240_000);
  const w = await importWorld(page, true), dialog = closing(page);
  let done = false;
  await page.route(`**/${w.id}/purchases/**`, async (route) => {
    const r = route.request();
    if (done || r.method() !== "POST" || !r.postData()?.includes('"requestId"')) return route.fallback();
    done = true; // it never arrives
    return route.abort();
  });
  await page.goto(invoicePage(w));
  await clickHydrated(page.getByRole("button", { name: "أغلق الباقي" }));
  await dialog.getByRole("button", { name: "سجّل المطالبة" }).click({ timeout: 20_000 });
  await expect(dialog.getByText("لن يُسجَّل مرتين", { exact: false })).toBeVisible({ timeout: 20_000 });
  expect(await claims(w)).toEqual([]);
  await page.reload();
  await clickHydrated(page.getByRole("button", { name: "أغلق الباقي" }));
  await expect(dialog.getByLabel(BOX)).toBeChecked({ timeout: 20_000 });
  await expect(dialog.getByLabel(BOX)).toBeDisabled();
  await expect(dialog.getByText("يُطلب منه فوق ثمن البضاعة", { exact: false })).toHaveCount(0);
  await dialog.getByRole("button", { name: "سجّل المطالبة" }).click();
  await expect(dialog).toBeHidden({ timeout: 20_000 });
  expect((await claims(w)).map((c) => [Number(c.goods_amount), Number(c.freight_amount)])).toEqual([[80, 29.89]]);
});

test("the storekeeper: no button, no amount, and the server refuses; on the owner's phone nothing scrolls sideways", async ({ page, browser }) => {
  test.skip(skipReason !== null, skipReason ?? "");
  test.setTimeout(300_000);
  const w = await importWorld(page, true);
  const body = (qty: number) => ({ request_id: crypto.randomUUID(), invoice_id: w.invoice, includes_expenses: true, lines: [{ invoice_line_id: w.lines[0], qty, reason: "missing" }] });
  const claim = await rpc(w, "purchase_claim_post", { p_claim: body(1) });
  const { keeper, email } = await storekeeper(page, browser, w);
  const planted = ["14.94", "14.95", "54.94", "54.95", "37,360", "1868000", "1,868,000", claim.number as string], met: string[] = [], answers: Promise<{ url: string; text: string }>[] = [];
  keeper.on("response", (r) => { if (r.ok() && /text|json|x-component/.test(r.headers()["content-type"] ?? "") && !/_next\/static/.test(r.url())) answers.push(readBody(r, keeper.context(), { strict: true })); });
  for (const path of ["", "/purchases", `/purchases/invoices/${w.invoice}`, `/purchases/claims/${claim.id}`, "/purchases/claims", "/inventory/receipts", `/inventory/receipts/${w.invoice}`]) {
    await keeper.goto(`/${w.id}${path}`);
    await keeper.waitForLoadState("networkidle");
    await expect(keeper.getByRole("button", { name: "أغلق الباقي" }), path).toHaveCount(0);
  }
  const read = await Promise.all(answers);
  expect(read.length).toBeGreaterThan(5);
  for (const a of read) for (const p of planted) if (a.text.includes(p)) met.push(`${a.url}: ${p}`);
  expect(met).toEqual([]);
  const own = createClient(SUPABASE_URL, process.env.NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY ?? "", { auth: { persistSession: false } });
  expect((await own.auth.signInWithPassword({ email, password: PASSWORD })).error).toBeNull();
  for (const table of ["purchase_claims", "purchase_line_costs", "item_value_shifts"] as const) expect((await own.from(table).select("company_id")).data, table).toEqual([]);
  expect((await own.rpc("purchase_claim_post", { p_company_id: w.id, p_claim: body(1) })).error?.message).toBe("INSUFFICIENT_PERMISSION");
  expect((await claims(w)).length).toBe(1);

  await page.setViewportSize({ width: 390, height: 844 });
  await page.goto(invoicePage(w));
  await clickHydrated(page.getByRole("button", { name: "أغلق الباقي" }));
  const dialog = closing(page);
  await expect(dialog.getByLabel(BOX)).toBeVisible({ timeout: 20_000 });
  expect(await dialog.evaluate((d) => d.scrollWidth - d.clientWidth)).toBeLessThanOrEqual(0);
  await page.goto(`/${w.id}/purchases/claims/${claim.id}`);
  await expect(page.getByTestId("claim-freight")).toBeVisible({ timeout: 20_000 });
  expect(await page.evaluate(() => document.documentElement.scrollWidth - document.documentElement.clientWidth)).toBeLessThanOrEqual(0);
});
