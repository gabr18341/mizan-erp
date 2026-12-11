import { describe, expect, it, vi } from "vitest";
import { fail, ok, toActionError } from "@/lib/actions/result";
import { ATTACHMENT_BODY_LIMIT_BYTES, ATTACHMENT_MAX_BYTES, attachmentProblem, signFailure } from "../attachment";
import type { SalesRepo } from "../repository";
import { attachmentOpenSchema } from "../schemas";
import { makeSalesService } from "../service";
import { SYNC_MAX_BYTES } from "@/pos/protocol";

vi.mock("../repository", () => ({ salesRepo: {} }));

const MB = 1024 * 1024;

describe("payment receipt image size (final wave S1)", () => {
  it("accepts up to 4 MB and refuses more, empty files and other types", () => {
    expect(ATTACHMENT_MAX_BYTES).toBe(4 * MB);
    expect(attachmentProblem({ size: 4 * MB, type: "image/jpeg" })).toBeNull();
    expect(attachmentProblem({ size: 4 * MB + 1, type: "image/jpeg" })).toBe("size");
    expect(attachmentProblem({ size: 5 * MB, type: "image/png" })).toBe("size");
    expect(attachmentProblem({ size: 0, type: "image/png" })).toBe("size");
    expect(attachmentProblem({ size: 10, type: "image/gif" })).toBe("type");
  });

  it("the Server Action body limit fits the file and stays under Vercel's 4.5 MB", () => {
    expect(ATTACHMENT_BODY_LIMIT_BYTES).toBeGreaterThan(ATTACHMENT_MAX_BYTES);
    expect(ATTACHMENT_BODY_LIMIT_BYTES).toBeLessThan(4.5 * MB);
  });

  // The body limit was raised for the image and applies to every Server Action, the POS upload included: the transport no longer holds
  // a sync batch to 1 MB. What protects the POS upload is its own cap, enforced by syncPosBatchAction (review M1, tested in
  // features/pos/__tests__/pos.test.ts); here: a batch the device may send always fits the body limit, with room for the envelope.
  it("a full POS sync batch (SYNC_MAX_BYTES) fits the Server Action body limit with room for its envelope", () => {
    expect(SYNC_MAX_BYTES).toBeLessThan(ATTACHMENT_BODY_LIMIT_BYTES / 2);
  });
});

// T004 follow-ups Task 5: «افتح الصورة». The path is read under the caller's RLS, the link is signed with the caller's session; NOT_FOUND means
// "no row, no image, or the storage refused" (one answer, so another branch learns nothing), anything else is UNKNOWN.
describe("opening a stored receipt image (service, repository mocked)", () => {
  const pay = { kind: "payment", documentId: "d", lineNo: 1 } as const;
  const repo = (over: Partial<SalesRepo>) => ({ ...over }) as SalesRepo;

  it("a row with an image: the 60-second link, signed from that path only", async () => {
    const signAttachment = vi.fn().mockResolvedValue(ok({ url: "https://s/x?token=t" }));
    const svc = makeSalesService(repo({ attachmentPath: vi.fn().mockResolvedValue(ok("c/i.png")), signAttachment }));
    expect(await svc.openAttachment("c", pay)).toEqual(ok({ url: "https://s/x?token=t" }));
    expect(signAttachment).toHaveBeenCalledWith("c/i.png");
  });

  it("no row (RLS hides another branch's) or no path: NOT_FOUND, and nothing is signed", async () => {
    const signAttachment = vi.fn();
    for (const found of [null, ""]) {
      const svc = makeSalesService(repo({ attachmentPath: vi.fn().mockResolvedValue(ok(found)), signAttachment }));
      expect(await svc.openAttachment("c", { kind: "receipt", voucherId: "v" })).toEqual(fail("NOT_FOUND"));
    }
    expect(signAttachment).not.toHaveBeenCalled();
  });

  it("the storage policy refused: NOT_FOUND; the read failing or storage down: UNKNOWN (the generic read error)", async () => {
    const path = vi.fn().mockResolvedValue(ok("c/i.png"));
    expect(await makeSalesService(repo({ attachmentPath: path, signAttachment: vi.fn().mockResolvedValue(fail("NOT_FOUND")) })).openAttachment("c", pay)).toEqual(fail("NOT_FOUND"));
    expect(await makeSalesService(repo({ attachmentPath: path, signAttachment: vi.fn().mockResolvedValue(fail("UNKNOWN")) })).openAttachment("c", pay)).toEqual(fail("UNKNOWN"));
    expect(await makeSalesService(repo({ attachmentPath: vi.fn().mockResolvedValue(fail("UNKNOWN")), signAttachment: vi.fn() })).openAttachment("c", pay)).toEqual(fail("UNKNOWN"));
  });
});

describe("signFailure: which storage errors mean «not available»", () => {
  it("404, 400 and «Object not found» are not_found; a server error or a network failure is failed", () => {
    expect(signFailure({ message: "Object not found", statusCode: "404" })).toBe("not_found");
    expect(signFailure({ message: "x", status: 400 })).toBe("not_found");
    expect(signFailure({ message: "The resource was Not Found" })).toBe("not_found");
    expect(signFailure({ message: "boom", statusCode: "500" })).toBe("failed");
    expect(signFailure({ message: "fetch failed" })).toBe("failed");
  });

  it("the codes the screen relies on go through toActionError unchanged (no new code was added)", () => {
    expect(toActionError({ message: "NOT_FOUND" }).code).toBe("NOT_FOUND");
    expect(toActionError({ message: "UNKNOWN" }).code).toBe("UNKNOWN");
  });
});

describe("the action's input", () => {
  const id = "11111111-1111-4111-8111-111111111111";
  it("accepts a payment line or a receipt, and refuses anything else", () => {
    expect(attachmentOpenSchema.safeParse({ companyId: id, ref: { kind: "payment", documentId: id, lineNo: 2 } }).success).toBe(true);
    expect(attachmentOpenSchema.safeParse({ companyId: id, ref: { kind: "receipt", voucherId: id } }).success).toBe(true);
    expect(attachmentOpenSchema.safeParse({ companyId: id, ref: { kind: "path", path: "a/b.png" } }).success).toBe(false);
    expect(attachmentOpenSchema.safeParse({ companyId: id, ref: { kind: "payment", documentId: id, lineNo: 0 } }).success).toBe(false);
  });
});
