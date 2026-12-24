import type { z } from "zod";
import { actionResponse } from "./http";
import { fail, validationFailed } from "./result";
import type { ActionResult } from "./result";
import { sameOrigin } from "./same-origin";

/**
 * The POST of a route that takes what postForm sends (a form, or a flat JSON object): this site's own pages only, not more than `maxBytes`, then the order of every
 * server action (TRD 08 §2): zod first, then the session, then one service call.
 */
export async function formRoute<S extends z.ZodType, T>(request: Request, o: { schema: S; maxBytes: number; userId: () => Promise<string | null>; call: (data: z.output<S>) => Promise<ActionResult<T>> }): Promise<Response> {
  if (!sameOrigin(request)) return actionResponse(fail("INSUFFICIENT_PERMISSION"));
  if (Number(request.headers.get("content-length") ?? 0) > o.maxBytes) return actionResponse(fail("VALIDATION_FAILED", { errors: [{ field: "file", code: "size" }] }));
  const json = (request.headers.get("content-type") ?? "").startsWith("application/json");
  const input: unknown = await (json ? request.json() : request.formData().then((f) => Object.fromEntries(f))).catch(() => null);
  const parsed = o.schema.safeParse(input);
  if (!parsed.success) return actionResponse(validationFailed(parsed.error));
  if (!(await o.userId())) return actionResponse(fail("NOT_AUTHENTICATED"));
  return actionResponse(await o.call(parsed.data));
}
