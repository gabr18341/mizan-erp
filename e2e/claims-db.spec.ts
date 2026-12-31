import { createClient } from "@supabase/supabase-js";
import { expect, test } from "@playwright/test";
import type { Page } from "@playwright/test";
import { DRUG, PASSWORD, RICE, claimWorld, claimsOf, must, receiveSome, storekeeper } from "./claims-world";
import type { ClaimWorld } from "./claims-world";
import { INVENTORY_REPORTS } from "../src/lib/inventory/reports";
import { clickHydrated } from "./hydration";
import { expectNotice } from "./notice";
import { SUPABASE_URL, dbSkipReason, probeSupabase, readBody } from "./support";

// Claims on a supplier (T013 PR 3) against a real database (CI: local stack; elsewhere it names why it skips): what will not come is closed, a lost answer is one claim,
// his answer, both cancels, a return by batch, and a storekeeper who reads none of it.
let skipReason: string | null = "BLOCKER: Supabase was not probed";
test.beforeAll(async () => { skipReason = dbSkipReason(await probeSupabase()); });

const invoicePage = (w: ClaimWorld) => `/${w.id}/purchases/invoices/${w.invoice}`;
const closing = (page: Page) => page.getByRole("dialog", { name: "إغلاق ما لن يصل" });
const wide = (page: Page) => page.evaluate(() => document.documentElement.scrollWidth - document.documentElement.clientWidth);

