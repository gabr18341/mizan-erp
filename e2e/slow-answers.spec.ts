import { createClient } from "@supabase/supabase-js";
import { expect, test } from "@playwright/test";
import type { Locator, Page } from "@playwright/test";
import { hydrated } from "./hydration";
import { notices } from "./notice";
import { pickOption, selectField } from "./search-select";
import { SUPABASE_URL, dbSkipReason, probeSupabase } from "./support";

// T014-2 fix round 2: the form moves to the refused field when the refusal ARRIVES, whatever the line. Real screens on sample data; the server's
// answer is written here and held back (the shops' lines are slow and drop: this is the usual case, not the rare one).
type Screen = {
  path: string;
  /** the field the server refuses, as the answer names it, and as it is found on the screen */
  refused: string; at: (page: Page) => Locator;
  fill: (page: Page) => Promise<unknown>; send: (page: Page) => Promise<unknown>;
};
const main = (page: Page) => page.getByRole("main");
const press = (page: Page, name: string) => main(page).getByRole("button", { name, exact: true }).filter({ visible: true }).last().click();
const screens: Record<string, Screen> = {
  expense: { path: "expense", refused: "amount", at: (p) => p.getByLabel(/^المبلغ/), fill: (p) => p.getByLabel(/^المبلغ/).fill("5"), send: (p) => press(p, "سجّل المصروف") },
  item: { path: "inventory/item-form", refused: "name_ar", at: (p) => main(p).getByLabel("الاسم بالعربية"), fill: (p) => main(p).getByLabel("الاسم بالعربية").fill("سكر"), send: (p) => main(p).locator("button[type=submit]").last().click() },
  branches: { path: "forms/branches", refused: "name_ar", at: (p) => main(p).getByLabel("الاسم بالعربية"),
    fill: async (p) => { await main(p).getByLabel("الاسم بالعربية").fill("فرع بحري"); await main(p).getByLabel("الرمز").fill("BH"); }, send: (p) => press(p, "احفظ") },
  voucher: { path: "vouchers?form=1", refused: "amount", at: (p) => p.getByRole("dialog").getByLabel(/^المبلغ/),
    fill: async (p) => { await pickOption(selectField(p.getByRole("dialog"), "الحساب المقابل"), "5221"); await p.getByRole("dialog").getByLabel(/^المبلغ/).fill("5"); },
    send: (p) => p.getByRole("dialog").getByRole("button", { name: "رحّل السند" }).click() },
  journal: { path: "journal-balanced", refused: "description", at: (p) => main(p).getByLabel("البيان"), fill: (p) => main(p).getByLabel("البيان").fill("إيجار"), send: (p) => press(p, "رحّل القيد") },
  // asked once more in a dialog before it is sent
  "purchase return": { path: "forms/purchase-return", refused: "amount", at: (p) => main(p).getByLabel(/^المبلغ/),
    fill: async (p) => { await pickOption(selectField(main(p), "المورد"), "شركة النيل"); await main(p).getByLabel(/^المبلغ/).first().fill("5"); },
    send: async (p) => { await main(p).locator("button[type=submit]").last().click(); await p.getByRole("dialog").locator(".mz-btn--danger").click(); } },
};

/** Every action of this page is refused for `field` after `delay`. */
const refuse = (page: Page, field: string, delay: number, more: Record<string, unknown> = {}, path = "**/design/**") =>
  answers(page, { ok: false, code: "VALIDATION_FAILED", detail: { errors: [{ field, code: "required", ...more }] } }, delay, path);
async function answers(page: Page, answer: unknown, delay: number, path = "**/design/**") {
  await page.route(path, async (route) => {
    if (route.request().method() !== "POST") return route.continue();
    await new Promise((r) => setTimeout(r, delay));
    await route.fulfill({ status: 200, headers: { "content-type": "text/x-component" }, body: `0:{"a":"$@1","f":"","b":"x"}\n1:${JSON.stringify(answer)}\n` }).catch(() => undefined);
  });
}

for (const [name, s] of Object.entries(screens)) for (const delay of [100, 2500, 8000]) {
  test(`${name}: refused after ${delay / 1000} s, the refused field has the focus and is in view`, async ({ page }) => {
    await page.setViewportSize({ width: 390, height: 664 });
    await page.goto(`/design/${s.path}`);
    await hydrated(s.at(page));
    await s.fill(page);
    await refuse(page, s.refused, delay);
    await s.send(page);
    await expect(s.at(page)).toHaveAttribute("aria-invalid", "true", { timeout: delay + 5_000 });
    await expect(s.at(page)).toBeFocused();
    await expect(s.at(page)).toBeInViewport({ ratio: 1 });
  });
}

test("the person pressed elsewhere while it was on its way: the refusal still brings him to the field", async ({ page }) => {
  await page.setViewportSize({ width: 390, height: 664 });
  await page.goto("/design/expense");
  await hydrated(screens.expense!.at(page));
  await screens.expense!.fill(page);
  await refuse(page, "amount", 2500);
  await screens.expense!.send(page);
  await page.getByRole("heading", { level: 1 }).click();
  await expect(screens.expense!.at(page)).toHaveAttribute("aria-invalid", "true", { timeout: 8_000 });
  await expect(screens.expense!.at(page)).toBeFocused();
});

