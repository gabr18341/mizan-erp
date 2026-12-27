import { expect, test } from "@playwright/test";
import type { Page } from "@playwright/test";
import { hydrated } from "./hydration";

// T014-1 follow-up C-5: on the real count sheet a line the server has taken is not sent a second time by «احفظ العدّ» (a second send moves the moment of its
// count: what was sold between the two would show as a surplus). The server's answer is written here and held back, as on a slow line. The sample has a line
// typed and not saved (tea, 7.250): the sheet save carries that one alone.
const SAVE = "احفظ العدّ";
type Sent = { requestId: string; lines: { itemId: string; countedQty: string }[] };

async function heldSaves(page: Page, delay: number): Promise<Sent[]> {
  const sent: Sent[] = [];
  await page.route("**/design/**", async (route) => {
    if (route.request().method() !== "POST") return route.continue();
    sent.push((JSON.parse(route.request().postData() ?? "[]") as Sent[])[0]);
    await new Promise((r) => setTimeout(r, delay));
    const answer = { ok: true, data: {}, warnings: [] };
    await route.fulfill({ status: 200, headers: { "content-type": "text/x-component" }, body: `0:{"a":"$@1","f":"","b":"x"}\n1:${JSON.stringify(answer)}\n` }).catch(() => undefined);
  });
  return sent;
}

for (const delay of [1500, 4000]) for (const enter of [false, true]) {
  test(`count: ${enter ? "Enter, then «save»" : "«save» straight from the field"}, answers after ${delay / 1000} s: one request carries the line`, async ({ page }) => {
    await page.goto("/design/inventory/stock/count-sheet");
    const flour = page.getByLabel(/^المعدود — دقيق 25 كيلو/);
    await hydrated(flour);
    const sent = await heldSaves(page, delay);
    await flour.fill("12");
    if (enter) await flour.press("Enter");
    await page.getByRole("button", { name: SAVE }).click();
    await expect(page.getByText("حُفظ سطران.")).toBeVisible({ timeout: 2 * delay + 10_000 });
    await expect(page.getByRole("button", { name: SAVE })).toBeDisabled();
    await page.waitForTimeout(delay + 500); // nothing follows
    expect(sent.map((s) => s.lines.map((l) => l.countedQty))).toEqual([["12"], ["7.250"]]);
    expect(sent[0]!.requestId).not.toBe(sent[1]!.requestId);
    await expect(flour).toHaveValue("12");
  });
}

// A recorded count cannot be cleared (the server refuses an empty quantity): the sheet shows the number again, so what goes to the review is what is on the screen.
const KEPT = "لا يُمسح عدّ مسجَّل. اكتب الرقم الصحيح، ولو صفراً.";
type Answer = "ok" | "lost" | "refused";
/** Answers the calls of the page as a server would, in the order given («ok» after that), and keeps what it took. */
async function server(page: Page, plan: Answer[]) {
  const held = new Map<string, string>();
  const calls: Sent[] = [];
  let submits = 0;
  await page.route("**/design/**", async (route) => {
    if (route.request().method() !== "POST") return route.continue();
    const body = (JSON.parse(route.request().postData() ?? "[]") as Partial<Sent>[])[0]!;
    let answer: unknown = { ok: true, data: {}, warnings: [] };
    if (!body.lines) submits++;
    else {
      calls.push(body as Sent);
      const how = plan.shift() ?? "ok";
      if (how === "lost") return route.abort();
      if (how === "refused") answer = { ok: false, code: "VALIDATION_FAILED", detail: { errors: [{ line: 1, field: "counted_qty", code: "invalid" }] } };
      else for (const l of body.lines) held.set(l.itemId, l.countedQty);
    }
    await route.fulfill({ status: 200, headers: { "content-type": "text/x-component" }, body: `0:{"a":"$@1","f":"","b":"x"}\n1:${JSON.stringify(answer)}\n` }).catch(() => undefined);
  });
  return { held, calls, submits: () => submits };
}
const SUBMIT = "أرسل للمراجعة";
async function review(page: Page) {
  await page.getByRole("button", { name: SUBMIT }).click();
  await page.getByRole("dialog").getByRole("button", { name: SUBMIT }).click();
}

