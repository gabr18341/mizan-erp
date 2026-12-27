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
type Answer = "ok" | "slow" | "lost" | "taken, answer lost" | "refused";
/** Answers the calls of the page as a server would, in the order given («ok» after that), and keeps what it took. */
async function server(page: Page, plan: Answer[], delay = 0) {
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
      if (how === "slow") await new Promise((r) => setTimeout(r, delay));
      if (how === "refused") answer = { ok: false, code: "VALIDATION_FAILED", detail: { errors: [{ line: 1, field: "counted_qty", code: "invalid" }] } };
      else for (const l of body.lines) held.set(l.itemId, l.countedQty);
      if (how === "taken, answer lost") return route.abort();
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

// The confirmation is for what the dialog showed: a cleared number that comes back while the review waits for the saves is never sent with it.
const PATHS: Record<string, { plan: Answer[]; run: (page: Page, s: Awaited<ReturnType<typeof server>>) => Promise<void> }> = {
  "a lost number, cleared": { plan: ["ok", "lost", "slow"], run: async (page, s) => {
    await page.getByRole("button", { name: SAVE }).click(); // the tea of the sample
    await expect(page.getByRole("button", { name: SAVE })).toBeDisabled();
    await flourOf(page).fill("12"); await flourOf(page).press("Enter");
    await expect.poll(() => s.calls.length).toBe(2);
  } },
  "a number taken whose answer was lost, cleared": { plan: ["ok", "taken, answer lost", "slow"], run: async (page, s) => PATHS["a lost number, cleared"]!.run(page, s) },
  "a lost call of two lines, one cleared": { plan: ["refused", "refused", "lost", "slow"], run: async (page, s) => {
    await flourOf(page).fill("12"); await flourOf(page).press("Enter");
    await expect.poll(() => s.calls.length).toBe(1);
    await expect(page.getByText("يُحفظ…")).toHaveCount(0);
    await page.getByRole("button", { name: SAVE }).click();
    await expect.poll(() => s.calls.length).toBe(3);
  } },
  "a recorded number cleared while another line is slow": { plan: ["ok", "slow"], run: async (page, s) => {
    await flourOf(page).fill("12"); await flourOf(page).press("Enter");
    await expect(page.getByText("حُفظ", { exact: true })).toBeVisible();
    await page.getByLabel(/^المعدود — شاي سائب/).press("Enter");
    await expect.poll(() => s.calls.length).toBe(2);
  } },
};
const flourOf = (page: Page) => page.getByLabel(/^المعدود — دقيق 25 كيلو/);
for (const delay of [1200, 3000]) for (const [name, path] of Object.entries(PATHS)) {
  test(`count: ${name}, sent for review before the answer (${delay / 1000} s): nothing goes until what is shown is confirmed`, async ({ page }) => {
    await page.goto("/design/inventory/stock/count-sheet");
    const flour = flourOf(page);
    await hydrated(flour);
    const s = await server(page, [...path.plan], delay);
    await path.run(page, s);
    const sheetSubmit = page.getByRole("button", { name: SUBMIT });
    await expect(sheetSubmit).toBeEnabled();
    await flour.fill(""); await flour.blur();
    await sheetSubmit.click();
    const dialog = page.getByRole("dialog");
    const confirm = dialog.getByRole("button", { name: SUBMIT });
    await expect(confirm).toBeVisible();
    await confirm.click({ force: true }); // before the answer
    await page.waitForTimeout(delay + 1_000);
    expect(s.submits()).toBe(0);
    await expect(flour).toHaveValue("12");
    await expect(dialog.getByText(/دقيق 25 كيلو/).first()).toBeVisible();
    await expect(dialog.getByText("عُدّت 5 أسطر من 6")).toBeVisible();
    await confirm.click();
    await expect.poll(s.submits).toBe(1);
    const tea = page.getByLabel(/^المعدود — شاي سائب/);
    expect([...s.held.values()].sort()).toEqual([await flour.inputValue(), await tea.inputValue()].sort());
  });
}

for (const [width, height] of [[1280, 900], [390, 844]] as const) test(`count: one press of «send for review» from a cleared field is enough at ${width} px, and the cancel is never under it`, async ({ page }) => {
  await page.setViewportSize({ width, height });
  await page.goto("/design/inventory/stock/count-sheet");
  const flour = flourOf(page);
  await hydrated(flour);
  await server(page, []);
  await page.getByRole("button", { name: SAVE }).click();
  await expect(page.getByRole("button", { name: SAVE })).toBeDisabled();
  await flour.fill("12"); await flour.press("Enter");
  await expect(page.getByText("حُفظ", { exact: true }).first()).toBeVisible();
  await flour.fill("");
  const box = (await page.getByRole("button", { name: SUBMIT }).boundingBox())!;
  const at = [box.x + box.width / 2, box.y + box.height / 2] as const;
  await page.mouse.move(...at); await page.mouse.down();
  await page.waitForTimeout(250); // a real press is not instant
  expect(await page.evaluate(([x, y]) => document.elementFromPoint(x!, y!)?.textContent, [...at])).toBe(SUBMIT);
  await page.mouse.up();
  await expect(page.getByRole("dialog").getByRole("button", { name: SUBMIT })).toBeEnabled();
  await expect(flour).toHaveValue("12");
  await page.getByRole("dialog").getByRole("button", { name: "عُد", exact: true }).last().click();
  const cancel = (await page.getByRole("button", { name: "ألغِ الجرد" }).boundingBox())!;
  expect(at[0] > cancel.x && at[0] < cancel.x + cancel.width && at[1] > cancel.y && at[1] < cancel.y + cancel.height).toBe(false);
});

test("count: who enters a cleared field at the very moment its number comes back finds it there: it never changes under his digits", async ({ page }) => {
  await page.goto("/design/inventory/stock/count-sheet");
  const flour = flourOf(page);
  await hydrated(flour);
  const s = await server(page, ["ok", "slow"], 1200);
  await flour.fill("50"); await flour.press("Enter");
  await expect(page.getByText("حُفظ", { exact: true })).toBeVisible();
  await page.getByLabel(/^المعدود — شاي سائب/).press("Enter");
  await expect.poll(() => s.calls.length).toBe(2);
  await flour.fill(""); await flour.blur();
  // the sheet looks at who holds the focus before it shows the number: he comes in right after that look, before the next frame
  await flour.evaluate((el) => {
    const w = window as unknown as { seen?: string; now?: string };
    const real = Node.prototype.contains;
    Node.prototype.contains = function (this: Node, other: Node | null) {
      if (this !== el && this instanceof HTMLDivElement && real.call(this, el) && this.querySelectorAll("input").length === 1 && w.seen === undefined) {
        w.seen = "";
        queueMicrotask(() => { (el as HTMLInputElement).focus(); w.seen = (el as HTMLInputElement).value; setTimeout(() => { w.now = (el as HTMLInputElement).value; }, 500); });
      }
      return real.call(this, other);
    };
  });
  await page.waitForFunction(() => (window as unknown as { now?: string }).now !== undefined);
  const { seen, now } = await page.evaluate(() => { const w = window as unknown as { seen: string; now: string }; return { seen: w.seen, now: w.now }; });
  expect(now).toBe(seen);
});
