import { describe, expect, it, vi } from "vitest";
import { nameRecorded, saveOneDraft, unlessMade } from "../recorded";
import { fail, ok } from "../result";
import type { ActionResult } from "../result";
import type { Json } from "@/types/database";

const conflict = () => fail("VALIDATION_FAILED", { errors: [{ field: "request_id", code: "conflict" }] });

/** The draft RPCs as their SQL reads: the request id counts with no draft id, the hash is of the draft's FIRST content, a replay answers it as it is. */
function server() {
  let doc: { id: string; status: string; content: string; first: string; by: string } | null = null;
  return {
    get doc() { return doc; },
    set: (over: object) => { doc = { ...doc!, ...over }; },
    save: vi.fn((content: string) => async (id?: string): Promise<ActionResult<Json>> => {
      if (!id && doc) return doc.first === content ? ok({ id: doc.id, status: doc.status, replayed: true }) : conflict();
      if (id && doc!.status !== "draft") return fail("DOCUMENT_NOT_DRAFT", { status: doc!.status });
      doc = doc ? { ...doc, content } : { id: "d", status: "draft", content, first: content, by: "me" };
      return ok({ id: "d", status: "draft" });
    }),
  };
}
const press = (s: ReturnType<typeof server>, content: string, draftId?: string) => saveOneDraft({
  draftId, save: s.save(content), byRequest: async () => (s.doc ? { id: s.doc.id, label: null, status: s.doc.status } : null),
  stored: async (id) => s.doc && { id, number: "N-1", status: s.doc.status, mine: s.doc.by === "me", same: s.doc.content === content },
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
  it("another member changed the draft meanwhile: the same content sent again is not taken for what he wrote", async () => {
    const s = server();
    await press(s, "A");
    s.set({ content: "his" });
    await press(s, "A");
    expect(s.doc!.content).toBe("A");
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
    expect(await press(s, "A")).toEqual(named("other"));
    s.set({ status: "cancelled", by: "me" });
    expect(await press(s, "A")).toEqual(named("changed", "cancelled"));
  });
  it("any other refusal keeps the draft's id for the form; a conflict that names nothing stays a conflict", async () => {
    const save = vi.fn().mockResolvedValueOnce(ok({ id: "d", status: "draft", replayed: true })).mockResolvedValueOnce(fail("VALIDATION_FAILED", { errors: [] }));
    const o = { byRequest: async () => null, stored: async () => null };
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
