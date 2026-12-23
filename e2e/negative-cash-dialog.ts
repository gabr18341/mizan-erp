// «الرصيد لا يكفي» (T008, cash_checked_post): a payment from a box or an account that does not hold it is asked about before it is recorded.
// The companies of the database specs start with empty boxes, so their payments meet it.
import { expect, type Locator, type Page } from "@playwright/test";

export const negativeCashDialog = (page: Page): Locator => page.getByRole("dialog", { name: "الرصيد لا يكفي" }).filter({ visible: true });

/** The question is shown, and answered «سجّل رغم ذلك». */
export async function recordAnyway(page: Page): Promise<void> {
  const dialog = negativeCashDialog(page);
  await expect(dialog).toBeVisible({ timeout: 20_000 });
  await dialog.getByRole("button", { name: "سجّل رغم ذلك" }).click();
  await expect(dialog).toHaveCount(0);
}
