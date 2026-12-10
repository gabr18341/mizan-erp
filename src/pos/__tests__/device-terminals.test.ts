import { describe, expect, it } from "vitest";
import { rememberTerminal, terminalCompanyKey, terminalsOnDevice } from "../device-terminals";

const C1 = "11111111-1111-4111-8111-111111111111";
const C2 = "22222222-2222-4222-8222-222222222222";
const T1 = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa";
const T2 = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb";
const T3 = "cccccccc-cccc-4ccc-8ccc-cccccccccccc";

function store(init: Record<string, string> = {}) {
  const m = new Map(Object.entries(init));
  return {
    get length() { return m.size; },
    key: (i: number) => [...m.keys()][i] ?? null,
    getItem: (k: string) => m.get(k) ?? null,
    setItem: (k: string, v: string) => void m.set(k, v),
    map: m,
  };
}

describe("the device's memory of its terminal (nav round N2: one mechanism with the till)", () => {
  it("uses the till's own key (PosApp resolveCompany): mizan-pos-company:<terminalId>", () => {
    expect(terminalCompanyKey(T1)).toBe(`mizan-pos-company:${T1}`);
  });

  it("remembers a registered terminal under that key, and nothing for a malformed id", () => {
    const s = store();
    rememberTerminal(s, T1, C1);
    rememberTerminal(s, "not-a-uuid", C1);
    rememberTerminal(s, T2, "x");
    expect([...s.map.entries()]).toEqual([[`mizan-pos-company:${T1}`, C1]]);
  });

  it("lists only this company's terminals, ignoring other keys and other companies", () => {
    const s = store({
      [`mizan-pos-company:${T1}`]: C1,
      [`mizan-pos-company:${T2}`]: C2,
      [`mizan-pos-company:${T3}`]: C1,
      "mizan-pos-auto-reload": "1",
      "mizan-pos-company:junk": C1,
    });
    expect(terminalsOnDevice(s, C1)).toEqual([T1, T3]);
    expect(terminalsOnDevice(s, C2)).toEqual([T2]);
    expect(terminalsOnDevice(store(), C1)).toEqual([]);
  });
});
