import { describe, expect, it } from "vitest";
import { ATTACHMENT_BODY_LIMIT_BYTES, ATTACHMENT_MAX_BYTES, attachmentProblem } from "../attachment";
import { SYNC_MAX_BYTES } from "@/pos/protocol";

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
