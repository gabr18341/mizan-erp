import { createClient } from "@supabase/supabase-js";
import { beforeEach, describe, expect, it, vi } from "vitest";

// T009 review: storage-js reads the type of a File itself and ignores `contentType` for it, so a file whose type the phone left empty, or gave wrongly, was
// refused by the bucket. The real client, up to what it puts on the wire.
const wire = vi.hoisted(() => ({ sent: [] as { url: string; type: string; bytes: string }[], answer: () => new Response("{\"Key\":\"k\"}") }));
const client = createClient("http://storage.test", "k", { global: { fetch: async (url, init) => {
  const body = init!.body as FormData, part = [...body.values()].find((v): v is File => typeof v !== "string")!;
  wire.sent.push({ url: String(url), type: part.type, bytes: await part.text() });
  return wire.answer();
} } });
vi.mock("server-only", () => ({}));
vi.mock("@/lib/supabase/server", () => ({ createServerClient: async () => client }));
import { inventoryRepo } from "@/features/inventory/repository";
import { attachmentsRepo } from "../repository";

const PDF = "%PDF-1.7";
beforeEach(() => { wire.sent = []; wire.answer = () => new Response("{\"Key\":\"k\"}"); });
describe("the type a file is stored under", () => {
  it.each(["", "application/octet-stream", "image/jpeg"])("a PDF that calls itself «%s» goes as a PDF", async (type) => {
    expect((await attachmentsRepo.upload("c/t/d/f.pdf", new File([PDF], "a.pdf", { type }), "application/pdf")).ok).toBe(true);
    expect(wire.sent).toEqual([{ url: "http://storage.test/storage/v1/object/document-attachments/c/t/d/f.pdf", type: "application/pdf", bytes: PDF }]);
  });
  it("an item's picture too", async () => {
    await inventoryRepo.uploadItemImage("c", "i", new File(["x"], "image", { type: "" }), "image/webp");
    expect(wire.sent[0].type).toBe("image/webp");
  });
  it("a file that is there already (409) is the same file sent again; another refusal is not", async () => {
    const refuse = (statusCode: string, message: string, status = 400) => { wire.answer = () => new Response(JSON.stringify({ statusCode, error: message, message }), { status, headers: { "content-type": "application/json" } }); };
    const send = () => attachmentsRepo.upload("c/t/d/f.pdf", new File([PDF], "a.pdf"), "application/pdf");
    refuse("409", "The resource already exists");
    expect((await send()).ok).toBe(true);
    refuse("409", "x", 409);
    expect((await send()).ok).toBe(true);
    refuse("415", "mime type is not supported");
    expect(await send()).toMatchObject({ code: "VALIDATION_FAILED", detail: { errors: [{ field: "file", code: "type" }] } });
  });
});