test("the rest is closed: the answer is lost, the dialog closed and opened again, and it is one claim; he accepts a part; it is all undone", async ({ page }) => {
  test.skip(skipReason !== null, skipReason ?? "");
  test.setTimeout(300_000);
  const w = await claimWorld(page);
  await receiveSome(w);

  let presses = 0;
  await page.route(`**${invoicePage(w)}**`, async (route) => {
    const r = route.request();
    if (r.method() !== "POST" || !r.postData()?.includes('"invoiceLineId"')) return route.continue();
    presses += 1;
    if (presses > 1) return route.continue();
    await route.fetch();
    return route.abort();
  });
  await page.goto(invoicePage(w));
  await clickHydrated(page.getByRole("button", { name: "أغلق الباقي" }));
  const dialog = closing(page);
  await expect(dialog.getByLabel("ما لن يصل من أرز النيل")).toHaveValue("4", { timeout: 20_000 });
  await expect(dialog.getByLabel("ما لن يصل من بنادول")).toHaveValue("3");
  await dialog.getByLabel("ما لن يصل من بنادول").fill("0"); // it is still coming
  await dialog.getByLabel("سبب أرز النيل").selectOption("damaged");
  await dialog.getByRole("button", { name: "سجّل المطالبة" }).click();
  await expect(dialog.getByText("لن يُسجَّل مرتين", { exact: false })).toBeVisible({ timeout: 20_000 });
  await dialog.getByRole("button", { name: "رجوع" }).last().click();
  await expect(dialog).toBeHidden();
  await expect(page.getByText("وربما سُجّل ما أرسلته", { exact: false })).toBeVisible(); // the page says it while the dialog is closed
  await page.getByRole("button", { name: "أغلق الباقي" }).click();
  await expect(dialog.getByLabel("ما لن يصل من أرز النيل")).toHaveValue("4");
  await dialog.getByRole("button", { name: "سجّل المطالبة" }).click();
  await expect(dialog).toBeHidden({ timeout: 20_000 });
  expect(presses).toBe(2);
  const [claim, ...others] = await claimsOf(w);
  expect(others).toEqual([]);
  expect([claim.status, Number(claim.goods_amount), Number(claim.open_amount)]).toEqual(["open", 4 * RICE, 4 * RICE]);
  const row = page.getByTestId(`claim-${claim.number}`);
  await expect(row).toContainText("14,876", { timeout: 20_000 });
  await expect(page.getByTestId(/^prcv-/).first()).toContainText("4");

  // the list, and his answer: he accepts 5,000 of it
  await page.goto(`/${w.id}/purchases/claims`);
  await expect(page.getByTestId("claims-open-شركة الحبوب")).toContainText("14,876", { timeout: 20_000 });
  await clickHydrated(row.getByRole("button", { name: "سجّل رد المورد" }));
  const answer = page.getByRole("dialog", { name: `رد المورد على المطالبة ${claim.number}` });
  await answer.getByLabel("المبلغ", { exact: false }).fill("20000");
  await answer.getByRole("button", { name: "سجّل الرد" }).click();
  await expect(answer.getByText("أكثر من الباقي في المطالبة", { exact: false }).first()).toBeVisible({ timeout: 20_000 });
  await answer.getByLabel("المبلغ", { exact: false }).fill("5000");
  await answer.getByRole("button", { name: "سجّل الرد" }).click();
  await expect(page.getByTestId(`claim-open-${claim.number}`)).toContainText("9,876", { timeout: 20_000 });

  // the credit note says which claim it is of, on the page and in the list
  await page.goto(`/${w.id}/purchases/returns`);
  await page.getByRole("link", { name: /^PRT-/ }).click();
  await expect(page.locator("#main")).toContainText(`إشعار دائن عن مطالبة ${claim.number}`, { timeout: 20_000 });
  await page.getByRole("link", { name: claim.number }).first().click();
  await expect(page).toHaveURL(/\/purchases\/claims\/[0-9a-f-]{36}/, { timeout: 20_000 });

  // a claim answered in part is not cancelled: first its settlement, then the claim; then 4 are awaited again
  await expect(page.getByRole("button", { name: "ألغِ المطالبة" })).toHaveCount(0);
  await clickHydrated(page.getByRole("button", { name: "ألغِ التسوية" }));
  const undo = page.getByRole("dialog", { name: `إلغاء آخر تسوية للمطالبة ${claim.number}` });
  await expect(undo.getByRole("button", { name: "ألغِ التسوية" })).toBeDisabled();
  await undo.getByLabel("السبب").fill("ردّ على مطالبة أخرى");
  await undo.getByRole("button", { name: "ألغِ التسوية" }).click();
  await expect(page.getByTestId("claim-open")).toContainText("14,876", { timeout: 20_000 });
  await expect(page.getByTestId("answer-1")).toContainText("ملغى");
  await page.getByRole("button", { name: "ألغِ المطالبة" }).click();
  const cancel = page.getByRole("dialog", { name: `إلغاء المطالبة ${claim.number}` });
  await cancel.getByLabel("السبب").fill("وصل الباقي");
  await cancel.getByRole("button", { name: "ألغِ المطالبة" }).click();
  await expect(page.getByText("أُلغيت هذه المطالبة: وصل الباقي")).toBeVisible({ timeout: 20_000 });
  const line = must(await w.db.from("purchase_line_receipts").select("open_qty,short_qty").eq("line_id", w.lines[0]).single(), "line");
  expect(line).toEqual({ open_qty: 4, short_qty: 0 });
  await page.goto(`/${w.id}/purchases/returns`);
  await expect(page.getByTestId(/^pret-/)).toContainText("ملغى", { timeout: 20_000 });
});

