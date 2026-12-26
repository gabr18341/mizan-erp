// Paying a supplier more than he is owed (supplier_payment_post, 20270128000001): what the refusal asks about. No server code here: the form reads it.
import type { ActionResult } from "@/lib/actions/result";
import { parseUnits, roundDiv, unitsToFixed } from "@/lib/money/decimal-text";
import type { Currency } from "@/types/purchases";

/** What we owe him, what is paid (an earned discount in it) and what is above the debt, in the payment's currency (decimal texts). */
export type Surplus = { owed: string; paid: string; surplus: string; currency: Currency };

/** The surplus a refusal asks about; null for any other answer (or one that refuses something else as well). */
export function surplusOf(res: ActionResult<unknown> | undefined): Surplus | null {
  if (!res || res.ok || res.code !== "VALIDATION_FAILED") return null;
  const errors = (res.detail as { errors?: Record<string, unknown>[] } | undefined)?.errors;
  const e = Array.isArray(errors) && errors.length === 1 ? errors[0] : null;
  if (e?.code !== "exceeds_owed" || typeof e.owed !== "number" || typeof e.surplus !== "number") return null;
  const [owed, exact] = [parseUnits(String(e.owed), 4), parseUnits(String(e.surplus), 4)];
  if (owed === null || exact === null) return null;
  // dollars settled by pounds have four decimals, the yes has two: rounded up, so that it covers the surplus (a rounding down would be asked about for ever)
  const surplus = (exact + BigInt(99)) / BigInt(100);
  const paid = roundDiv(owed + exact, BigInt(100));
  return { owed: unitsToFixed(paid - surplus, 2), paid: unitsToFixed(paid, 2), surplus: unitsToFixed(surplus, 2), currency: e.currency === "USD" ? "USD" : "SDG" };
}

/** `send` with the question in it: a yes sends the same press again with the surplus he was shown, and a larger one by then is asked about again. */
export const askSurplus = <I extends object, T>(send: (input: I & { confirmSurplus?: string }) => Promise<ActionResult<T>>, ask: (s: Surplus, again: boolean) => Promise<boolean>) =>
  async (input: I): Promise<ActionResult<T>> => {
    let res = await send(input);
    for (let again = false, s = surplusOf(res); s; again = true, s = surplusOf(res)) {
      if (!(await ask(s, again))) return res;
      res = await send({ ...input, confirmSurplus: s.surplus });
    }
    return res;
  };
