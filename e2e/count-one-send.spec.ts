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