test("the answer is lost and the page reloaded: the same press makes one claim, and one settlement; and the page says when the first one was recorded", async ({ page }) => {
  test.skip(skipReason !== null, skipReason ?? "");
  test.setTimeout(300_000);
  const w = await claimWorld(page, 17);
  await receiveSome(w);
  /** The next press reaches the server or does not, and its answer never comes back. */
  const lose = async (arrives: boolean) => {
    let done = false;
    await page.route(`**/${w.id}/purchases/**`, async (route) => {
      const r = route.request();
      if (done || r.method() !== "POST" || !r.postData()?.includes('"requestId"')) return route.fallback();
      done = true;
      if (arrives) await route.fetch();
      return route.abort();
    });
  };
  const settlements = async () => must(await w.db.from("purchase_claim_settlements").select("amount,tax_amount,status").eq("company_id", w.id), "settlements") as { amount: number; tax_amount: number; status: string }[];

  // it never arrived: after a reload the dialog shows what was sent, and sends it as it was
  await lose(false);
  await page.goto(invoicePage(w));
  await clickHydrated(page.getByRole("button", { name: "أغلق الباقي" }));
  const dialog = closing(page), rice = dialog.getByLabel("ما لن يصل من أرز النيل");
  await expect(rice).toHaveValue("4", { timeout: 20_000 });
  await rice.fill("2");
  await dialog.getByLabel("ما لن يصل من بنادول").fill("0");
  await dialog.getByRole("button", { name: "سجّل المطالبة" }).click();
  await expect(dialog.getByText("لن يُسجَّل مرتين", { exact: false })).toBeVisible({ timeout: 20_000 });
  expect(await claimsOf(w)).toEqual([]);
  await page.reload();
  await expect(page.getByText("وربما سُجّل ما أرسلته", { exact: false })).toBeVisible({ timeout: 20_000 });
  await lose(true); // and this time it does arrive
  await clickHydrated(page.getByRole("button", { name: "أغلق الباقي" }));
  await expect(rice).toHaveValue("2");
  await expect(rice).toBeDisabled();
  await dialog.getByRole("button", { name: "سجّل المطالبة" }).click();
  await expect.poll(async () => (await claimsOf(w)).length, { timeout: 20_000 }).toBe(1);

  // recorded: the page finds it among its own claims; the same press again is the same claim
  await page.reload();
  const [claim] = await claimsOf(w);
  await expect(page.getByText(`سُجّلت (المطالبة ${claim.number})`, { exact: false })).toBeVisible({ timeout: 20_000 });
  await clickHydrated(page.getByRole("button", { name: "أغلق الباقي" }));
  await expect(rice).toHaveValue("2");
  await dialog.getByRole("button", { name: "سجّل المطالبة" }).click();
  await expect(dialog).toBeHidden({ timeout: 20_000 });
  expect((await claimsOf(w)).map((c) => Number(c.goods_amount))).toEqual([2 * RICE]);

  // his answer to a part of it: the same
  const claimPage = `/${w.id}/purchases/claims/${claim.id}`;
  await page.goto(claimPage);
  await lose(true);
  await clickHydrated(page.getByRole("button", { name: "سجّل رد المورد" }));
  const answer = page.getByRole("dialog", { name: `رد المورد على المطالبة ${claim.number}` }), amount = answer.getByLabel("المبلغ قبل الضريبة", { exact: false });
  await amount.fill("2000");
  await answer.getByRole("button", { name: "سجّل الرد" }).click();
  await expect.poll(async () => (await settlements()).length, { timeout: 20_000 }).toBe(1);
  await page.reload();
  await clickHydrated(page.getByRole("button", { name: "سجّل رد المورد" }));
  await expect(amount).toHaveValue("2000");
  await answer.getByRole("button", { name: "سجّل الرد" }).click();
  await expect(answer).toBeHidden({ timeout: 20_000 });
  expect((await settlements()).map((s) => [Number(s.amount), Number(s.tax_amount)])).toEqual([[2000, 340]]);

  // the figures say what they are: 5,438 open before tax and 924.46 with it; the credit note is 2,340, and its cancel says so
  await page.goto(`/${w.id}/purchases/claims`);
  await expect(page.getByText("المفتوح عليه قبل الضريبة")).toBeVisible({ timeout: 20_000 });
  await expect(page.getByTestId("claims-open-شركة الحبوب")).toContainText("5,438");
  await expect(page.getByTestId("claims-open-tax-شركة الحبوب")).toContainText("924.46");
  await clickHydrated(page.getByRole("button", { name: "ألغِ التسوية" }));
  const undo = page.getByRole("dialog", { name: `إلغاء آخر تسوية للمطالبة ${claim.number}` });
  await expect(undo).toContainText("2,340");
  await expect(undo).toContainText("منه ضريبة");
  await undo.getByLabel("السبب").fill("خطأ");
  await lose(true);
  await undo.getByRole("button", { name: "ألغِ التسوية" }).click();
  await expect.poll(async () => (await settlements())[0].status, { timeout: 20_000 }).toBe("cancelled");
  await page.reload();
  await expect(page.getByText(`سُجّلت (المطالبة ${claim.number})`, { exact: false })).toBeVisible({ timeout: 20_000 });
  await clickHydrated(page.getByRole("button", { name: "حسنًا" }));
  await expect(page.getByText(`سُجّلت (المطالبة ${claim.number})`, { exact: false })).toHaveCount(0);
});

