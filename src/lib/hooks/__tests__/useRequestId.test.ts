import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

const state = vi.hoisted(() => ({ value: null as unknown }));
vi.mock("react", () => ({ useRef: <T>(v: T) => ({ current: v }), useState: () => [state.value, (v: unknown) => { state.value = v; }] }));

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
  it("says nothing on a first press; after a lost answer, every name sent and how long ago the first was", () => {
    const r = useCreateOnce();
    expect(r.before(" علي ")).toBeUndefined();
    r.refused(undefined);
    vi.advanceTimersByTime(4000);
    expect(r.before("علي أحمد")).toEqual({ names: ["علي"], agoMs: 4000 });
    r.refused(undefined);
    vi.advanceTimersByTime(1000);
    expect(r.before("علي")).toEqual({ names: ["علي", "علي أحمد"], agoMs: 5000 });
  });
  it("a refusal for another reason forgets only its own press; a success or a named record forgets all", () => {
    const r = useCreateOnce();
    r.before("a");
    r.refused(refused);
    expect(r.before("b")).toBeUndefined();
    r.refused(undefined);
    r.before("c");
    r.refused(refused);
    expect(r.before("d")).toMatchObject({ names: ["b"] });
    r.refused(saved);
    expect(r.before("e")).toBeUndefined();
    r.refused(undefined);
    r.before("f");
    expect(r.refused({ ok: false, code: "DUPLICATE", detail: { field: "earlier", recorded: { id: "x", label: "e", status: "made" } } })).toBe(true);
    expect(r.before("f")).toBeUndefined();
  });
  it("what is not known of one employee is kept while another is added to", () => {
    const r = useCreateOnce();
    r.before("عيد", "line-1");
    r.refused(undefined);
    expect(r.before("عيد", "line-2")).toBeUndefined();
    r.refused(saved);
    expect(r.before("مكافأة", "line-1")).toMatchObject({ names: ["عيد"] });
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
