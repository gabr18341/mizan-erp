import { readFileSync } from "node:fs";
import { expect, it } from "vitest";
import ar from "@/i18n/ar.json";
import en from "@/i18n/en.json";
import { andThen } from "../and-then";

it("«saved» and «it is in another branch» are two sentences, in both languages, whatever the first ends with", () => {
  const more = (m: typeof ar) => m.branchScope.elsewhere.replace("{branch}", "X");
  expect(andThen(ar.accounting.cash.saved, more(ar))).toBe("حُفظت الخزينة. الفرع: X، وهذه القائمة لا تشمله.");
  for (const m of [ar, en as typeof ar]) {
    for (const said of [m.accounting.cash.saved, m.accounting.vouchers.posted, m.expense.saved, m.inventory.warehouses.saved, m.errors.recorded.before, m.errors.recorded.again]) {
      expect(andThen(said, more(m))).toMatch(/[^.!?؟…][.!?؟…] (الفرع|Branch): X/);
    }
  }
});

it("every screen that says it joins it this way", () => {
  for (const f of ["accounting/components/CashAccountsManager", "accounting/components/VouchersManager", "accounting/components/ExpenseForm", "platform/components/WarehousesManager"]) {
    const src = readFileSync(new URL(`../../../features/${f}.tsx`, import.meta.url), "utf8");
    expect(src.match(/tb\("elsewhere"/g)?.length, f).toBe(src.match(/andThen\([\w.]+, tb\("elsewhere"/g)?.length);
  }
});
