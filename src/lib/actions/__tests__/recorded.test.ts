import { describe, expect, it, vi } from "vitest";
import { nameRecorded, saveOneDraft, unlessMade } from "../recorded";
import { fail, ok } from "../result";
import type { ActionResult } from "../result";
import type { Json } from "@/types/database";

const conflict = () => fail("VALIDATION_FAILED", { errors: [{ field: "request_id", code: "conflict" }] });

/** The draft RPCs as their SQL reads: the request id counts with no draft id, the hash is of the draft's FIRST content, a replay answers it as it is. */
function server() {
  let doc: { id: string; status: string; content: string; first: string; by: string; last?: string } | null = null;
  return {
    get doc() { return doc; },
    set: (over: object) => { doc = { ...doc!, ...over }; },
    save: vi.fn((content: string) => async (id?: string): Promise<ActionResult<Json>> => {
      if (!id && doc) return doc.first === content ? ok({ id: doc.id, status: doc.status, replayed: true }) : conflict();
      if (id && doc!.status !== "draft") return fail("DOCUMENT_NOT_DRAFT", { status: doc!.status });
      doc = doc ? { ...doc, content, last: undefined } : { id: "d", status: "draft", content, first: content, by: "me" };
      return ok({ id: "d", status: "draft" });
    }),
  };
}
const press = (s: ReturnType<typeof server>, content: string, draftId?: string) => saveOneDraft({
  draftId, save: s.save(content), byRequest: async () => (s.doc ? { id: s.doc.id, label: null, status: s.doc.status } : null),
  stored: async (id) => s.doc && { id, number: "N-1", status: s.doc.status, mine: s.doc.by === "me", same: s.doc.content === content },
  others: async (id) => (s.doc?.last ? { id, label: null, status: "draft" } : null),
});
const named = (by: string, status = "posted") => ({ refused: fail("DOCUMENT_NOT_DRAFT", { status, by, recorded: { id: "d", label: "N-1", status } }) });

describe("saveOneDraft: whatever was lost and edited, one document with what is on the screen, or a refusal that names it", () => {
  it("the save's answer was lost: the same content, and a changed one, go onto the same draft", async () => {
    for (const next of ["A", "B"]) {
      const s = server();
      await press(s, "A");
      expect(await press(s, next)).toEqual({ saved: { id: "d", status: "draft" } });
      expect(s.doc).toMatchObject({ id: "d", content: next });
    }
  });
  it("a colleague changed the draft meanwhile: named once and left as he wrote it; the next press, with its id, puts this content in its place", async () => {
    const s = server();
    await press(s, "A");
    s.set({ content: "his", last: "him" });
    const refused = { refused: fail("DUPLICATE", { field: "draft", draftId: "d", recorded: { id: "d", label: null, status: "colleague" } }) };
    expect(await press(s, "A")).toEqual(refused);
    expect(await press(s, "B")).toEqual(refused);
    expect(s.doc!.content).toBe("his");
    expect(await press(s, "A", "d")).toMatchObject({ saved: { id: "d" } });
    expect(s.doc!.content).toBe("A");
  });
  it("recorded, and hidden from him: said with no number and settled, never the same unknown error for ever", async () => {
    const replay = async () => ok({ id: "d", status: "posted", replayed: true });
    const o = { byRequest: async () => null, stored: async () => null, others: async () => null };
    const hidden = { refused: fail("DOCUMENT_NOT_DRAFT", { status: "posted", recorded: { id: "d", label: null, status: "hidden" } }) };
    expect(await saveOneDraft({ ...o, save: replay })).toEqual(hidden);
    expect(await saveOneDraft({ ...o, draftId: "d", save: async () => fail("DOCUMENT_NOT_DRAFT", { status: "posted" }) })).toEqual(hidden);
    expect(await saveOneDraft({ ...o, draftId: "d", save: async () => fail("DOCUMENT_NOT_DRAFT", { status: "cancelled" }) })).toMatchObject({ refused: { detail: { recorded: { status: "cancelled" } } } });
  });
  it("a draft of a type that cannot change is left, and named for the form to start anew", async () => {
    const immutable = fail("VALIDATION_FAILED", { errors: [{ field: "type", code: "immutable" }] });
    const save = async (id?: string) => (id ? immutable : conflict());
    expect(await saveOneDraft({ save, byRequest: async () => ({ id: "d", label: null, status: "draft" }), stored: async () => null, others: async () => null }))
      .toEqual({ refused: fail("VALIDATION_FAILED", { errors: [{ field: "type", code: "immutable" }], left: "d" }) });
  });
  it("the post's answer was lost: the same content is that document's success, a changed one is refused with its number", async () => {
    const s = server();
    await press(s, "A");
    s.set({ status: "posted" });
    expect(await press(s, "A")).toMatchObject({ posted: { id: "d", number: "N-1" } });
    expect(await press(s, "B")).toEqual(named("changed"));
    expect(await press(s, "B", "d")).toEqual(named("changed"));
    expect(await press(s, "A", "d")).toMatchObject({ posted: { id: "d" } });
    expect(s.doc!.content).toBe("A");
  });
  it("the hash is of the first content: A saved, B posted, A pressed again is not answered with B", async () => {
    const s = server();
    await press(s, "A");
    await press(s, "B", "d");
    s.set({ status: "posted" });
    expect(await press(s, "A")).toEqual(named("changed"));
    expect(await press(s, "B")).toMatchObject({ posted: { id: "d" } });
  });
  it("posted by another user, or cancelled: named, never a success", async () => {
    const s = server();
    await press(s, "A");
    s.set({ status: "posted", by: "other" });
    const same = { refused: fail("DOCUMENT_NOT_DRAFT", { status: "posted", by: "same", draftId: "d", recorded: { id: "d", label: "N-1", status: "posted" } }) };
    expect(await press(s, "A")).toEqual(same);
    expect(await press(s, "A", "d")).toEqual(same);
    expect(await press(s, "B", "d")).toEqual(named("other"));
    s.set({ status: "cancelled", by: "me" });
    expect(await press(s, "A")).toEqual(named("changed", "cancelled"));
  });
  it("any other refusal keeps the draft's id for the form; a conflict that names nothing stays a conflict", async () => {
    const save = vi.fn().mockResolvedValueOnce(ok({ id: "d", status: "draft", replayed: true })).mockResolvedValueOnce(fail("VALIDATION_FAILED", { errors: [] }));
    const o = { byRequest: async () => null, stored: async () => null, others: async () => null };
    expect(await saveOneDraft({ ...o, save })).toEqual({ refused: fail("VALIDATION_FAILED", { errors: [], draftId: "d" }) });
    expect(await saveOneDraft({ ...o, save: async () => conflict() })).toEqual({ refused: conflict() });
  });
});

