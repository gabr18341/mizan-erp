import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

const state = vi.hoisted(() => ({ value: null as unknown }));
vi.mock("react", () => ({ useRef: <T>(v: T) => ({ current: v }), useState: () => [state.value, (v: unknown) => { state.value = typeof v === "function" ? (v as (x: unknown) => unknown)(state.value ?? {}) : v; }] }));

import type { ActionResult } from "@/lib/actions/result";
import { replayed, useCreateOnce } from "../useCreateOnce";
import { useLostName } from "../useLostName";
import { requestConflict } from "@/lib/actions/recorded-read";
import { useDocumentRequestId } from "../useRequestId";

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

describe("useCreateOnce: one id for the record on the screen, of each scope", () => {
  const id = (r: ReturnType<typeof useCreateOnce>, scope?: string) => r.send({ name: "x" }, scope).requestId;
  const named = { ok: false as const, code: "DUPLICATE" as const, detail: { field: "request_id", recorded: { id: "x", label: "e", status: "cancelled" } } };
  it("the same id through a lost answer, an answer the server had from nobody, edits and refusals; the input goes with it", () => {
    const r = useCreateOnce();
    const first = r.send({ name: "علي" });
    expect(first).toEqual({ name: "علي", requestId: expect.stringMatching(/^[0-9a-f-]{36}$/) });
    for (const answer of [undefined, { ok: false as const, code: "UNKNOWN" as const }, refused]) {
      expect(r.refused(answer)).toBe(false);
      expect(r.send({ name: "عمر" }).requestId).toBe(first.requestId);
    }
  });
  it.each([["a success", saved, false], ["a replay", { ok: true as const, data: { id: "x", replayed: true }, warnings: [] }, false], ["a conflict", conflict, true], ["a refusal that names the record", named, true]] as [string, ActionResult<unknown>, boolean][])(
    "%s settles it: the next press is a record of its own, however equal", (_what, answer, says) => {
      const r = useCreateOnce();
      const was = id(r);
      expect(r.refused(answer)).toBe(says);
      expect(id(r)).not.toBe(was);
    });
  it("each scope has its own id, and an answer settles only the scope it is of, whichever was sent last", () => {
    const r = useCreateOnce();
    const one = id(r, "line-1"), two = id(r, "line-2");
    expect(two).not.toBe(one);
    r.refused(saved, "line-1"); // the first line's answer arrives after the second was sent
    expect(id(r, "line-2")).toBe(two);
    expect(id(r, "line-1")).not.toBe(one);
  });
  it("replayed: only a success that says so (a barcode is a text)", () => {
    expect(replayed({ ok: true, data: { replayed: true }, warnings: [] })).toBe(true);
    for (const x of [undefined, conflict, saved, { ok: true as const, data: "629100", warnings: [] }, { ok: true as const, data: { id: "x" }, warnings: [] }]) expect(replayed(x)).toBe(false);
  });
});

describe("useLostName: an invite or a payroll run, whose RPC takes no request id", () => {
  const send = (r: ReturnType<typeof useLostName>, name: string, more: object = {}) => (r.send(name, { name, ...more }) as { earlier?: Record<string, unknown> }).earlier;
  it("says nothing on a first press; after a lost answer, every name sent, how long ago the first was, and whether anything changed", () => {
    const r = useLostName();
    expect(send(r, " a ")).toBeUndefined();
    r.refused(undefined);
    vi.advanceTimersByTime(4000);
    expect(send(r, " a ")).toEqual({ names: ["a"], agoMs: 4000, same: true, known: [] });
    r.refused(undefined);
    expect(send(r, "a", { role: "x" })).toMatchObject({ same: false });
    r.refused(undefined);
    // two contents are out: neither is «the one press sent again»
    expect(send(r, " a ")).toMatchObject({ names: ["a"], same: false });
    r.refused(undefined);
    vi.advanceTimersByTime(30 * 3_600_000);
    expect(send(r, "b")).toMatchObject({ agoMs: 4000 + 30 * 3_600_000 });
  });
  it("no answer from the database behind the server (UNKNOWN) is no answer", () => {
    const r = useLostName();
    send(r, "a");
    expect(r.refused({ ok: false, code: "UNKNOWN" })).toBe(false);
    expect(send(r, "a")).toMatchObject({ names: ["a"], same: true });
  });
  it.each([[{ id: "run" }, "run"], [{ member_id: "m" }, "m"]] as const)("what the page recorded itself is known by the id its answer gives: %j", (data, known) => {
    const r = useLostName();
    send(r, "n"); r.refused({ ok: true, data, warnings: [] });
    send(r, "n"); r.refused(undefined);
    expect(send(r, "n")).toMatchObject({ known: [known] });
  });
  it("a refusal for another reason forgets only its own press; a success or a named record forgets all", () => {
    const r = useLostName();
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
    expect(r.refused({ ok: false, code: "DUPLICATE", detail: { field: "earlier", recorded: { id: "x", label: "e", status: "found" } } })).toBe(true);
    expect(send(r, "f")).toBeUndefined();
  });
});

describe("requestConflict", () => {
  it("is true only for the request_id conflict of a failed result", () => {
    expect(requestConflict(conflict)).toBe(true);
    expect(requestConflict({ ok: false, detail: { errors: [{ field: "exchange_rate", code: "conflict" }] } })).toBe(false);
    expect(requestConflict({ ok: false, detail: { errors: [{ field: "request_id", code: "invalid" }] } })).toBe(false);
    expect(requestConflict({ ok: false })).toBe(false);
    expect(requestConflict({ ok: true })).toBe(false);
    expect(requestConflict(undefined)).toBe(false);
  });
});
