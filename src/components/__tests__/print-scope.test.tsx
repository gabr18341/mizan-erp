import type { ReactElement } from "react";
import { renderToStaticMarkup as html } from "react-dom/server";
import { createTranslator } from "next-intl";
import { beforeEach, describe, expect, it, vi } from "vitest";
import ar from "@/i18n/ar.json";

const at = vi.hoisted(() => ({ locale: "ar" }));
vi.mock("next-intl/server", () => ({
  getLocale: async () => at.locale,
  getTranslations: async (ns?: string) => createTranslator({ locale: "ar", messages: ar, namespace: ns as never }),
}));
import { amountWords } from "../print-letterhead";
import { reportScope } from "../print-scope";

// What a printed report says it covers. A paper is read without the screen beside it: it names its branch, or that it covers them all.
type Branch = { id: string; nameAr: string; nameEn: string | null };
const MAIN: Branch = { id: "b1", nameAr: "الرئيسي", nameEn: "Main" };
const KH: Branch = { id: "b2", nameAr: "الخرطوم", nameEn: null };
const text = (terms: Awaited<ReturnType<typeof reportScope>>) => terms.map((x) => html(<>{x.term}: {x.value}</> as ReactElement).replace(/<[^>]*>/g, ""));
beforeEach(() => { at.locale = "ar"; });

describe("reportScope", () => {
  it("always names the branch: the chosen ones, the whole company, all of a member's own, or his only one", async () => {
    const first = async (shell: { allBranches: boolean; branches: Branch[] }, branchIds?: string[]) => text(await reportScope({ shell, branchIds }))[0];
    const all = { allBranches: true, branches: [MAIN, KH] };
    expect(await first(all, ["b2"])).toBe("الفرع: الخرطوم");
    expect(await first(all, ["b1", "b2"])).toBe("الفرع: الرئيسي، الخرطوم");
    expect(await first(all)).toBe("الفرع: كل الفروع (الشركة كلها)");
    expect(await first({ ...all, allBranches: false })).toBe("الفرع: كل فروع المستخدم، لا الشركة كلها");
    expect(await first({ allBranches: false, branches: [KH] })).toBe("الفرع: الخرطوم");
    expect(await first(all, ["another"]), "a branch he does not see is never «all branches»").toBe("الفرع: another");
    at.locale = "en";
    expect(await first(all, ["b1", "b2"])).toBe("الفرع: Main, الخرطوم");
  });
  it("gives the days as day/month/year, the page's own terms, and says when lines are missing", async () => {
    const shell = { allBranches: true, branches: [MAIN] };
    const t = text(await reportScope({ shell, from: "2026-12-01", to: "2026-12-21", extra: [{ term: "المستوى", value: "3" }], part: true }));
    expect(t.slice(1, 5)).toEqual(["من: 01/12/2026", "إلى: 21/12/2026", "المستوى: 3", "تنبيه: ليست كل سطور التقرير على هذه الورقة"]);
    expect(t[5]).toMatch(/^تاريخ الطباعة: \d\d\/\d\d\/\d{4} \d\d:\d\d$/);
    expect(text(await reportScope({ shell, asOf: "2026-12-21" }))[1]).toBe("كما في: 21/12/2026");
  });
});

describe("amountWords", () => {
  it("is in the page's language, in both for a page in both, and nothing when it cannot be written", async () => {
    expect(await amountWords(5, "SDG")).toEqual([{ label: "المبلغ كتابةً:", value: "فقط خمسة جنيهات سودانية لا غير" }]);
    expect((await amountWords(5, "SDG", { both: true })).map((w) => w.value)).toEqual(["فقط خمسة جنيهات سودانية لا غير", "Five Sudanese pounds only"]);
    at.locale = "en";
    expect((await amountWords(5, "USD")).map((w) => w.value)).toEqual(["Five US dollars only"]);
    expect(await amountWords("x", "SDG")).toEqual([]);
  });
});
