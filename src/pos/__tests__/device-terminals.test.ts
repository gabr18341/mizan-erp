import "fake-indexeddb/auto";
import { describe, expect, it } from "vitest";
import { endRegistration, readTillLeftovers, rememberTerminal, registrationInFlight, startRegistration, terminalCompanyKey, terminalsOnDevice } from "../device-terminals";
import { addOutbox, openPosDb, setMeta } from "../local-repository";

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
    removeItem: (k: string) => void m.delete(k),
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

describe("a registration in flight (round 1, I-1)", () => {
  it("stores the attempt's fingerprint before sending, reuses it until the answer is known, then forgets it", () => {
    const s = store();
    let n = 0;
    const make = () => `fp-${++n}`;
    expect(registrationInFlight(s, C1)).toBeNull();
    const first = startRegistration(s, C1, make);
    expect(first).toBe("fp-1");
    expect(registrationInFlight(s, C1)).toBe("fp-1");
    // the answer was lost (or the page reloaded): the retry sends the SAME fingerprint, so the server answers DUPLICATE, never a 2nd row
    expect(startRegistration(s, C1, make)).toBe("fp-1");
    // another company has its own attempt
    expect(startRegistration(s, C2, make)).toBe("fp-2");
    endRegistration(s, C1);
    expect(registrationInFlight(s, C1)).toBeNull();
    expect(startRegistration(s, C1, make)).toBe("fp-3");
    // it is not a terminal of the device
    expect(terminalsOnDevice(s, C1)).toEqual([]);
  });
});

describe("what the till's database still holds (round 1, I-3)", () => {
  it("reads the last terminal and the documents that never reached the server, from the till's real Dexie schema", async () => {
    const company = "33333333-3333-4333-8333-333333333333";
    const db = openPosDb(company);
    await db.open();
    await setMeta(db, "terminal", { id: T1, code: "B1-1" });
    await addOutbox(db, "invoice", "k1", {} as never);
    await addOutbox(db, "invoice", "k2", {} as never);
    await addOutbox(db, "shift", "k3", {} as never);
    await db.outbox.update("k2", { status: "sending" });
    await db.outbox.update("k3", { status: "synced" });
    db.close();
    expect(await readTillLeftovers(indexedDB, company)).toEqual({ terminalId: T1, unsent: 2 });
  });

  it("finds nothing on a device that never opened the till, and does not create the database", async () => {
    const company = "44444444-4444-4444-8444-444444444444";
    expect(await readTillLeftovers(indexedDB, company)).toEqual({ terminalId: null, unsent: 0 });
    const names = (await indexedDB.databases()).map((d) => d.name);
    expect(names).not.toContain(`mizan-pos-${company}`);
  });
});
