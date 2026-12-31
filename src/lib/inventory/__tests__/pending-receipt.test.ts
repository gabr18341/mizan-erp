import { describe, expect, it, vi } from "vitest";
import type { ReceiptNoteInput } from "@/types/receipt";
import { findPending } from "../kept-receipt";
import { dropPending, heldId, hold, keepPending, release } from "../pending-receipt";
import { askKept, askKeptHere, watchKept } from "../request-note";

const id = (n: number) => `aaaaaaaa-0000-4000-8000-00000000000${n}`;
const [C, REQ, INV, W, W2, ME, OTHER, LINE, PC] = [1, 2, 3, 4, 5, 6, 7, 8, 9].map(id);
const body = (x: Partial<ReceiptNoteInput> = {}): ReceiptNoteInput => ({ companyId: C, requestId: REQ, invoiceId: INV, warehouseId: W, by: ME, noteDate: "2027-01-02", deliveredBy: "", notes: "", lines: [{ invoiceLineId: LINE, unitId: PC, qty: "4" }], ...x });
/** as a browser's: its entries are its own keys */
const box = (): Storage => {
  const s = {} as Record<string, string>;
  const own = (value: unknown) => ({ value, enumerable: false });
  return Object.defineProperties(s, { length: { get: () => Object.keys(s).length }, key: own((i: number) => Object.keys(s)[i] ?? null), getItem: own((k: string) => s[k] ?? null), setItem: own((k: string, v: string) => { s[k] = v; }), removeItem: own((k: string) => { delete s[k]; }) }) as unknown as Storage;
};
const at = (x: object = {}) => ({ companyId: C, invoiceId: INV, warehouseId: W as string | null, userId: ME, ...x });

describe("a request whose answer was lost, kept for the tab", () => {
  it("comes back whole for the same purchase, warehouse and person, until it is dropped", () => {
    const s = box();
    keepPending(s, { body: body(), lost: true });
    expect(findPending(s, at())).toEqual({ mine: { body: body(), lost: true }, others: false });
    // a page opened without naming a warehouse finds it too
    expect(findPending(s, at({ warehouseId: null })).mine?.body.requestId).toBe(REQ);
    dropPending(s, body());
    expect([findPending(s, at()), s.length]).toEqual([{ mine: null, others: false }, 0]);
  });
  it("not for another warehouse, purchase or company", () => {
    const s = box();
    keepPending(s, { body: body(), lost: true });
    for (const x of [{ warehouseId: W2 }, { invoiceId: W2 }, { companyId: W2 }]) expect(findPending(s, at(x))).toEqual({ mine: null, others: false });
  });
  it("another person is told that there is one and never given it; it waits for its own. One that surely recorded nothing is not told", () => {
    const s = box();
    keepPending(s, { body: body(), lost: true });
    expect(findPending(s, at({ userId: OTHER }))).toEqual({ mine: null, others: true });
    expect(findPending(s, at()).mine?.lost).toBe(true);
    keepPending(s, { body: body(), lost: false });
    expect(findPending(s, at({ userId: OTHER }))).toEqual({ mine: null, others: false });
  });
  it("what cannot be read, or is not what its key says, is thrown away", () => {
    const s = box();
    keepPending(s, { body: body(), lost: true });
    const key = s.key(0)!, good = JSON.parse(s.getItem(key)!);
    for (const bad of ["{", "null", "[]", '"x"', JSON.stringify({ lost: true }), JSON.stringify({ ...good, lost: "yes" }), ...[{ by: OTHER }, { warehouseId: W2 }, { requestId: 7 }, { lines: [] }, { lines: [null] }, { lines: [{ invoiceLineId: LINE, unitId: PC, qty: 4 }] }, { lines: [{ invoiceLineId: LINE, unitId: PC, qty: "4", batchNo: {} }] }, { notes: 3 }].map((x) => JSON.stringify({ ...good, body: { ...good.body, ...x } }))]) {
      s.setItem(key, bad);
      expect([bad, findPending(s, at()), s.length]).toEqual([bad, { mine: null, others: false }, 0]);
    }
    s.setItem("another", "{");
    findPending(s, at());
    expect(s.getItem("another")).toBe("{");
  });
  it("no storage, a full one or a forbidden one: the form goes on without", () => {
    const no = () => { throw new Error("denied"); };
    const broken = new Proxy({ getItem: no, setItem: no, removeItem: no }, { ownKeys: no }) as unknown as Storage;
    for (const s of [null, broken]) {
      expect(() => { keepPending(s, { body: body(), lost: true }); dropPending(s, body()); }).not.toThrow();
      expect(findPending(s, at())).toEqual({ mine: null, others: false });
    }
  });
});

// P2-21: two tabs of one browser on the same goods are one intention: they share the request's id, and nothing of its content
describe("the id of a request without an answer, shared by the browser's tabs", () => {
  it("is found by the same person for the same purchase and warehouse until it is judged; holds nothing but ids", () => {
    const s = box();
    hold(s, body({ deliveredBy: "السائق", notes: "سر" }));
    expect(heldId(s, at() as Parameters<typeof heldId>[1])).toBe(REQ);
    expect(JSON.stringify({ ...s })).not.toMatch(/السائق|سر|qty/);
    for (const x of [{ warehouseId: W2 }, { invoiceId: W2 }, { companyId: W2 }, { userId: OTHER }, { warehouseId: null }]) expect(heldId(s, at(x))).toBeNull();
    release(s, body({ requestId: W2 })); // another request's end is not this one's
    expect(heldId(s, at())).toBe(REQ);
    release(s, body());
    expect([heldId(s, at()), s.length]).toEqual([null, 0]);
  });
  it("what is not an id is none; no storage, or a forbidden one, is none", () => {
    const s = box();
    hold(s, body());
    s.setItem(s.key(0)!, "<b>");
    expect(heldId(s, at())).toBeNull();
    const no = () => { throw new Error("denied"); };
    for (const x of [null, { getItem: no, setItem: no, removeItem: no } as unknown as Storage]) { expect(() => { hold(x, body()); release(x, body()); }).not.toThrow(); expect(heldId(x, at())).toBeNull(); }
  });
});

