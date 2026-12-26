import { beforeEach, describe, expect, it, vi } from "vitest";

const rq = vi.hoisted(() => ({
  invalidateQueries: vi.fn(async () => {}),
  options: undefined as undefined | { onSuccess: (r: unknown) => Promise<void> },
}));
vi.mock("@tanstack/react-query", () => ({
  useQueryClient: () => ({ invalidateQueries: rq.invalidateQueries }),
  useMutation: (o: { onSuccess: (r: unknown) => Promise<void> }) => {
    rq.options = o;
    return o;
  },
}));

vi.mock("../useErrorState", () => ({ useAttempt: () => {} })); // says a failure again: said-again.test and e2e/notifications.spec

import { useActionMutation } from "../useActionMutation";

beforeEach(() => vi.clearAllMocks());

describe("useActionMutation", () => {
  const action = async (input: { a: number }) => ({ ok: true as const, data: input.a, warnings: [] });

  it("invalidates the given keys when the result is ok", async () => {
    useActionMutation(action, { invalidate: [["a"], ["b"]] });
    await rq.options!.onSuccess({ ok: true, data: 1, warnings: [] });
    expect(rq.invalidateQueries).toHaveBeenCalledTimes(2);
    expect(rq.invalidateQueries).toHaveBeenCalledWith({ queryKey: ["a"] });
  });

  it("waits for the network as every mutation does, unless the form asks to be told at once that there is none", () => {
    useActionMutation(action);
    expect(rq.options).not.toHaveProperty("networkMode");
    useActionMutation(action, { failOffline: true });
    expect(rq.options).toMatchObject({ networkMode: "always" });
  });

  it("does not invalidate when the result is not ok", async () => {
    useActionMutation(action, { invalidate: [["a"]] });
    await rq.options!.onSuccess({ ok: false, code: "NOT_FOUND" });
    expect(rq.invalidateQueries).not.toHaveBeenCalled();
  });
});