test("count: a saved number cleared, then sent for review: it is shown again and said, nothing is sent for the blank", async ({ page }) => {
  await page.goto("/design/inventory/stock/count-sheet");
  const flour = page.getByLabel(/^المعدود — دقيق 25 كيلو/);
  await hydrated(flour);
  const s = await server(page, []);
  await flour.fill("12"); await flour.press("Enter");
  await expect(page.getByText("حُفظ", { exact: true })).toBeVisible();
  await flour.fill("");
  await page.waitForTimeout(300);
  await expect(flour).toHaveValue(""); // never rewritten under his fingers
  await page.getByRole("button", { name: SUBMIT }).click();
  await expect(flour).toHaveValue("12");
  await expect(page.getByText(KEPT)).toBeVisible();
  await expect(page.getByRole("dialog").getByText(/لا يُمسح عدّ مسجَّل، فبقي.*دقيق 25 كيلو/)).toBeVisible();
  await page.getByRole("dialog").getByRole("button", { name: SUBMIT }).click();
  await expect.poll(s.submits).toBe(1);
  expect(s.calls.map((c) => c.lines.map((l) => l.countedQty))).toEqual([["12"], ["7.250"]]);
  expect([...s.held.values()]).toEqual([await flour.inputValue(), "7.250"]);
});

test("count: a lost call of two lines, one of them cleared: after it goes again the sheet shows what was taken, then the review", async ({ page }) => {
  await page.goto("/design/inventory/stock/count-sheet");
  const flour = page.getByLabel(/^المعدود — دقيق 25 كيلو/);
  await hydrated(flour);
  // the line refused alone (by Enter, then as its field is left), then lost together with the line of the sample (tea)
  const s = await server(page, ["refused", "refused", "lost"]);
  await flour.fill("12"); await flour.press("Enter");
  await expect.poll(() => s.calls.length).toBe(1);
  const save = page.getByRole("button", { name: SAVE });
  await expect(page.getByText("يُحفظ…")).toHaveCount(0);
  await save.click();
  await expect.poll(() => s.calls.length).toBe(3);
  expect(s.calls[2]!.lines).toHaveLength(2);
  await expect(save).toBeEnabled();
  await flour.fill("");
  await save.click();
  await expect(flour).not.toHaveValue("", { timeout: 10_000 });
  await expect(page.getByText(KEPT)).toBeVisible();
  await expect(save).toBeDisabled();
  await review(page);
  await expect.poll(s.submits).toBe(1);
  const tea = page.getByLabel(/^المعدود — شاي سائب/);
  expect([...s.held.values()].sort()).toEqual([await flour.inputValue(), await tea.inputValue()].sort());
});

test("count: a field cleared to type in it, while a save of the sheet ends, is not filled under his fingers; left blank, it shows its number", async ({ page }) => {
  await page.setViewportSize({ width: 390, height: 844 });
  await page.goto("/design/inventory/stock/count-sheet");
  const flour = page.getByLabel(/^المعدود — دقيق 25 كيلو/);
  await hydrated(flour);
  const sent = await heldSaves(page, 1500);
  await flour.fill("12"); await flour.press("Enter");
  await expect(page.getByText("حُفظ", { exact: true })).toBeVisible({ timeout: 8_000 });
  await page.getByRole("button", { name: SAVE }).click(); // the tea of the sample
  await flour.fill("");
  await expect(page.getByText(/^حُفظ سطران/)).toBeVisible({ timeout: 8_000 });
  await expect(flour).toHaveValue("");
  await flour.blur();
  await expect(flour).toHaveValue("12");
  await expect(page.getByText(KEPT)).toBeVisible();
  expect(sent.map((s) => s.lines.map((l) => l.countedQty))).toEqual([["12"], ["7.250"]]);
});
