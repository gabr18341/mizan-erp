import { createTranslator } from "next-intl";
import { describe, expect, it } from "vitest";
import ar from "@/i18n/ar.json";
import en from "@/i18n/en.json";

const tr = (ns: string) => createTranslator({ locale: "ar", messages: ar as never, namespace: ns } as never) as unknown as (k: string, v?: Record<string, number | string>) => string;

describe("Arabic number agreement in every count message", () => {
  it("import success: صنف واحد / صنفان / أصناف / صنفاً", () => {
    const t = tr("inventory.import");
    expect(t("done", { items: 1 })).toContain("صنف واحد");
    expect(t("done", { items: 2 })).toContain("صنفان");
    expect(t("done", { items: 3 })).toContain("3 أصناف");
    expect(t("done", { items: 11 })).toContain("11 صنفاً");
    expect(t("done", { items: 100 })).toContain("100 صنف");
  });
  it("import details never print a bare zero count", () => {
    const t = tr("inventory.import");
    const text = t("doneDetail", { categories: 0, units: 1, barcodes: 0, prices: 3 });
    expect(text).not.toMatch(/(^|\s)0\s/);
    expect(text).toContain("وحدة جديدة واحدة");
    expect(text).toContain("3 أسعار");
  });
  it("the clean-file line agrees too", () => {
    const t = tr("inventory.import");
    expect(t("clean", { rows: 2, items: 2 })).toContain("صفان");
    expect(t("clean", { rows: 38, items: 38 })).toContain("38 صنفاً");
  });
  it("bulk confirmation and bulk success: سعر واحد / سعران / أسعار / سعراً", () => {
    const t = tr("inventory.priceLists");
    const base = { list: "قطاعي", scope: "كل الأصناف", percent: "10" };
    expect(t("bulkConfirm", { ...base, count: 1 })).toContain("سعر واحد");
    expect(t("bulkConfirm", { ...base, count: 2 })).toContain("سعران");
    expect(t("bulkConfirm", { ...base, count: 5 })).toContain("5 أسعار");
    expect(t("bulkConfirm", { ...base, count: 38 })).toContain("38 سعراً");
    expect(t("bulkDone", { count: 1 })).toContain("سعر واحد");
    expect(t("bulkDone", { count: 3 })).toContain("3 أسعار");
  });
  it("reversal copy does not promise an opposite percentage restores the prices", () => {
    expect(ar.inventory.priceLists.bulkConfirm).not.toContain("تحديث عكسي");
    expect(ar.inventory.priceLists.bulkConfirm).toContain("لا يمكن التراجع عنه تلقائياً");
    expect(en.inventory.priceLists.bulkConfirm).not.toMatch(/opposite update/i);
  });
});

describe("messages the round added exist in both languages", () => {
  const keys = [
    "inventory.lookup.noneHint", "inventory.import.choose", "inventory.import.chosen", "inventory.import.loading",
    "inventory.import.problem.tooLarge", "inventory.priceLists.bulkUncertain", "inventory.priceLists.bulkReviewLink", "inventory.priceLists.bulkRefused",
    "inventory.item.readOnly", "inventory.item.pricesNeedItems", "inventory.item.factorPending", "inventory.item.factorSuggest", "inventory.item.factorApply",
    "inventory.item.baseSwitchNote", "inventory.item.sdgInactive", "inventory.labels.title", "inventory.labels.print", "inventory.labels.layout",
    "inventory.labels.priceList", "inventory.labels.add", "inventory.labels.qty", "inventory.labels.empty", "inventory.labels.skip", "inventory.items.labels",
  ];
  it.each([["ar", ar], ["en", en]])("%s", (_n, m) => {
    const get = (k: string) => k.split(".").reduce<unknown>((o, x) => (o as Record<string, unknown> | undefined)?.[x], m);
    expect(keys.filter((k) => typeof get(k) !== "string")).toEqual([]);
  });
});

describe("labels: a failed re-pricing says what the labels are still priced from (m3-8)", () => {
  it.each([["ar", "تعذّر تحديث الأسعار", "بقيت الأسعار من قائمة «قطاعي» لفرع «الفرع الرئيسي»"], ["en", "could not", "«قطاعي»"]] as const)("%s", (locale, a, b) => {
    const t = createTranslator({ locale, messages: (locale === "ar" ? ar : en) as never, namespace: "inventory.labels" } as never) as unknown as (k: string, v?: Record<string, string>) => string;
    const text = t("repriceFailed", { reason: "x", list: "قطاعي", branch: "الفرع الرئيسي" });
    expect(text.toLowerCase()).toContain(a.toLowerCase());
    expect(text).toContain(b);
    expect(t("repriceFailedList", { reason: "x", list: "قطاعي" })).toContain("«قطاعي»");
  });
});