describe("nameRecorded, unlessMade", () => {
  it("a conflict carries the document it is about; a failed read leaves it as it was; nothing else is read", async () => {
    const was = { id: "r", label: "RC-7", status: "posted" };
    expect(await nameRecorded(conflict(), async () => was)).toMatchObject({ ok: false, detail: { errors: [{ code: "conflict" }], recorded: was } });
    expect(await nameRecorded(conflict(), async () => { throw new Error("read"); })).toEqual(conflict());
    const read = vi.fn();
    await nameRecorded(ok(1), read);
    await nameRecorded(fail("PERIOD_CLOSED"), read);
    expect(read).not.toHaveBeenCalled();
  });
  it("a replay is a success only while the document stands: undone, cancelled, reversed or rejected since, it is named", async () => {
    const standing = ok({ id: "r", replayed: true });
    expect(await nameRecorded(standing, async () => ({ id: "r", label: "RC-7", status: "posted" }))).toBe(standing);
    for (const status of ["undone", "cancelled", "reversed", "rejected"]) {
      const was = { id: "r", label: "RC-7", status };
      for (const data of [{ id: "r", replayed: true }, { id: "r", status, replayed: true }]) expect(await nameRecorded(ok(data), async () => was), status).toEqual(fail("DUPLICATE", { field: "request_id", recorded: was }));
      expect(await nameRecorded(ok({ id: "r", status, replayed: true }), async () => null)).toMatchObject({ ok: false, detail: { recorded: { status } } });
    }
    await expect(nameRecorded(standing, async () => { throw new Error("read"); })).rejects.toThrow();
  });
  it("found after an UNCHANGED press: named all the same (a name and a time prove nothing), except where saving again is the same", async () => {
    const was = { id: "c", label: "علي", status: "made", about: "0911" };
    const same = { names: ["علي"], name: "علي", agoMs: 1, same: true };
    const save = vi.fn(async () => ok({ id: "new" }));
    expect(await unlessMade(same, async () => was, save)).toEqual(fail("DUPLICATE", { field: "earlier", recorded: was }));
    expect(await unlessMade(same, async () => was, save, { unique: true })).toMatchObject({ ok: false, detail: { recorded: { status: "taken" } } });
    expect(save).not.toHaveBeenCalled();
    expect(await unlessMade(same, async () => { throw new Error("not asked"); }, save, { replaces: true })).toEqual(ok({ id: "new" }));
  });
  it("found after a CHANGED press: what the next press does is said as it is for that record", async () => {
    const said = async (name: string, kept: object) => { const r = await unlessMade({ names: ["علي"], name, agoMs: 1 }, async () => ({ id: "c", label: "علي", status: "made" }), async () => ok({ id: "new" }), kept); return !r.ok && (r.detail as { recorded: { status: string } }).recorded.status; };
    expect(await said("علي", {})).toBe("made");
    expect(await said("علي", { unique: true })).toBe("taken");
    expect(await said("علي أحمد", { unique: true })).toBe("made");
    expect(await said("علي", { replaces: true })).toBe("replaces");
    expect(await said("عمر", { replaces: true })).toBe("made");
    expect(await said("علي", { unique: true, itself: () => false })).toBe("made");
  });
  it("nothing is created when an earlier press made it, nor when that cannot be read", async () => {
    const save = vi.fn(async () => ok({ id: "new" }));
    const earlier = { names: ["علي"], agoMs: 1 };
    expect(await unlessMade(earlier, async () => ({ id: "c", label: "علي", status: "made" }), save)).toMatchObject({ ok: false, detail: { recorded: { label: "علي" } } });
    await expect(unlessMade(earlier, async () => { throw new Error("read"); }, save)).rejects.toThrow();
    expect(save).not.toHaveBeenCalled();
    expect(await unlessMade(earlier, async () => null, save)).toEqual(ok({ id: "new" }));
    expect(await unlessMade(undefined, async () => { throw new Error("not asked"); }, save)).toEqual(ok({ id: "new" }));
  });
});
