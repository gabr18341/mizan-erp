import { describe, expect, it, vi } from "vitest";
import { walk } from "@/lib/__tests__/form-driver";
import type { ArAging } from "@/types/sales";

vi.mock("next-intl/server", () => ({ getTranslations: async () => (k: string, v?: { scope?: string; amount?: string }) => (v ? [k, v.scope, v.amount].filter(Boolean).join(" ") : k) }));
vi.mock("../actions", () => ({}));
import { DebtsList } from "../components/DebtsList";
import { RemindButton } from "../components/RemindButton";

const row = (customer_id: string, balance: number, overdue: number) => ({ customer_id, code: customer_id, name: customer_id, currency: "SDG", balance, overdue, not_due: 0, d0_30: 0, d31_60: 0, d61_90: 0, d90_plus: 0 });
const aging = (rows: ReturnType<typeof row>[], truncated = false) => ({ rows, truncated }) as unknown as ArAging;
async function list(branchPart: ArAging, whole?: ArAging | null, canLink = true) {
  const els = [...walk(await DebtsList({ companyId: "c", aging: branchPart, whole, phones: new Map(), canCollect: true, canLink, branch: "b" }))];
  const quoted = els.flatMap((e) => (Array.isArray(e.props.children) ? e.props.children : [])).filter((c) => typeof c === "string" && c.startsWith("wholeOwes "));
  return { totals: els.filter((e) => e.type === RemindButton).map((e) => [e.props.customerId, e.props.total, e.props.overdue]),
    texts: els.map((e) => e.props.children).filter((c) => typeof c === "string" && /^whole(Settled|Unknown)/.test(c)), quoted, collect: els.filter((e) => e.props.children === "collect").length };
}

describe("a reminder from one branch's debts says the whole account, never the branch's part", () => {
  it("the figure and the overdue part are the customer's in all branches", async () => {
    const r = await list(aging([row("a", 250, 250)]), aging([row("a", 900, 400)]));
    expect(r.totals).toEqual([["a", expect.stringContaining("900"), expect.stringContaining("400")]]);
  });
  it("paid at another branch: no reminder and nothing to collect", async () => {
    expect(await list(aging([row("a", 250, 250)]), aging([]))).toEqual({ totals: [], texts: ["wholeSettled scopeAll"], quoted: [], collect: 0 });
  });
  it("the whole account unknown (not read, or past the end of a cut list): no reminder", async () => {
    expect((await list(aging([row("a", 250, 0)]), null)).texts).toEqual(["wholeUnknown scopeAll"]);
    expect((await list(aging([row("a", 250, 0)]), aging([], true))).texts).toEqual(["wholeUnknown scopeAll"]);
  });
  it("no branch chosen: the list's own figures", async () => {
    expect((await list(aging([row("a", 250, 0)]))).totals).toEqual([["a", expect.stringContaining("250"), ""]]);
  });
  it("the whole figure is on the row before the message is sent, and a member of some branches reads «his branches», not all", async () => {
    const [part, whole] = [aging([row("a", 250, 250)]), aging([row("a", 900, 400)])];
    expect((await list(part, whole)).quoted).toEqual([expect.stringMatching(/^wholeOwes scopeAll .*900/)]);
    expect((await list(part, whole, false)).quoted).toEqual([expect.stringMatching(/^wholeOwes scopeMine .*900/)]);
    expect((await list(part, aging([]), false)).texts).toEqual(["wholeSettled scopeMine"]);
    expect((await list(part)).quoted).toEqual([]);
  });
});
