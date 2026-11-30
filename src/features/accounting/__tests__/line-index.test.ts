import { describe, expect, it } from "vitest";
import { errorsByKey, keyOfSent, sentKeys } from "../components/line-index";

// Reviewer's scenario: line 2 left blank, line 3 invalid. Only lines 1 and 3 are sent, so the server reports {line: 2}.
const lines = [
  { key: 10, accountId: "a", debit: "100" },
  { key: 11, accountId: "", debit: "" },
  { key: 12, accountId: "b", debit: "x" },
];
const isSent = (l: (typeof lines)[number]) => !!(l.accountId || l.debit);

describe("line index mapping (sent list -> screen)", () => {
  it("remembers which screen line each sent line is", () => {
    expect(sentKeys(lines, isSent, (l) => l.key)).toEqual([10, 12]);
  });

  it("maps the server's 1-based line 2 to screen line 3, not to the blank line 2", () => {
    const keys = sentKeys(lines, isSent, (l) => l.key);
    expect(keyOfSent(keys, 2, 1)).toBe(12);
    expect(keyOfSent(keys, 1, 0)).toBe(12); // zod path "lines.1.debit"
    expect(keyOfSent(keys, 3, 1)).toBeUndefined();
    expect(keyOfSent(keys, 0, 1)).toBeUndefined();
  });

  it("re-keys server and zod field messages by screen line and drops the rest", () => {
    const keys = sentKeys(lines, isSent, (l) => l.key);
    expect(errorsByKey({ "line.2.accountId": "s", "lines.1.debit": "c", entryDate: "d", "row.1.account": "o" }, keys,
      { server: "line", client: "lines" })).toEqual({ "12.accountId": "s", "12.debit": "c" });
    // opening balances use row / rows
    expect(errorsByKey({ "row.2.account": "x" }, keys, { server: "row", client: "rows" })).toEqual({ "12.account": "x" });
  });
});
