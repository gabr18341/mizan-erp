// «المبلغ أكبر مما علينا للمورد» (T014-3): a payment above what the supplier is owed is asked about before it is recorded.
import type { Locator, Page } from "@playwright/test";

export const surplusDialog = (page: Page): Locator => page.getByRole("dialog", { name: "المبلغ أكبر مما علينا للمورد" }).filter({ visible: true });
