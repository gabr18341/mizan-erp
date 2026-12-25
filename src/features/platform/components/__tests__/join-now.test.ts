import { describe, expect, it, vi } from "vitest";
vi.mock("client-only", () => ({}));
import { fail, ok } from "@/lib/actions/result";
import { joinNow } from "../invite/join-now";

const others = fail("VALIDATION_FAILED", { errors: [{ field: "session", code: "others" }] });
const auth = (...answers: unknown[]) => { const closeOthers = vi.fn(); for (const a of answers) closeOthers.mockResolvedValueOnce(a); closeOthers.mockResolvedValue(ok(null)); return { closeOthers } as never as { closeOthers: ReturnType<typeof vi.fn<() => Promise<never>>> }; };

describe("the last act: the other sessions out, then the door", () => {
  it("the door is not tried while they could not be closed", async () => {
    const door = vi.fn();
    expect(await joinNow(door, auth(fail("UNKNOWN")))).toBe("others");
    expect(door).not.toHaveBeenCalled();
  });
  it("one that came in between is closed by going round once more, and only once", async () => {
    const door = vi.fn().mockResolvedValueOnce(others).mockResolvedValue(ok("in"));
    const a = auth();
    expect(await joinNow(door, a)).toMatchObject({ ok: true, data: "in" });
    expect(a.closeOthers).toHaveBeenCalledTimes(2);
    expect(await joinNow(vi.fn(async () => others), auth())).toBe("others");
  });
  it("any other answer of the door is passed on", async () => {
    expect(await joinNow(vi.fn(async () => fail("NOT_FOUND")), auth())).toMatchObject({ code: "NOT_FOUND" });
    expect(await joinNow(vi.fn(async () => { throw new Error("lost"); }), auth())).toBeUndefined();
  });
});