// Fix round 3: a late refusal never takes the focus from someone who is writing. Every key typed while it is on its way, and after it came, stays in the
// field it was typed in; the refused field is marked and keeps its value; and the refusal is said.
const SAID = "راجع الحقول المعلّمة";
async function writesOn(page: Page, { into, keys, refused, kept, paste = false }: { into: Locator; keys: string; refused: Locator; kept: string; paste?: boolean }) {
  await into.click();
  if (paste) {
    await page.context().grantPermissions(["clipboard-read", "clipboard-write"]);
    await page.evaluate((text) => navigator.clipboard.writeText(text), keys);
    await page.keyboard.press("ControlOrMeta+v");
  }
  else await into.pressSequentially(keys, { delay: 300 }); // slower than the answer: it comes between two keys
  await expect(refused).toHaveAttribute("aria-invalid", "true", { timeout: 8_000 });
  await expect(into).toBeFocused();
  await expect(into).toHaveValue(keys);
  await expect(refused).toHaveValue(kept);
  await expect(notices(page, "error").filter({ hasText: SAID })).toBeVisible();
}

for (const paste of [false, true]) test(`item: a branch price ${paste ? "pasted" : "typed"} outside the form while the refusal is on its way stays whole, and the refusal is said`, async ({ page }) => {
  const item = screens.item!;
  await page.goto("/design/inventory/item-form");
  await hydrated(item.at(page));
  await item.fill(page);
  await refuse(page, item.refused, 2500);
  await item.send(page);
  await writesOn(page, { into: main(page).getByLabel("سعر الفرع", { exact: true }), keys: "125000.7512", refused: item.at(page), kept: "سكر", paste });
});

test("the focus stands in another field when the refusal comes, nothing typed yet: it is not taken", async ({ page }) => {
  const item = screens.item!;
  await page.goto("/design/inventory/item-form");
  await hydrated(item.at(page));
  await item.fill(page);
  await refuse(page, item.refused, 2500);
  await item.send(page);
  await writesOn(page, { into: main(page).getByLabel("سعر الفرع", { exact: true }), keys: "", refused: item.at(page), kept: "سكر" });
});

test("typing in a dialog that is not this form's (the dollar's rate) ends the wait too: closing it does not throw the person to the field", async ({ page }) => {
  const item = screens.item!;
  await page.goto("/design/inventory/item-form");
  await hydrated(item.at(page));
  await item.fill(page);
  await refuse(page, item.refused, 2500);
  await item.send(page);
  await page.getByRole("button", { name: /حدّث سعر الدولار/ }).click();
  const rate = page.getByRole("dialog").getByLabel("سعر الدولار بالجنيه");
  await rate.fill("");
  await rate.pressSequentially("2650.123456", { delay: 300 });
  await expect(rate).toBeFocused();
  await expect(rate).toHaveValue("2650.123456");
  await page.keyboard.press("Escape");
  await expect(rate).toBeHidden();
  await expect(item.at(page)).toHaveAttribute("aria-invalid", "true");
  await expect(item.at(page)).not.toBeFocused();
  await expect(notices(page, "error").filter({ hasText: SAID })).toBeVisible();
});

// «Go» of a phone's keyboard sends from inside a field: the focus stands in it, and the form still moves to the refused one
for (const delay of [100, 2500, 8000]) test(`sent by Enter from another field, refused after ${delay / 1000} s: the refused field has the focus and is in view`, async ({ page }) => {
  const s = screens.branches!;
  await page.setViewportSize({ width: 390, height: 664 });
  await page.goto(`/design/${s.path}`);
  await hydrated(s.at(page));
  await s.fill(page);
  await refuse(page, s.refused, delay);
  const city = main(page).getByLabel("المدينة");
  await city.press("Enter");
  await expect(city).toBeFocused();
  await expect(s.at(page)).toHaveAttribute("aria-invalid", "true", { timeout: delay + 5_000 });
  await expect(s.at(page)).toBeFocused();
  await expect(s.at(page)).toBeInViewport({ ratio: 1 });
  await expect(notices(page, "error")).toHaveCount(0);
});

test("sent by Enter, then typed on in the same field: nothing moves, and the refusal is said", async ({ page }) => {
  const s = screens.branches!;
  await page.setViewportSize({ width: 390, height: 664 });
  await page.goto(`/design/${s.path}`);
  await hydrated(s.at(page));
  await s.fill(page);
  await refuse(page, s.refused, 2500);
  const city = main(page).getByLabel("المدينة");
  await city.press("Enter");
  await writesOn(page, { into: city, keys: "0123456789", refused: s.at(page), kept: "فرع بحري" });
});