test("a purchase with a claim is not cancelled: the refusal names it; and of what arrived a batch goes back", async ({ page }) => {
  test.skip(skipReason !== null, skipReason ?? "");
  test.setTimeout(180_000);
  const w = await claimWorld(page);
  const claim = must(await w.db.rpc("purchase_claim_post", { p_company_id: w.id, p_claim: { request_id: crypto.randomUUID(), invoice_id: w.invoice, outcome: "open", lines: [{ invoice_line_id: w.lines[0], unit_id: w.unit, qty: 2, reason: "missing" }] } }), "claim") as { number: string };
  await page.goto(invoicePage(w));
  await clickHydrated(page.getByRole("button", { name: "ألغِ الفاتورة" }));
  const dialog = page.getByRole("dialog", { name: "إلغاء فاتورة المشتريات" });
  await dialog.getByLabel("سبب الإلغاء").fill("سُجّلت مرتين");
  await dialog.getByRole("button", { name: "نعم، ألغِ" }).click();
  await expect(page.getByTestId("purchase-error")).toContainText(`المطالبة ${claim.number}`, { timeout: 20_000 });

  await receiveSome(w);
  await page.goto(invoicePage(w));
  await page.getByRole("link", { name: "أرجع بضاعة" }).click();
  await expect(page.getByText("التشغيلة A-1")).toBeVisible({ timeout: 20_000 });
  const back = page.getByLabel("كمية بنادول المرتجعة");
  await expect(back).toHaveCount(2);
  await back.last().fill("4"); // 3 of it came
  await clickHydrated(page.getByRole("button", { name: "سجّل المرتجع" }));
  await expect(page.getByText("أكثر مما يمكن إرجاعه.").first()).toBeVisible();
  await back.last().fill("2");
  await page.getByRole("button", { name: "سجّل المرتجع" }).click();
  await page.getByRole("dialog", { name: "تسجيل مرتجع البضاعة" }).getByRole("button", { name: "نعم، سجّل" }).click();
  await expect(page.getByTestId("return-saved")).toBeVisible({ timeout: 20_000 });
  await expect(page.locator("#main")).toContainText("التشغيلة B-2", { timeout: 20_000 });
  const lines = must(await w.db.from("purchase_return_lines").select("qty,batches(batch_no)").eq("company_id", w.id), "return") as unknown as { qty: number; batches: { batch_no: string } }[];
  expect(lines.map((l) => [Number(l.qty), l.batches.batch_no])).toEqual([[2, "B-2"]]);
});

