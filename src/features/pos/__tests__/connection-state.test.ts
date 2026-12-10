import { describe, expect, it } from "vitest";
import { connectionState } from "../components/connection-state";

const base = { online: true, pending: 0, parked: [] as unknown[], rejected: 0, stopped: null };

describe("the till's connection bar counts what the member's own queue waits for (N4b round 2, minor 1)", () => {
  it("a parked drawer movement alone is not waiting: online, no «يرفع»", () => {
    expect(connectionState({ ...base, pending: 1, parked: [{}] })).toEqual({ waiting: 0, tone: "online" });
  });
  it("what is waiting besides the parked ones is counted, and the tone is syncing", () => {
    expect(connectionState({ ...base, pending: 3, parked: [{}] })).toEqual({ waiting: 2, tone: "syncing" });
    expect(connectionState({ ...base, pending: 2 })).toEqual({ waiting: 2, tone: "syncing" });
  });
  it("offline keeps its tone and the same count; a rejection or a stop is still a problem", () => {
    expect(connectionState({ ...base, online: false, pending: 2, parked: [{}] })).toEqual({ waiting: 1, tone: "offline" });
    expect(connectionState({ ...base, pending: 1, parked: [{}], rejected: 1 }).tone).toBe("problem");
    expect(connectionState({ ...base, stopped: "NOT_AUTHENTICATED" }).tone).toBe("problem");
  });
  it("never negative", () => expect(connectionState({ ...base, pending: 0, parked: [{}] }).waiting).toBe(0));
});