test("the next record typed while the save is on its way: the form empties the rest and keeps what was typed since", async ({ page }) => {
  const s = screens.branches!;
  await page.goto(`/design/${s.path}`);
  await hydrated(s.at(page));
  await s.fill(page);
  await answers(page, { ok: true, data: { id: "a1111111-1111-4111-8111-111111111111" } }, 2500);
  await s.send(page);
  await s.at(page).fill("فرع كسلا");
  await expect(notices(page, "success").filter({ hasText: "حُفظ الفرع" })).toBeVisible({ timeout: 8_000 });
  await expect(main(page).getByLabel("الرمز")).toHaveValue("");
  await expect(s.at(page)).toHaveValue("فرع كسلا");
});

test("the page was left while it was on its way: on coming back the refused field has the focus and is in view", async ({ page }) => {
  await page.setViewportSize({ width: 1280, height: 600 });
  await page.goto("/design/expense");
  await hydrated(screens.expense!.at(page));
  await screens.expense!.fill(page);
  await refuse(page, "amount", 2500);
  await screens.expense!.send(page);
  await page.evaluate(() => (window as unknown as { next: { router: { push: (h: string) => void } } }).next.router.push("/design/notes"));
  await page.waitForURL("**/design/notes");
  await page.waitForTimeout(3_000);
  await page.goBack();
  const amount = page.locator("input[name=amount]"); // the page left is kept in the document, and it has an amount too
  await expect(amount).toHaveAttribute("aria-invalid", "true", { timeout: 8_000 });
  await expect(amount).toBeFocused();
  await page.waitForTimeout(1_000);
  await expect(amount).toBeInViewport({ ratio: 1 });
});

// The supplier's page holds two forms, his card and his opening balance. It has no sample page, so it is the real one, with a database (CI; elsewhere it says why it skips).
test.describe("two forms on one page: the supplier's card and his opening balance", () => {
  let skipReason: string | null = "BLOCKER: Supabase was not probed";
  test.beforeAll(async () => { skipReason = dbSkipReason(await probeSupabase()); });
  test.beforeEach(() => test.skip(skipReason !== null, skipReason ?? ""));

  async function supplierPage(page: Page) {
    const password = "E2e-pass-" + Date.now();
    const [local, domain] = (process.env.E2E_EMAIL ?? "e2e@mizan.test").split("@");
    const email = `${local}+e2e-slow${Date.now()}${Math.floor(Math.random() * 1000)}@${domain}`;
    await page.goto("/signup");
    await page.getByLabel("البريد الإلكتروني").fill(email);
    await page.getByLabel("كلمة المرور").fill(password);
    await page.getByRole("button", { name: "أنشئ الحساب" }).click();
    await page.waitForURL("**/onboarding", { timeout: 20_000 });
    await page.getByLabel("اسم الشركة").fill("بقالة النيل");
    await page.getByLabel("اسم الفرع").fill("الفرع الرئيسي");
    await page.getByRole("button", { name: "التالي" }).click();
    await page.getByRole("button", { name: "أنشئ الشركة" }).click();
    await expect(page).toHaveURL(/\/[0-9a-f-]{36}$/, { timeout: 20_000 });
    const companyId = page.url().split("/").pop()!;
    const owner = createClient(SUPABASE_URL, process.env.NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY ?? "", { auth: { persistSession: false } });
    expect((await owner.auth.signInWithPassword({ email, password })).error).toBeNull();
    const made = await owner.rpc("supplier_upsert", { p_company_id: companyId, p_supplier: { name: "مورد النيل", currency: "SDG" } });
    expect(made.error).toBeNull();
    await page.goto(`/${companyId}/purchases/suppliers/${(made.data as { id: string }).id}`);
    return twoForms(page);
  }
  function twoForms(page: Page) {
    return { name: main(page).getByLabel("الاسم", { exact: true }), phone: main(page).getByLabel("الهاتف", { exact: true }), amount: main(page).getByLabel(/^المبلغ/).first(),
      save: main(page).getByRole("button", { name: "احفظ المورد" }), open: main(page).getByRole("button", { name: "سجّل الرصيد الافتتاحي" }) };
  }

  test("his opening is sent, his phone is typed: neither is mixed, and the refusal is said", async ({ page }) => {
    const f = await supplierPage(page);
    await hydrated(f.open);
    await f.amount.fill("500");
    await refuse(page, "amount", 2500, { line: 1 }, "**/purchases/suppliers/**");
    await f.open.click();
    await f.phone.click();
    await f.phone.pressSequentially("0123456789", { delay: 300 });
    await expect(notices(page, "error").filter({ hasText: SAID })).toBeVisible({ timeout: 8_000 });
    await expect(f.phone).toBeFocused();
    await expect(f.phone).toHaveValue("0123456789");
    await expect(f.amount).toHaveValue("500");
  });

  test("his card is sent, his opening is typed: neither is mixed, and the refusal is said", async ({ page }) => {
    const f = await supplierPage(page);
    await hydrated(f.save);
    await f.name.fill("مورد النيل الأزرق");
    await refuse(page, "name", 2500, {}, "**/purchases/suppliers/**");
    await f.save.click();
    await writesOn(page, { into: f.amount, keys: "1234567890", refused: f.name, kept: "مورد النيل الأزرق" });
  });
});
