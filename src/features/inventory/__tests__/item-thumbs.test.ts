import { expect, it, vi } from "vitest";

const bucket = vi.hoisted(() => ({ download: vi.fn() }));
vi.mock("server-only", () => ({}));
vi.mock("@/lib/supabase/server", () => ({ createServerClient: async () => ({ storage: { from: () => bucket } }) }));
import { inventoryRepo } from "../repository";

// T009: what the till is told of each picture. «Not there» is final for the till, «failed» is asked for again: a storage that is down must never read as «not there».
it.each([
  ["not found, as storage says it", { status: 400, statusCode: "404" }, "absent"],
  ["not found", { status: 404, statusCode: "NoSuchKey" }, "absent"],
  ["not this member's", { status: 400, statusCode: "403" }, "absent"],
  ["storage is down", { status: 503, statusCode: "503" }, "failed"],
  ["down behind a proxy", { status: 502 }, "failed"],
  ["too many requests", { status: 429, statusCode: "429" }, "failed"],
  ["too many, inside a 400", { status: 400, statusCode: "429" }, "failed"],
  ["took too long", { status: 544, statusCode: "544" }, "failed"],
  ["the session's token expired on the way", { status: 401, statusCode: "401" }, "failed"],
  ["no answer at all", {}, "failed"],
] as const)("%s", async (_n, error, want) => {
  bucket.download.mockImplementation(async (p: string) => (p === "good" ? { data: new Blob([new Uint8Array([1, 2, 3])]), error: null } : { data: null, error }));
  expect(await inventoryRepo.itemThumbs(["good", "bad"])).toEqual([{ path: "good", base64: "AQID" }, ...(want === "failed" ? [{ path: "bad", failed: true }] : [])]);
});
it("a download that throws is a failure", async () => {
  bucket.download.mockRejectedValue(new TypeError("fetch failed"));
  expect(await inventoryRepo.itemThumbs(["bad"])).toEqual([{ path: "bad", failed: true }]);
});
