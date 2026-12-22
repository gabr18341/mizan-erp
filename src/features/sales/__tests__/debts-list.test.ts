import { describe, expect, it, vi } from "vitest";
import { walk } from "@/lib/__tests__/form-driver";
import type { ArAging } from "@/types/sales";

vi.mock("next-intl/server", () => ({ getTranslations: async () => (k: string) => k }));
vi.mock("../actions", () => ({}));
import { DebtsList } from "../components/DebtsList";
import { RemindButton } from "../components/RemindButton";

const row = (customer_id: string, balance: number, overdue: number) => ({ customer_id, code: customer_id, name: customer_id, currency: "SDG", balance, overdue, not_due: 0, d0_30: 0, d31_60: 0, d61_90: 0, d90_plus: 0 });
const aging = (rows: ReturnType<typeof row>[], truncated = false) => ({ rows, truncated }) as unknown as ArAging;
async function list(branchPart: ArAging, whole?: ArAging | null) {
  const els = [...walk(await DebtsList({ companyId: "c", aging: branchPart, whole, phones: new Map(), canCollect: true, branch: "b" }))];
  return { totals: els.filter((e) => e.type === RemindButton).map((e) => [e.props.customerId, e.props.total, e.props.overdue]),
    texts: els.map((e) => e.props.children).filter((c) => c === "wholeSettled" || c === "wholeUnknown"), collect: els.filter((e) => e.props.children === "collect").length };
}

describe("a reminder from one branch's debts says the whole account, never the branch's part", () => {
  it("the figure and the overdue part are the customer's in all branches", async () => {
    const r = await list(aging([row("a", 250, 250)]), aging([row("a", 900, 400)]));
    expect(r.totals).toEqual([["a", expect.stringContaining("900"), expect.stringContaining("400")]]);
  });
  it("paid at another branch: no reminder and nothing to collect", async () => {
    expect(await list(aging([row("a", 250, 250)]), aging([]))).toEqual({ totals: [], texts: ["wholeSettled"], collect: 0 });
  });
  it("the whole account unknown (not read, or past the end of a cut list): no reminder", async () => {
    expect((await list(aging([row("a", 250, 0)]), null)).texts).toEqual(["wholeUnknown"]);
    expect((await list(aging([row("a", 250, 0)]), aging([], true))).texts).toEqual(["wholeUnknown"]);
  });
  it("no branch chosen: the list's own figures", async () => {
    expect((await list(aging([row("a", 250, 0)]))).totals).toEqual([["a", expect.stringContaining("250"), ""]]);
  });
});
