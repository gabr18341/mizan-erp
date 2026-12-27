import { expect, test } from "@playwright/test";
import { clickHydrated } from "./hydration";
import { negativeCashDialog } from "./negative-cash-dialog";
import { expectNotice } from "./notice";

// «ألغِ الفاتورة» (T014-4) on sample data (/design/invoice-cancel): what each state shows, and the question below zero with the answers cash_checked_post gives.
const at = (state: string) => `/design/invoice-cancel?state=${state}`;
const below = { ok: false, code: "VALIDATION_FAILED", detail: { errors: [{ field: "cash_account_id", code: "balance_negative", cash_account_id: "11111111-1111-4111-8111-111111111111", name: "الخزينة الرئيسية", kind: "cash", currency: "SDG", balance_before: 120000, amount: 500000, balance_after: -380000 }] } };

for (const width of [1280, 390]) {
  test(`the dialog, a refusal in it, the question over it (${width}px)`, async ({ page }) => {
    await page.setViewportSize({ width, height: 844 });
    const answers: object[] = [{ ok: false, code: "IN_USE", detail: { reason: "has_returns" } }, below, below, { ok: true, data: { status: "cancelled" }, warnings: [] }];
    const sent: Record<string, unknown>[] = [];
    await page.route("**/design/invoice-cancel**", async (route) => {
      if (route.request().method() !== "POST") return route.continue();
      sent.push((JSON.parse(route.request().postData() ?? "[]") as Record<string, unknown>[])[0]!);
      return route.fulfill({ status: 200, headers: { "content-type": "text/x-component" }, body: `0:{"a":"$@1","f":"","b":"x"}\n1:${JSON.stringify(answers[sent.length - 1])}\n` });
    });
    await page.goto(at("office"));
    const button = page.locator("#main").getByRole("button", { name: "ألغِ الفاتورة", exact: true });
    expect((await button.boundingBox())!.height, "a finger's height").toBeGreaterThanOrEqual(44);
    await clickHydrated(button);
    const dialog = page.getByRole("dialog", { name: /^إلغاء الفاتورة/ }).filter({ visible: true });
    const go = dialog.getByRole("button", { name: "ألغِ الفاتورة", exact: true });
    await expect(go).toBeDisabled();
    await expect(dialog.getByRole("button", { name: "تراجع" }).last()).toBeVisible();
    await dialog.getByLabel("سبب الإلغاء").fill("  سُجّلت مرتين ");
    await go.click();
    await expect(dialog.getByText("على هذه الفاتورة مرتجع أو إلغاء للباقي، فلا تُلغى كلها. سجّل مرتجعاً بما بقي منها.")).toBeVisible();
    expect(sent[0]).toMatchObject({ reason: "سُجّلت مرتين" });
    expect(await page.evaluate(() => document.documentElement.scrollWidth - window.innerWidth), "no sideways scroll").toBeLessThanOrEqual(0);

    await go.click();
    await expect(negativeCashDialog(page)).toContainText("-380,000");
    await page.keyboard.press("Escape");
    await expect(negativeCashDialog(page)).toHaveCount(0);
    await expect(dialog.getByText("لم تُلغَ الفاتورة: رصيد الخزينة أو البنك لا يكفي لرد المبلغ.")).toBeVisible();
    await go.click();
    await negativeCashDialog(page).getByRole("button", { name: "سجّل رغم ذلك" }).click();
    await expect(dialog).toHaveCount(0);
    await expectNotice(page, "success", "أُلغيت الفاتورة.");
    expect(sent[3]).toMatchObject({ reason: "سُجّلت مرتين", cashConfirm: [{ balanceAfter: -380000 }] });
  });
}

test("what the page knows already is said, with nothing to write or send", async ({ page }) => {
  for (const [state, text] of [["delivered", "فاعكس أذون التسليم"], ["settled", "يلغيه المالك أو المحاسب."], ["returned", "سجّل مرتجعاً بما بقي منها."]]) {
    await page.goto(at(state));
    await clickHydrated(page.locator("#main").getByRole("button", { name: "ألغِ الفاتورة", exact: true }));
    const dialog = page.getByRole("dialog", { name: /^إلغاء الفاتورة/ }).filter({ visible: true });
    await expect(dialog.getByTestId("invoice-cancel-block")).toContainText(text);
    await expect(dialog.getByRole("textbox")).toHaveCount(0);
    await expect(dialog.getByRole("button", { name: "ألغِ الفاتورة", exact: true })).toBeDisabled();
  }
});

test("a count after the sale warns and stops nothing; a till's sale and a cancelled one have no button", async ({ page }) => {
  await page.goto(at("counted"));
  await clickHydrated(page.locator("#main").getByRole("button", { name: "ألغِ الفاتورة", exact: true }));
  const dialog = page.getByRole("dialog", { name: /^إلغاء الفاتورة/ }).filter({ visible: true });
  await expect(dialog.getByTestId("invoice-counted-after")).toBeVisible();
  await expect(dialog.getByRole("link", { name: "CNT-MAIN-000009" })).toHaveAttribute("href", /\/inventory\/counts\//);
  await dialog.getByLabel("سبب الإلغاء").fill("خطأ");
  await expect(dialog.getByRole("button", { name: "ألغِ الفاتورة", exact: true })).toBeEnabled();
  for (const [state, id] of [["till", "invoice-till"], ["cancelled", "invoice-cancelled"]]) {
    await page.goto(at(state));
    await expect(page.getByTestId(id)).toBeVisible();
    await expect(page.locator("#main").getByRole("button", { name: "ألغِ الفاتورة", exact: true })).toHaveCount(0);
  }
  await expect(page.getByTestId("invoice-cancelled")).toHaveText("أُلغيت هذه الفاتورة: سُجّلت مرتين");
  await expect(page.locator("#main").getByText(/^ألغاها المالك في 27\/12\/2026 14:05$/)).toBeVisible();
});

test("a server that never answers: after a minute the dialog says so and can be closed; the number is in one piece in the title", async ({ page }) => {
  await page.setViewportSize({ width: 390, height: 844 });
  await page.clock.install();
  await page.route("**/design/invoice-cancel**", (route) => (route.request().method() === "POST" ? undefined : route.continue())); // held for ever
  await page.goto(at("office"));
  await clickHydrated(page.locator("#main").getByRole("button", { name: "ألغِ الفاتورة", exact: true }));
  const dialog = page.getByRole("dialog", { name: /^إلغاء الفاتورة/ }).filter({ visible: true });
  // the number's own boxes: one line
  expect(await dialog.getByRole("heading").evaluate((h) => {
    const text = h.firstChild!, from = text.textContent!.indexOf("INV"), range = document.createRange();
    range.setStart(text, from);
    range.setEnd(text, from + "INV-MAIN-000151".length);
    return new Set([...range.getClientRects()].map((r) => Math.round(r.top))).size;
  })).toBe(1);
  await dialog.getByLabel("سبب الإلغاء").fill("خطأ");
  await dialog.getByRole("button", { name: "ألغِ الفاتورة", exact: true }).click();
  const back = dialog.getByRole("button", { name: "تراجع" }).last();
  await expect(back).toBeDisabled();
  await page.clock.fastForward(61_000);
  await expect(dialog.getByText("لم يصل رد بعد.", { exact: false })).toBeVisible();
  await back.click();
  await expect(dialog).toHaveCount(0);
});
