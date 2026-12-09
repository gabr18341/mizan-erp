import { describe, expect, it } from "vitest";
import { isStaleActionError } from "../stale-action";

describe("a server action of an older build (E4-I9)", () => {
  it("is told apart from a network failure", () => {
    expect(isStaleActionError(new Error('Server Action "7f3a9c" was not found on the server. \nRead more: https://nextjs.org/docs/messages/failed-to-find-server-action'))).toBe(true);
    expect(isStaleActionError(new Error("Failed to find Server Action \"7f3a9c\". This request might be from an older or newer deployment."))).toBe(true);
    expect(isStaleActionError(new TypeError("Failed to fetch"))).toBe(false);
    expect(isStaleActionError(undefined)).toBe(false);
  });
});
