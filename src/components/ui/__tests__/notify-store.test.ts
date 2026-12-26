import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

const kept = new Map<string, string>();
beforeEach(() => {
  vi.resetModules();
  vi.useFakeTimers();
  kept.clear();
  vi.stubGlobal("sessionStorage", { getItem: (k: string) => kept.get(k) ?? null, setItem: (k: string, v: string) => void kept.set(k, v), removeItem: (k: string) => void kept.delete(k) });
});
afterEach(() => { vi.useRealTimers(); vi.unstubAllGlobals(); });
/** a fresh page: the module's memory is empty, the tab's storage is not */
const page = () => { vi.resetModules(); return import("../notify-store"); };
const texts = (s: Awaited<ReturnType<typeof page>>) => s.visible(s.snapshot()).map((n) => n.text);

describe("what is on the screen", () => {
  it("the same sentence twice is one note; a key replaces the note before it, whatever its kind", async () => {
    const s = await page();
    s.push({ kind: "error", text: "خطأ" });
    s.push({ kind: "error", text: "خطأ" });
    expect(texts(s)).toEqual(["خطأ"]);
    s.push({ kind: "error", text: "رُفض", key: "pay" });
    s.push({ kind: "success", text: "سُجّل", key: "pay" });
    expect(texts(s)).toEqual(["سُجّل", "خطأ"]);
  });
  it("the newest first, whatever its kind", async () => {
    const s = await page();
    s.push({ kind: "warning", text: "w" });
    s.push({ kind: "success", text: "s" });
    s.push({ kind: "error", text: "e" });
    expect(texts(s)).toEqual(["e", "s", "w"]);
  });
  it("while a dialog covers the page nothing is shown; it waits for the last one to close", async () => {
    const s = await page();
    const first = s.cover();
    const second = s.cover();
    s.push({ kind: "success", text: "s" });
    expect(texts(s)).toEqual([]);
    first(); first(); // closing twice counts once
    expect(texts(s)).toEqual([]);
    second();
    expect(texts(s)).toEqual(["s"]);
  });
});

describe("fix round 1", () => {
  it("a refusal under an open dialog is said in the top one; the rest wait, and it is on the page once the dialog closes", async () => {
    const s = await page();
    const [below, top] = [Symbol(), Symbol()];
    const endBelow = s.cover(below);
    const endTop = s.cover(top);
    s.push({ kind: "error", text: "e" });
    s.push({ kind: "warning", text: "w" });
    expect(s.under(s.snapshot(), top).map((n) => n.text)).toEqual(["e"]);
    expect(s.under(s.snapshot(), below)).toEqual([]);
    expect(texts(s)).toEqual([]);
    endTop(); endBelow();
    expect(texts(s)).toEqual(["w", "e"]);
  });
  it("the same refusal pushed again after the person closed it stands again, with a new id: it is announced", async () => {
    const s = await page();
    s.push({ kind: "error", text: "e", key: "k", bound: true });
    const first = s.snapshot().notes[0].id;
    s.close("k");
    expect(s.isClosed("k")).toBe(true);
    s.push({ kind: "error", text: "e", key: "k", bound: true });
    expect(texts(s)).toEqual(["e"]);
    expect(s.snapshot().notes[0].id).not.toBe(first);
  });
  it("half a minute runs from when it was raised: reading it again does not start it over, and then it is out of the tab", async () => {
    const a = await page();
    a.enter("me:c");
    a.push({ kind: "warning", text: "w", doc: { id: "1", label: "INV-1", href: "/c/1" } });
    vi.advanceTimersByTime(20_000);
    const b = await page();
    b.enter("me:c");
    expect(b.snapshot().notes[0].doc).toEqual({ id: "1", label: "INV-1", href: "/c/1" });
    vi.advanceTimersByTime(11_000);
    expect(kept.size).toBe(0);
    expect(texts(b)).toEqual(["w"]); // it stays on the screen until it is closed
    const late = await page();
    late.enter("me:c");
    expect(texts(late)).toEqual([]);
  });
});