test("the storekeeper sees that a part was closed, and nowhere a claim, a reason, an amount or a link to it", async ({ page, browser }) => {
  test.skip(skipReason !== null, skipReason ?? "");
  test.setTimeout(300_000);
  const w = await claimWorld(page);
  const note = await receiveSome(w);
  const claim = must(await w.db.rpc("purchase_claim_post", { p_company_id: w.id, p_claim: { request_id: crypto.randomUUID(), invoice_id: w.invoice, outcome: "accepted", supplier_ref: "SUPREF77", notes: "ملاحظة سرية",
    lines: [{ invoice_line_id: w.lines[0], unit_id: w.unit, qty: 3, reason: "damaged" }, { invoice_line_id: w.lines[1], unit_id: w.unit, qty: 1, reason: "missing" }] } }), "claim") as { id: string; number: string; amount: number };
  expect(Number(claim.amount)).toBe(3 * RICE + DRUG);
  const { keeper, email } = await storekeeper(page, browser, w);

  // the figures and names planted, as they could be written anywhere: a price, a line, the claim, its credit note
  const figures = [RICE, DRUG, 3 * RICE, 3 * RICE + DRUG, 10 * RICE, 10 * DRUG, 10 * (RICE + DRUG), 6 * RICE, 7 * DRUG];
  const planted = [...figures.flatMap((n) => [String(n), n.toLocaleString("en-US")]), claim.number, claim.id, "CLM-", "PRT-", "SUPREF77", "ملاحظة سرية"];
  const met: string[] = [];
  // ids and longer numbers may hold the same digits by chance
  const clean = (text: string) => text.replaceAll(claim.id, "THE-CLAIM").replace(/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/g, "#");
  const seen = (text: string, p: string) => (p === claim.id ? text.includes("THE-CLAIM") : /^[\d,]+$/.test(p) ? new RegExp(`(?<![\\da-f.,])${p}(?![\\da-f])`).test(text) : text.includes(p));
  // the address he typed is his own; the answer must not say more than it
  const search = (where: string, text: string, asked = "") => { const t = clean(text); for (const p of planted) if (!asked.includes(p) && seen(t, p)) met.push(`${where}: ${p}`); };
  // the search finds them where they are: on the owner's page of the claim
  await page.goto(`/${w.id}/purchases/claims/${claim.id}`);
  await expect(page.getByTestId("claim-amount")).toBeVisible({ timeout: 20_000 });
  search("the owner", await page.content());
  expect(met.map((m) => m.replace("the owner: ", ""))).toEqual(expect.arrayContaining([(3 * RICE + DRUG).toLocaleString("en-US"), claim.number, claim.id, "PRT-", "SUPREF77", "ملاحظة سرية"]));
  met.length = 0;

  const answers: Promise<{ url: string; text: string; unreadable: boolean }>[] = [];
  keeper.on("response", (r) => { if (r.ok() && /text|json|x-component/.test(r.headers()["content-type"] ?? "") && !/_next\/static/.test(r.url())) answers.push(readBody(r, keeper.context(), { strict: true })); });
  for (const path of ["", "/inventory", "/inventory/receipts", `/inventory/receipts/${note}`, `/inventory/receipts/print?invoice=${w.invoice}`, `/inventory/receipts/new?invoice=${w.invoice}`, "/inventory/items", `/inventory/items/${w.rice}`, "/inventory/slips", "/inventory/transfers",
    "/inventory/counts", "/inventory/write-offs", "/inventory/deliveries", "/inventory/warehouses", "/inventory/reports", ...INVENTORY_REPORTS.map((r) => `/inventory/reports/${r}`), "/purchases", "/purchases/claims", `/purchases/claims/${claim.id}`, `/purchases/invoices/${w.invoice}`, "/purchases/returns", "/settings/audit"]) {
    await keeper.goto(`/${w.id}${path}`);
    await expect(keeper.locator("#main, [data-testid=slip-paper]").first(), path).toBeVisible({ timeout: 20_000 });
    await keeper.waitForLoadState("networkidle");
    search(path, await keeper.content(), path);
    await expect(keeper.locator('a[href*="/claims"]'), path).toHaveCount(0);
  }
  const files = ["inventory/receipts/export?", "inventory/slips/export?", "inventory/items/export?", "inventory/deliveries/export?", ...INVENTORY_REPORTS.map((r) => `inventory/reports/${r}?format=csv&`), "purchases/export/invoices?", "purchases/export/ap-aging?"];
  for (const f of files) search(f, await (await keeper.request.get(`/api/${f}company=${w.id}`)).text());
  expect((await (await keeper.request.get(`/api/inventory/receipts/export?company=${w.id}`)).text()).trim().split("\r\n").length).toBeGreaterThan(1);
  const read = await Promise.all(answers);
  expect(read.length).toBeGreaterThan(10);
  // a body the browser no longer has and that cannot be fetched again (a press's answer) would pass unread: there is none here
  expect(read.filter((a) => a.unreadable).map((a) => a.url)).toEqual([]);
  for (const a of read) search(a.url, a.text, a.url);
  expect(met).toEqual([]);

  await keeper.goto(`/${w.id}/inventory/receipts`);
  const row = keeper.getByTestId(/^unreceived-PUR/).filter({ hasText: "أرز النيل" }); // 10 bought, 6 arrived, 3 closed, 1 left
  await expect(row).toContainText("6", { timeout: 20_000 });
  const cells = (await row.locator("td").allInnerTexts()).map((x) => /(?:^|\s)(\d+)(?:\s|$)/.exec(x.trim())?.[1]);
  expect(cells).toEqual(expect.arrayContaining(["10", "6", "3", "1"]));
  await expect(keeper.locator("#main")).toContainText("أُغلق");
  // of the quantities, that a part was closed; and the reason of a refused date is a cost, not a claim
  await keeper.goto(`/${w.id}/inventory/receipts/new?invoice=${w.invoice}`);
  await expect(keeper.getByLabel(/^الكمية المستلمة أرز النيل/)).toHaveValue("1", { timeout: 20_000 });
  await expect(keeper.locator("#main")).toContainText("أُغلق");
  const own = createClient(SUPABASE_URL, process.env.NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY ?? "", { auth: { persistSession: false } });
  expect((await own.auth.signInWithPassword({ email, password: PASSWORD })).error).toBeNull();
  for (const t of ["purchase_claims", "purchase_claim_lines", "purchase_claim_settlements", "purchase_cost_spreads", "item_value_shifts", "purchase_returns", "purchase_line_costs"]) {
    const r = await own.from(t).select("*").eq("company_id", w.id);
    expect(r.data ?? [], t).toEqual([]);
  }
  for (const [rpc, args] of [["purchase_claim_post", { p_claim: { request_id: crypto.randomUUID(), invoice_id: w.invoice, lines: [{ invoice_line_id: w.lines[0], unit_id: w.unit, qty: 1, reason: "missing" }] } }], ["purchase_claim_cancel", { p_claim_id: claim.id, p_reason: "x", p_request_id: crypto.randomUUID() }]] as const) {
    const r = await own.rpc(rpc, { p_company_id: w.id, ...args });
    expect(r.error?.message, rpc).toBe("INSUFFICIENT_PERMISSION");
  }
});

