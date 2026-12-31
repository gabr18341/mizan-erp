import { expect, test } from "@playwright/test";
import type { Page } from "@playwright/test";
import { hydrated } from "./hydration";
import { pdfStats } from "./pdf-stats";

// Receipts (T013) on sample data (/design/receipts): a purchase into two warehouses (form, invoice), the return that asks which one, the numbered paper and its print.
const at = (screen: string) => `/design/receipts/${screen}`;
const english = (page: Page) => page.context().addCookies([{ name: "mizan_locale", value: "en", url: "http://localhost:3100" }]);
const MONEY = /60[,.]?000|1[,.]?200[,.]?000|9[,.]?500|4[,.]?200|السعر|الإجمالي|التكلفة|القيمة|Price|Total|Cost|Value/;
const SUGAR = "سكر الأمل 1 كيلو", RICE = "أرز بسمتي 5 كيلو", MILK = "لبن بودرة 400 جرام";

test("the form: each line has its warehouse, a line without its own follows the invoice's", async ({ page }) => {
  await page.goto(at("form"));
  const top = page.getByLabel("المخزن المستلم"), of = (item: string) => page.getByLabel(`مخزن ${item}`, { exact: true });
  await expect(of(RICE)).toHaveValue(/02$/);
  const main = await top.inputValue(), back = await of(RICE).inputValue();
  expect(await of(SUGAR).inputValue()).toBe(main);
  await hydrated(top);
  await top.selectOption(back);
  await expect(of(SUGAR)).toHaveValue(back); // it had none of its own
  await expect(of(RICE)).toHaveValue(back);
  await of(RICE).selectOption(main);
  await expect(of(RICE)).toHaveValue(main);
  await expect(of(SUGAR)).toHaveValue(back);
});

test("«اشتريت بضاعة» asks for no warehouse on a line", async ({ page }) => {
  await page.goto(`${at("form")}?quick=1`);
  await expect(page.getByLabel(`كمية ${SUGAR}`)).toBeVisible();
  await expect(page.getByLabel(`مخزن ${SUGAR}`, { exact: true })).toHaveCount(0);
});

test("the invoice names the warehouses and links a numbered paper for each; into one warehouse it reads as before", async ({ page }) => {
  await page.goto(at("invoice"));
  const table = page.locator("#main").getByRole("table", { name: "الأصناف" }).first();
  await expect(table.getByRole("columnheader", { name: "المخزن", exact: true })).toBeVisible();
  for (const n of ["GRN-MAIN-000094", "GRN-MAIN-000095"]) await expect(page.getByRole("link", { name: n })).toHaveAttribute("href", /inventory\/receipts\/[0-9a-f-]{36}/);
  await expect(page.getByRole("link", { name: "اطبع كل الأذون" })).toHaveAttribute("href", /inventory\/receipts\/print\?invoice=/);
  await page.goto(`${at("invoice")}?state=one`);
  await expect(page.getByRole("link", { name: "GRN-MAIN-000094" })).toBeVisible();
  await expect(table.getByRole("columnheader", { name: "المخزن", exact: true })).toHaveCount(0);
  await expect(page.getByRole("link", { name: "اطبع كل الأذون" })).toHaveCount(0);
});

test("the return asks which warehouse, and shows only what went into it", async ({ page }) => {
  await page.goto(at("return"));
  const from = page.getByRole("group", { name: "من أي مخزن ترجع؟" }), qty = (item: string) => page.getByLabel(`كمية ${item} المرتجعة`);
  await expect(from.getByRole("radio")).toHaveCount(2);
  await expect(from.getByRole("radio").first()).toBeChecked();
  await expect(qty(SUGAR)).toBeVisible();
  await expect(qty(RICE)).toHaveCount(0);
  await hydrated(from.getByRole("radio").last());
  await qty(SUGAR).fill("1");
  await from.getByRole("radio").last().check();
  await expect(qty(RICE)).toBeVisible();
  await expect(qty(MILK)).toBeVisible();
  await expect(qty(SUGAR)).toHaveCount(0);
  await expect(page.getByText("ما كتبته للمخزن الآخر لا يدخل في هذا المرتجع", { exact: false })).toBeVisible();
});