it("leaving the page takes its errors away, never what was done or a warning, nor a note a form still holds", async () => {
  const s = await page();
  for (const kind of ["error", "warning", "success"] as const) s.push({ kind, text: kind });
  s.push({ kind: "error", text: "form", bound: true });
  s.leave();
  expect(texts(s)).toEqual(["form", "success", "warning"]);
});

describe("a note that belongs to a form's state", () => {
  it("closed by the person, it comes back when he presses again and the error still stands", async () => {
    const s = await page();
    s.push({ kind: "error", text: "e", key: "k", bound: true });
    s.close("k");
    expect(texts(s)).toEqual([]);
    s.renew();
    expect(texts(s)).toEqual(["e"]);
    s.close("k");
    s.remove("k");
    s.renew();
    expect(texts(s)).toEqual([]);
  });
  it("a repeated press says it again (a new id), a free note is not touched", async () => {
    const s = await page();
    s.push({ kind: "warning", text: "free" });
    s.push({ kind: "error", text: "e", key: "k", bound: true });
    const before = s.snapshot().notes;
    s.renew();
    const after = s.snapshot().notes;
    expect(after[0].id).not.toBe(before[0].id);
    expect(after[1].id).toBe(before[1].id);
  });
  it("amend changes what it holds without saying it again", async () => {
    const s = await page();
    s.push({ kind: "error", text: "e", key: "k", bound: true });
    const { id } = s.snapshot().notes[0];
    s.amend("k", { action: "زر" });
    expect(s.snapshot().notes[0]).toMatchObject({ id, action: "زر", text: "e" });
  });
});

describe("after the document loads again (a refresh whose request failed)", () => {
  it("what was done and its warnings are said again to the same member in the same company, for 30 seconds", async () => {
    const a = await page();
    a.enter("me:c");
    a.push({ kind: "success", text: "سُجّل", link: { label: "افتح", href: "/c/1" } });
    a.push({ kind: "warning", text: "راجع", list: ["1", "2"] });
    a.push({ kind: "error", text: "خطأ" });
    a.push({ kind: "warning", text: "نموذج", key: "f", bound: true });
    const b = await page();
    expect(texts(b)).toEqual([]);
    b.enter("me:c");
    expect(texts(b)).toEqual(["راجع", "سُجّل"]);
    expect(b.snapshot().notes[1].link).toEqual({ label: "افتح", href: "/c/1" });
    const late = await page();
    vi.advanceTimersByTime(30_001);
    late.enter("me:c");
    expect(texts(late)).toEqual([]);
  });
  it("never to another member or in another company", async () => {
    for (const who of ["you:c", "me:d"]) {
      const a = await page();
      a.enter("me:c");
      a.push({ kind: "success", text: "s" });
      const b = await page();
      b.enter(who);
      expect(texts(b), who).toEqual([]);
      expect(kept.size, who).toBe(0);
    }
  });
  it("changing the company without a load takes the notes away; so does signing out", async () => {
    const s = await page();
    s.enter("me:c");
    s.push({ kind: "warning", text: "w" });
    s.enter("me:d");
    expect(texts(s)).toEqual([]);
    s.push({ kind: "warning", text: "w" });
    s.forget();
    expect(texts(s)).toEqual([]);
    expect(kept.size).toBe(0);
  });
  it("a note raised before the shell is there (a new company) is kept", async () => {
    const s = await page();
    s.push({ kind: "success", text: "s" });
    s.enter("me:c");
    expect(texts(s)).toEqual(["s"]);
  });
  it("storage that is off or unreadable never breaks the page", async () => {
    vi.stubGlobal("sessionStorage", { getItem: () => "{", setItem: () => { throw new Error("off"); }, removeItem: () => { throw new Error("off"); } });
    const s = await page();
    s.enter("me:c");
    s.push({ kind: "success", text: "s" });
    expect(texts(s)).toEqual(["s"]);
  });
});
