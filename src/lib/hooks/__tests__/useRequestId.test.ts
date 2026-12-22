import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

const state = vi.hoisted(() => ({ value: null as unknown }));
vi.mock("react", () => ({ useRef: <T>(v: T) => ({ current: v }), useState: () => [state.value, (v: unknown) => { state.value = typeof v === "function" ? (v as (x: unknown) => unknown)(state.value ?? {}) : v; }] }));

import { useCreateOnce } from "../useCreateOnce";
import { isRequestConflict, useDocumentRequestId } from "../useRequestId";

const conflict = { ok: false as const, code: "VALIDATION_FAILED" as const, detail: { errors: [{ field: "request_id", code: "conflict" }] } };
const refused = { ok: false as const, code: "PERIOD_CLOSED" as const };
const saved = { ok: true as const, data: null, warnings: [] };
beforeEach(() => { state.value = null; vi.useFakeTimers({ now: 1_000_000 }); });
afterEach(() => { vi.useRealTimers(); });

describe("useDocumentRequestId: one id for the document on the screen", () => {
  it("the same id through lost answers, edits and refusals; a new one only once it is settled", () => {
    const r = useDocumentRequestId();
    const id = r.get();
    expect(id).toMatch(/^[0-9a-f-]{36}$/);
    expect(r.refused(undefined)).toBe(false);
    expect(r.refused(refused)).toBe(false);
    expect(r.get()).toBe(id);
    r.reset();
    expect(r.get()).not.toBe(id);
  });
  it.each([["a conflict", conflict], ["a refusal that names the document", { ok: false as const, code: "DOCUMENT_NOT_DRAFT" as const, detail: { recorded: { id: "d", label: "PI-1", status: "posted" } } }]])(
    "%s is said until the next press, which is a new document", (_what, answer) => {
      const r = useDocumentRequestId();
      const id = r.get();
      expect(r.refused(answer)).toBe(true);
      expect(state.value).toBe(answer);
      expect(r.get()).not.toBe(id);
      expect(state.value).toBeNull();
    });
});

describe("useCreateOnce: a create whose RPC takes no request id", () => {
  const made = (id: string) => ({ ok: true as const, data: { id }, warnings: [] });
  const send = (r: ReturnType<typeof useCreateOnce>, name: string, more: object = {}, where: Parameters<typeof r.send>[2] = {}) => (r.send(name, { name, ...more }, where) as { earlier?: Record<string, unknown> }).earlier;
  it("says nothing on a first press; after a lost answer, every name sent, how long ago the first was, and whether anything changed", () => {
    const r = useCreateOnce();
    expect(send(r, " علي ")).toBeUndefined();
    r.refused(undefined);
    vi.advanceTimersByTime(4000);
    expect(send(r, " علي ")).toEqual({ names: ["علي"], name: "علي", agoMs: 4000, same: true, known: [] });
    r.refused(undefined);
    expect(send(r, "علي", { phone: "1" })).toMatchObject({ same: false });
    r.refused(undefined);
    // two contents are out: neither is «the one press sent again»
    expect(send(r, " علي ")).toMatchObject({ names: ["علي"], same: false });
    r.refused(undefined);
    vi.advanceTimersByTime(30 * 3_600_000);
    expect(send(r, "عمر")).toMatchObject({ agoMs: 4000 + 30 * 3_600_000 });
  });
  it("no answer from the database behind the server (UNKNOWN) is no answer", () => {
    const r = useCreateOnce();
    send(r, "a");
    expect(r.refused({ ok: false, code: "UNKNOWN" })).toBe(false);
    expect(send(r, "a")).toMatchObject({ names: ["a"], same: true });
  });
  it("what the page recorded itself, and its list as it was before the lost press, are known: not the record that press made", () => {
    const r = useCreateOnce();
    send(r, "عيد");
    r.refused(made("first"));
    send(r, "عيد", {}, { list: [{ id: "old" }] });
    r.refused(undefined);
    // read again since, the list holds the record the lost press made: that one must stay findable
    expect(send(r, "عيد", {}, { list: [{ id: "old" }, { id: "made-by-the-lost-press" }] })).toMatchObject({ known: ["old", "first"] });
  });
  it.each([["629100", "629100"], [{ adjustment_id: "adj" }, "adj"], [{ member_id: "m" }, "m"]] as const)("a record is known by the id its answer gives it: %j", (data, id) => {
    const r = useCreateOnce();
    send(r, "n"); r.refused({ ok: true, data, warnings: [] });
    send(r, "n"); r.refused(undefined);
    expect(send(r, "n")).toMatchObject({ known: [id] });
  });
  it("a refusal for another reason forgets only its own press; a success or a named record forgets all", () => {
    const r = useCreateOnce();
    send(r, "a");
    r.refused(refused);
    expect(send(r, "b")).toBeUndefined();
    r.refused(undefined);
    send(r, "c");
    r.refused(refused);
    expect(send(r, "d")).toMatchObject({ names: ["b"] });
    r.refused(saved);
    expect(send(r, "e")).toBeUndefined();
    r.refused(undefined);
    send(r, "f");
    expect(r.refused({ ok: false, code: "DUPLICATE", detail: { field: "earlier", recorded: { id: "x", label: "e", status: "made" } } })).toBe(true);
    expect(send(r, "f")).toBeUndefined();
  });
  it("what is not known of one employee is kept while another is added to", () => {
    const r = useCreateOnce();
    send(r, "عيد", {}, { scope: "line-1" });
    r.refused(undefined);
    expect(send(r, "عيد", {}, { scope: "line-2" })).toBeUndefined();
    r.refused(saved);
    expect(send(r, "مكافأة", {}, { scope: "line-1" })).toMatchObject({ names: ["عيد"] });
  });
});

describe("isRequestConflict", () => {
  it("is true only for the request_id conflict of a failed result", () => {
    expect(isRequestConflict(conflict)).toBe(true);
    expect(isRequestConflict({ ok: false, detail: { errors: [{ field: "exchange_rate", code: "conflict" }] } })).toBe(false);
    expect(isRequestConflict({ ok: false, detail: { errors: [{ field: "request_id", code: "invalid" }] } })).toBe(false);
    expect(isRequestConflict({ ok: false })).toBe(false);
    expect(isRequestConflict({ ok: true })).toBe(false);
    expect(isRequestConflict(undefined)).toBe(false);
  });
});