test("the paper's page: its invoice for who opens purchases, only the number for the storekeeper; cancelled, it says why", async ({ page }) => {
  await page.goto(at("note"));
  await expect(page.getByRole("heading", { level: 1 })).toContainText("GRN-MAIN-000095");
  await expect(page.getByRole("link", { name: "PUR-MAIN-000207" })).toHaveAttribute("href", /purchases\/invoices\//);
  await expect(page.getByTestId("line-MLK1")).toContainText(/LB.2708/);
  const res = await page.goto(`${at("note")}?as=store`);
  expect(await res!.text()).not.toMatch(/1,?200,?000|60,?000|9,?500/);
  await expect(page.locator("#main").getByText("PUR-MAIN-000207").first()).toBeVisible();
  await expect(page.getByRole("link", { name: /PUR-/ })).toHaveCount(0);
  await page.goto(`${at("note")}?cancelled=1`);
  await expect(page.getByText("أُلغي هذا الإذن مع فاتورته", { exact: false })).toContainText("سُجّلت مرتين");
});

for (const [screen, pages] of [["note", 1], ["papers", 2]] as const) {
  for (const lang of ["ar", "en"] as const) {
    test(`on paper, ${screen} (${lang}): a sheet for each receipt, no price`, async ({ page }) => {
      if (lang === "en") await english(page);
      await page.goto(at(screen));
      await expect(page.locator("html")).toHaveClass(/mz-print-(report|doc)/); // the print scope is on
      await page.emulateMedia({ media: "print" });
      const sheets = page.getByTestId("slip-paper");
      await expect(sheets).toHaveCount(pages);
      await expect(sheets.last()).toContainText("GRN-MAIN-000095");
      expect(await page.locator("body").innerText()).not.toMatch(MONEY);
      expect(pdfStats(await page.pdf({ preferCSSPageSize: true })).pages).toBe(pages);
    });
  }
}

for (const width of [320, 390, 1280]) {
  test(`no screen runs off a window ${width} wide`, async ({ page }) => {
    await page.setViewportSize({ width, height: 800 });
    // the papers on a screen of 320 are left out, as those of the deliveries are: a sheet keeps the columns of its goods
    for (const s of ["form", "form?quick=1", "invoice", "return", "note", "later", "later-invoice", "invoices", "report", "receive", "receive?error=1", "receive?warehouse=back", "receive?warehouse=ask", "receive?warehouse=done", "later-note", "later-note?reverse=1", ...(width > 320 ? ["papers", "later-papers"] : [])]) {
      await page.goto(at(s));
      await expect(page.locator("#main")).toBeVisible();
      expect(await page.evaluate(() => document.documentElement.scrollWidth - document.documentElement.clientWidth), s).toBeLessThanOrEqual(0);
    }
  });
}

test("a warehouse chosen on a line is kept when the invoice goes to it and away again, and through another branch and back; meanwhile the form says it does not hold", async ({ page }) => {
  await page.goto(at("form"));
  const top = page.getByLabel("المخزن المستلم"), of = (item: string) => page.getByLabel(`مخزن ${item}`, { exact: true });
  const main = await top.inputValue(), back = await of(RICE).inputValue();
  const words = page.getByText("غيّرت فرع الفاتورة", { exact: false });
  await hydrated(top);
  // W -> W2 -> W: W2 was the line's own choice
  await top.selectOption(back);
  await top.selectOption(main);
  await expect(of(SUGAR)).toHaveValue(main);
  await expect(of(RICE)).toHaveValue(back);
  await expect(words).toHaveCount(0);
  // through a warehouse of another branch and back
  const other = await top.locator("option").evaluateAll((os, known) => os.map((o) => (o as HTMLOptionElement).value).find((v) => v && !known.includes(v)), [main, back]);
  await top.selectOption(other!);
  await expect(words).toContainText(RICE);
  await expect(words).toContainText(MILK);
  await expect(words).not.toContainText(SUGAR);
  await top.selectOption(main);
  await expect(words).toHaveCount(0);
  await expect(of(RICE)).toHaveValue(back);
  await expect(of(SUGAR)).toHaveValue(main);
});

test("the form says a warehouse on EVERY line it sends: null for the invoice's, and for one that does not hold in this branch", async ({ page }) => {
  const sent: { lines: { warehouseId?: string | null }[] }[] = [];
  await page.route("**/design/receipts/**", async (route) => {
    const r = route.request();
    if (r.method() !== "POST") return route.continue();
    sent.push((JSON.parse(r.postData()!) as { invoice: (typeof sent)[0] }[])[0].invoice);
    return route.abort();
  });
  await page.goto(at("form"));
  const top = page.getByLabel("المخزن المستلم"), save = page.getByRole("button", { name: "احفظ كمسودة" });
  const main = await top.inputValue(), back = await page.getByLabel(`مخزن ${RICE}`, { exact: true }).inputValue();
  await hydrated(save);
  await save.click();
  await expect.poll(() => sent.length).toBe(1);
  expect(sent[0].lines.map((l) => l.warehouseId)).toEqual([null, back, back]);
  const other = await top.locator("option").evaluateAll((os, known) => os.map((o) => (o as HTMLOptionElement).value).find((v) => v && !known.includes(v)), [main, back]);
  await expect(save).toBeEnabled();
  await top.selectOption(other!);
  await save.click();
  await expect.poll(() => sent.length).toBe(2);
  expect(sent[1].lines.map((l) => l.warehouseId)).toEqual([null, null, null]);
});

/** What the next presses of a design page send to their action; the answer is lost each time. */
async function lost<T>(page: Page): Promise<T[]> {
  const sent: T[] = [];
  await page.route("**/design/receipts/**", async (route) => {
    const r = route.request();
    if (r.method() !== "POST") return route.continue();
    sent.push((JSON.parse(r.postData()!) as T[])[0]);
    return route.abort();
  });
  return sent;
}

test("the return says the warehouse the person chose in the body it sends", async ({ page }) => {
  const sent = await lost<{ warehouseId?: string; lines: { originalLineId: string; qty: string }[] }>(page);
  await page.goto(at("return"));
  const second = page.getByRole("group", { name: "من أي مخزن ترجع؟" }).getByRole("radio").last();
  await hydrated(second);
  await second.check();
  await page.getByLabel(`كمية ${RICE} المرتجعة`).fill("3");
  await page.getByRole("button", { name: "سجّل المرتجع" }).click();
  await page.getByRole("dialog", { name: "تسجيل مرتجع البضاعة" }).getByRole("button", { name: "نعم، سجّل" }).click();
  await expect.poll(() => sent.length).toBe(1);
  expect(sent[0].warehouseId).toMatch(/02$/);
  expect(sent[0].lines).toEqual([expect.objectContaining({ qty: "3" })]);
});

test("received later: the form says how in every body, asks for the arrival and for no batch; back to «now» it asks for the batch again", async ({ page }) => {
  const sent = await lost<{ invoice: { receiptMode?: string; expectedArrivalDate?: string | null; lines: { batchNo?: string }[] } }>(page);
  await page.goto(at("later"));
  const how = page.getByRole("group", { name: "الاستلام" }), save = page.getByRole("button", { name: "احفظ كمسودة" });
  await expect(how.getByRole("radio", { name: "استلام لاحق" })).toBeChecked();
  await expect(page.getByText("التحديث القادم")).toHaveCount(0); // returns and claims are here (T013 PR 3)
  await expect(page.getByLabel(`تشغيلة ${MILK}`)).toHaveCount(0);
  await hydrated(save);
  await save.click();
  await expect.poll(() => sent.length).toBe(1);
  expect(sent[0].invoice).toMatchObject({ receiptMode: "later", expectedArrivalDate: "2027-01-10" });
  await how.getByRole("radio", { name: "استلام فوري" }).check();
  await expect(page.getByText("الوصول المتوقع")).toHaveCount(0);
  await expect(page.getByLabel(`تشغيلة ${MILK}`)).toBeVisible();
  await expect(save).toBeEnabled();
  await save.click();
  await expect.poll(() => sent.length).toBe(2);
  expect(sent[1].invoice).toMatchObject({ receiptMode: "immediate", expectedArrivalDate: null });
});

test("a purchase received later: how much arrived, «استلم», its notes; what arrived can go back, and the rest be closed", async ({ page }) => {
  await page.goto(at("later-invoice"));
  await expect(page.getByText("استُلمت جزئيًا (92 من 140)")).toBeVisible();
  await expect(page.getByTestId("prcv-SUG1")).toContainText("8");
  await expect(page.getByRole("link", { name: "استلم", exact: true })).toHaveAttribute("href", /inventory\/receipts\/new\?invoice=/);
  for (const name of ["أرجع بضاعة", "إشعار دائن"]) await expect(page.getByRole("link", { name })).toHaveCount(1);
  await expect(page.getByRole("button", { name: "أغلق الباقي" })).toBeVisible();
  for (const n of ["GRN-MAIN-000097", "GRN-MAIN-000098", "GRN-MAIN-000099"]) await expect(page.getByRole("link", { name: n })).toHaveAttribute("href", /inventory\/receipts\/[0-9a-f-]{36}/);
  await page.goto(`${at("later-invoice")}?state=none`);
  await expect(page.getByText("لم تُستلم", { exact: true })).toBeVisible();
  await expect(page.getByRole("link", { name: "أرجع بضاعة" })).toHaveCount(0); // nothing came: nothing goes back
  await page.goto(at("invoices"));
  await expect(page.getByTestId("pinv-PUR-MAIN-000211")).toContainText("استُلمت جزئيًا (92 من 140)");
  await expect(page.getByTestId("pinv-PUR-MAIN-000207")).toContainText("—");
});

test("receiving: starts at what is left, two units of one line, never above it; a lost answer pressed again sends the same request and keeps what is typed", async ({ page }) => {
  type Note = { requestId: string; lines: { unitId: string; qty: string }[]; deliveredBy?: string };
  const sent = await lost<Note>(page);
  await page.goto(at("receive"));
  const qty = page.getByLabel(`الكمية المستلمة ${SUGAR}`, { exact: false }), send = page.getByRole("button", { name: "استلم وأصدر الإذن" });
  await expect(qty).toHaveValue("8");
  await hydrated(send);
  await qty.fill("9");
  await expect(page.getByText("أكثر من الباقي", { exact: false }).first()).toContainText("ما زاد يُسجَّل بإذن إضافة يدوي");
  await send.click();
  await expect(page.getByText("صحّح السطور المعلّمة أولاً.")).toBeVisible();
  expect(sent).toHaveLength(0);
  await qty.fill("7");
  await page.getByRole("button", { name: "أضف كمية بوحدة أخرى" }).click();
  await qty.last().fill("20");
  await page.getByLabel(`وحدة ${SUGAR} 2`).selectOption({ label: "حبة" });
  await page.getByLabel("اسم المسلِّم (اختياري)").fill("السائق");
  await send.click();
  await expect.poll(() => sent.length).toBe(1);
  await expect(send).toBeEnabled();
  await expect(qty.last()).toHaveValue("20");
  // it may have been recorded: the form stands still until an answer comes, and says so
  await expect(page.getByText("لم يصل جواب الخادم", { exact: false })).toBeVisible();
  await expect(qty.last()).toBeDisabled();
  await expect(page.getByLabel("اسم المسلِّم (اختياري)")).toBeDisabled();
  await send.click();
  await expect.poll(() => sent.length).toBe(2);
  expect(sent[1]).toEqual(sent[0]);
  expect(sent[0].lines.map((l) => l.qty)).toEqual(["7", "20"]);
});

test("receiving: an answer that says only that the session is over does not settle a lost one: the form stands, what is said does not deny the earlier attempt, and the same request goes again", async ({ page }) => {
  // the first answer is lost; from then on the server refuses: nobody is signed in here (the proxy marks such an answer on the app's own pages)
  const sent: unknown[] = [];
  await page.route("**/design/receipts/**", async (route) => {
    const r = route.request();
    if (r.method() !== "POST") return route.continue();
    sent.push(JSON.parse(r.postData()!));
    if (sent.length === 1) return route.abort();
    const answer = await route.fetch();
    return route.fulfill({ response: answer, headers: { ...answer.headers(), "x-mz-closed": "1" } });
  });
  await page.goto(at("receive"));
  const qty = page.getByLabel(`الكمية المستلمة ${SUGAR}`, { exact: false }), send = page.getByRole("button", { name: "استلم وأصدر الإذن" });
  await hydrated(send);
  await qty.fill("7");
  await send.click();
  await expect(page.getByText("لم يصل جواب الخادم", { exact: false })).toBeVisible();
  await expect(send).toBeEnabled();
  await send.click();
  const dialog = page.getByRole("dialog", { name: "أُغلقت جلستك على هذا الجهاز" });
  await expect(dialog).toContainText("ربما سُجّلت");
  await expect(dialog).not.toContainText("لم يُحفظ شيء");
  await dialog.getByRole("button", { name: "ابقَ في الصفحة" }).click();
  await expect(page.getByText("لم يصل جواب الخادم", { exact: false })).toBeVisible();
  await expect(qty).toHaveValue("7");
  await expect(qty).toBeDisabled();
  await send.click();
  await expect.poll(() => sent.length).toBe(3);
  expect([sent[1], sent[2]]).toEqual([sent[0], sent[0]]);
});

for (const [code, words] of [["INSUFFICIENT_PERMISSION", "أن يعيد لك الصلاحية"], ["SUBSCRIPTION_READ_ONLY", "تجديد الاشتراك"]] as const) {
  test(`receiving: a lost answer, then ${code}: the sentence says whom to ask, and that the earlier attempt may be recorded`, async ({ page }) => {
    let presses = 0;
    await page.route("**/design/receipts/**", async (route) => {
      if (route.request().method() !== "POST") return route.continue();
      if (++presses === 1) return route.abort();
      const answer = await route.fetch();
      return route.fulfill({ response: answer, body: (await answer.text()).replace('"NOT_AUTHENTICATED"', `"${code}"`) });
    });
    await page.goto(at("receive"));
    const send = page.getByRole("button", { name: "استلم وأصدر الإذن" });
    await hydrated(send);
    await send.click();
    await expect(page.getByText("لم يصل جواب الخادم", { exact: false })).toBeVisible();
    await send.click();
    await expect(page.getByText(words, { exact: false })).toContainText("ربما سُجّل الإذن في محاولتك السابقة");
    await expect(page.getByText("لم يصل جواب الخادم", { exact: false })).toHaveCount(0);
    await expect(page.getByLabel(`الكمية المستلمة ${SUGAR}`, { exact: false })).toBeDisabled();
  });
}

test("receiving: an emptied date is said at the field and nothing is sent; no date is taken for today in silence", async ({ page }) => {
  const sent = await lost<{ noteDate?: string }>(page);
  await page.goto(at("receive"));
  const date = page.getByRole("textbox", { name: "تاريخ الاستلام" }), send = page.getByRole("button", { name: "استلم وأصدر الإذن" });
  await hydrated(send);
  await date.fill("");
  await send.click();
  await expect(date).toHaveAttribute("aria-invalid", "true");
  await expect(page.locator("#main")).toContainText(/التاريخ مطلوب|اكتب تاريخ الاستلام/);
  expect(sent).toHaveLength(0);
  await date.fill("27/12/2026");
  await send.click();
  await expect.poll(() => sent.length).toBe(1);
  expect(sent[0].noteDate).toBe("2026-12-27");
});

test("receiving: goods for two warehouses and none named: the person chooses first, and no quantity is filled in before; one with nothing left says so", async ({ page }) => {
  await page.goto(`${at("receive")}?warehouse=ask`);
  const nothing = page.getByTestId("receive-nothing"), send = page.getByRole("button", { name: "استلم وأصدر الإذن" });
  await expect(nothing).toContainText("اختر المخزن الذي تستلم فيه الآن");
  await expect(page.getByLabel(/^الكمية المستلمة/)).toHaveCount(0);
  await expect(send).toHaveCount(0);
  await page.goto(`${at("receive")}?warehouse=done`);
  await expect(nothing).toContainText("في المخزن الذي فتحته");
  await expect(page.getByRole("combobox", { name: "استلم في مخزن آخر" })).toHaveValue("");
  await expect(page.getByLabel(/^الكمية المستلمة/)).toHaveCount(0);
  await expect(send).toHaveCount(0);
});

test("receiving an item with batches asks for the batch and its date on each part", async ({ page }) => {
  await page.goto(`${at("receive")}?warehouse=back`);
  const send = page.getByRole("button", { name: "استلم وأصدر الإذن" });
  await hydrated(send);
  await expect(page.getByText("اكتب رقم التشغيلة وتاريخ انتهائها.")).toHaveCount(0);
  await send.click();
  await expect(page.getByText("اكتب رقم التشغيلة وتاريخ انتهائها.").first()).toBeVisible();
  await page.getByRole("button", { name: "أضف تشغيلة" }).click();
  await expect(page.getByLabel("رقم التشغيلة")).toHaveCount(2);
  await page.getByRole("button", { name: "احذف السطر 2" }).click();
  await expect(page.getByLabel("رقم التشغيلة")).toHaveCount(1);
});

test("the storekeeper's way: what is awaited, receiving and the note, and no figure of money in any of them", async ({ page }) => {
  for (const s of ["report", "receive", "later-note", "later-papers"]) {
    const res = await page.goto(`${at(s)}?as=store`);
    expect(await res!.text(), s).not.toMatch(/480,?000|168,?000|648,?000|60,?000|9,?500|4,?200/);
  }
  await page.goto(`${at("report")}?as=store`);
  await expect(page.getByRole("columnheader", { name: "القيمة" })).toHaveCount(0);
  await expect(page.getByRole("link", { name: "استلم", exact: true })).toHaveCount(2);
  await expect(page.getByRole("link", { name: /PUR-/ })).toHaveCount(0);
  await page.goto(at("report"));
  await expect(page.getByTestId("unreceived-total")).toContainText("648,000");
});

test("a note is cancelled with a reason, in a dialog; a cancelled one says why and offers nothing more", async ({ page }) => {
  await page.goto(`${at("later-note")}?reverse=1`);
  const dialog = page.getByRole("dialog", { name: "إلغاء إذن الاستلام GRN-MAIN-000097" });
  await expect(dialog).toContainText("لا يتغير حساب المورد");
  await expect(dialog.getByRole("button", { name: "ألغِ الإذن" })).toBeDisabled();
  await page.goto(`${at("later-note")}?note=third`);
  await expect(page.getByText("أُلغي هذا الإذن في", { exact: false })).toContainText("كُتبت التشغيلة خطأ");
  await expect(page.getByRole("button", { name: "ألغِ الإذن" })).toHaveCount(0);
});

test("on paper, a later receipt says its purchase and what is left, no price", async ({ page }) => {
  await page.goto(at("later-note"));
  await expect(page.locator("html")).toHaveClass(/mz-print-(report|doc)/);
  await page.emulateMedia({ media: "print" });
  const sheet = page.getByTestId("slip-paper");
  await expect(sheet).toContainText(/GRN.MAIN.000097/);
  await expect(sheet).toContainText(/PUR.MAIN.000211/);
  await expect(sheet).toContainText("الباقي");
  expect(await page.locator("body").innerText()).not.toMatch(MONEY);
  expect(pdfStats(await page.pdf({ preferCSSPageSize: true })).pages).toBe(1);
});