test("on a phone nothing of it scrolls sideways", async ({ page }) => {
  test.skip(skipReason !== null, skipReason ?? "");
  test.setTimeout(180_000);
  const w = await claimWorld(page);
  await receiveSome(w);
  await page.setViewportSize({ width: 390, height: 844 });
  await page.goto(invoicePage(w));
  await clickHydrated(page.getByRole("button", { name: "أغلق الباقي" }));
  await expect(closing(page).getByLabel("ما لن يصل من أرز النيل")).toBeVisible({ timeout: 20_000 });
  expect(await closing(page).evaluate((d) => d.scrollWidth - d.clientWidth)).toBeLessThanOrEqual(0);
  await closing(page).getByRole("radio", { name: "رفض" }).check();
  await closing(page).getByRole("button", { name: "سجّل المطالبة" }).click();
  await expectNotice(page, "success", "ورفضها المورد", { timeout: 20_000 });
  const [claim] = await claimsOf(w);
  expect(claim.status).toBe("settled");
  for (const path of [`/purchases/invoices/${w.invoice}`, "/purchases/claims?tab=all", `/purchases/claims/${claim.id}`, `/purchases/returns/new?invoice=${w.invoice}`]) {
    await page.goto(`/${w.id}${path}`);
    await expect(page.locator("#main h1").first()).toBeVisible({ timeout: 20_000 });
    expect(await wide(page), path).toBeLessThanOrEqual(0);
  }
});
