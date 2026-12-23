import { readdirSync, readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";
import { ENTRY_KINDS, entryCover } from "../journal-branches";

const [A, B, X] = ["a", "b", "c"];
const member = (...ids: string[]) => ({ allBranches: false, branches: ids.map((id) => ({ id })) });
const whole = { allBranches: true, branches: [{ id: A }, { id: B }, { id: X }] };
const plain = [{ counterpartyBranchId: null }, {}];

describe("does a member hold the whole entry", () => {
  it.each([...ENTRY_KINDS.many])("%s: only a member of every branch is told it is whole", (sourceType) => {
    expect(entryCover({ sourceType, lines: plain }, member(A))).toBe("maybe");
    expect(entryCover({ sourceType, lines: plain }, member(A, B))).toBe("maybe");
    expect(entryCover({ sourceType, lines: plain }, whole)).toBe("whole");
  });
  it.each([...ENTRY_KINDS.one])("%s: of one branch, his own: whole", (sourceType) => {
    for (const m of [member(A), member(A, B), whole]) expect(entryCover({ sourceType, lines: plain }, m)).toBe("whole");
  });
  it.each([...ENTRY_KINDS.tied])("%s: whole unless a line names a branch he does not see", (sourceType) => {
    expect(entryCover({ sourceType, lines: plain }, member(A))).toBe("whole");
    const lines = [{ counterpartyBranchId: X }, {}];
    expect(entryCover({ sourceType, lines }, member(A))).toBe("part");
    expect(entryCover({ sourceType, lines }, member(A, B))).toBe("part");
    expect(entryCover({ sourceType, lines }, member(A, X))).toBe("whole");
    expect(entryCover({ sourceType, lines }, whole)).toBe("whole");
  });
  it("the approval of a payroll run of one branch is whole when that branch is his and the run says so", () => {
    const run = (runBranchId: string | null) => entryCover({ sourceType: "payroll_run", runBranchId, lines: plain }, member(A));
    expect([run(A), run(B), run(null)]).toEqual(["whole", "maybe", "maybe"]);
  });
  it("a reversal is judged as what it reverses; one whose original cannot be read is never called whole", () => {
    const of = (reversedType: string | null, runBranchId: string | null = null) => entryCover({ sourceType: "reversal", reversedType, runBranchId, lines: plain }, member(A));
    expect([of("sales_invoice"), of("voucher"), of("manual"), of("payroll_run"), of("payroll_run", A), of(null)]).toEqual(["whole", "whole", "maybe", "maybe", "whole", "maybe"]);
  });
  it("a kind nobody listed is never called whole", () => expect(entryCover({ sourceType: "something_new", lines: plain }, member(A))).toBe("maybe"));

  it("every kind the migrations post is listed, so a new one is decided here before it prints", () => {
    const dir = "supabase/migrations";
    const posted = new Set(readdirSync(dir).filter((f) => f.endsWith(".sql")).flatMap((f) =>
      [...readFileSync(`${dir}/${f}`, "utf8").matchAll(/:=\s*private\.post_journal\(|perform\s+private\.post_journal\(/g)].map((m) => {
        const call = readFileSync(`${dir}/${f}`, "utf8").slice(m.index, m.index + 600);
        return /'([a-z][a-z_]+)'/.exec(call.replace(/'(?:date|branch_id|lines)'/g, ""))?.[1] ?? `${f}:${m.index}`;
      })));
    const listed = new Set([...ENTRY_KINDS.one, ...ENTRY_KINDS.tied, ...ENTRY_KINDS.many, "reversal"]);
    expect([...posted].filter((k) => !listed.has(k))).toEqual([]);
    expect([...listed].filter((k) => !posted.has(k)), "listed but never posted").toEqual([]);
  });
});