// P2-20
describe("asking the server what became of a kept request", () => {
  const ids = { companyId: C, invoiceId: INV, requestId: REQ };
  const answer = (status: number, data: unknown) => vi.fn(async () => Response.json(data, { status })) as unknown as typeof fetch;
  it("its note, or none; anything but a clear answer proves nothing", async () => {
    const note = { id: "n", label: "GRN-1", status: "posted" };
    const send = answer(200, { ok: true, data: { recorded: note } });
    expect(await askKept(ids, undefined, send)).toEqual(note);
    expect(send).toHaveBeenCalledWith(`/api/inventory/receipts/request?company=${C}&invoice=${INV}&request=${REQ}`, expect.objectContaining({ cache: "no-store" }));
    expect(await askKept(ids, undefined, answer(200, { ok: true, data: { recorded: null } }))).toBeNull();
    for (const bad of [answer(401, { ok: false }), answer(500, { ok: true, data: { recorded: null } }), answer(200, { ok: true }), answer(200, { ok: true, data: {} }), answer(200, null), (async () => { throw new Error("cut"); }) as unknown as typeof fetch, (async () => new Response("<html>")) as unknown as typeof fetch])
      expect(await askKept(ids, undefined, bad)).toBeUndefined();
  });
  it("asks at once; cut when the page is left (the person may be signing in elsewhere), asked again on the way back, and no more once it is told", async () => {
    const doc = Object.assign(new EventTarget(), { visibilityState: "visible" });
    const signals: AbortSignal[] = [], settle: ((r: Response) => void)[] = [];
    const send = ((_: string, i: RequestInit) => new Promise<Response>((done, no) => { signals.push(i.signal!); settle.push(done); i.signal!.addEventListener("abort", () => no(new Error("cut"))); })) as unknown as typeof fetch;
    const tell = vi.fn(), turn = (v: string) => { doc.visibilityState = v; doc.dispatchEvent(new Event("visibilitychange")); };
    const win = new EventTarget(), stop = watchKept(ids, tell, doc as unknown as Document, send, win as unknown as Window);
    expect(signals).toHaveLength(1);
    turn("hidden");
    expect(signals[0].aborted).toBe(true);
    turn("visible");
    expect(signals).toHaveLength(2);
    settle[1](Response.json({ ok: true, data: { recorded: null } }));
    await vi.waitFor(() => expect(tell).toHaveBeenCalledTimes(1));
    expect(tell).toHaveBeenCalledWith(null);
    turn("hidden"); turn("visible");
    expect(signals).toHaveLength(2);
    stop();
  });
  it("an answer that says nothing is no answer: not told, and asked again when the person is back; another window cuts it too", async () => {
    const doc = Object.assign(new EventTarget(), { visibilityState: "visible" }), win = new EventTarget(), tell = vi.fn(), signals: AbortSignal[] = [];
    let settle: (r: Response) => void = () => {};
    const send = ((_: string, i: RequestInit) => new Promise<Response>((done, no) => { signals.push(i.signal!); settle = done; i.signal!.addEventListener("abort", () => no(new Error("cut"))); })) as unknown as typeof fetch;
    const stop = watchKept(ids, tell, doc as unknown as Document, send, win as unknown as Window);
    settle(Response.json({ ok: false }, { status: 500 }));
    await new Promise((r) => setTimeout(r, 5));
    expect(tell).not.toHaveBeenCalled();
    win.dispatchEvent(new Event("focus"));
    expect(signals).toHaveLength(2);
    win.dispatchEvent(new Event("blur"));
    expect(signals[1].aborted).toBe(true);
    win.dispatchEvent(new Event("focus"));
    settle(Response.json({ ok: true, data: { recorded: null } }));
    await vi.waitFor(() => expect(tell).toHaveBeenCalledWith(null));
    stop();
  });
  it("the form's own question always ends: by an answer, after 15 s, when the person leaves, when the form is gone, and when a part of the browser is missing", async () => {
    const win = new EventTarget();
    vi.stubGlobal("window", win);
    vi.stubGlobal("document", Object.assign(new EventTarget(), { visibilityState: "visible" }));
    vi.stubGlobal("AbortSignal", class {}); // no .any, no .timeout
    vi.useFakeTimers();
    try {
      const never = ((_: string, i: RequestInit) => new Promise((_done, no) => i.signal!.addEventListener("abort", () => no(new Error("cut"))))) as unknown as typeof fetch;
      let stop = () => {};
      const hand = (s: () => void) => { stop = s; };
      expect(await askKeptHere(ids, hand, answer(200, { ok: true, data: { recorded: null } }))).toBeNull();
      expect(vi.getTimerCount()).toBe(0);
      const late = askKeptHere(ids, hand, never);
      await vi.advanceTimersByTimeAsync(15_000);
      expect(await late).toBeUndefined();
      const left = askKeptHere(ids, hand, never);
      win.dispatchEvent(new Event("blur"));
      expect(await left).toBeUndefined();
      const gone = askKeptHere(ids, hand, never);
      stop();
      expect(await gone).toBeUndefined();
      vi.stubGlobal("AbortController", class { constructor() { throw new TypeError("gone"); } });
      expect(await askKeptHere(ids, hand, never)).toBeUndefined();
    } finally {
      vi.useRealTimers();
      vi.unstubAllGlobals();
    }
  });
});
