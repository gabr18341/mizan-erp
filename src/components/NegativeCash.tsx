"use client";

import { useState } from "react";
import { lazyRetry } from "@/components/ui/lazy-retry";
import { draftOf, versionOf } from "@/lib/actions/recorded-read";
import { confirmOf, negativeCash } from "@/lib/actions/negative-cash";
import type { CashConfirm, NegativeCash } from "@/lib/actions/negative-cash";
import type { ActionResult } from "@/lib/actions/result";

// rare: fetched when a payment first needs it (the first-load budget)
const NegativeCashDialog = lazyRetry(() => import("./NegativeCashDialog").then((m) => m.NegativeCashDialog));

/** The draft the refused press saved, for the second call to post that very one. */
type Draft = { id: string; version?: string };

/**
 * The warning before a payment takes a cash box or a bank account below zero, for a form that posts one. `ask(action)` is the action with
 * the question in it: refused for the balance, nothing was recorded, the dialog shows the figures, and his yes sends the same press again with
 * them (asked once more when another payment came in between). «ارجع» gives the refusal to the form, which says that nothing was recorded.
 * `onto`: where the input keeps the draft that the first press saved. The form is busy while he is asked. Place `dialog` beside the <form> and beside
 * any dialog that holds it, never inside: closing a dialog (Escape, Android's back) is told to every dialog it stands in, which would close too.
 */
export function useNegativeCash() {
  const [asked, setAsked] = useState<{ accounts: NegativeCash[]; again: boolean; answer: (yes: boolean) => void } | null>(null);
  const ask = <I extends object, T>(action: (input: I & { cashConfirm?: CashConfirm }) => Promise<ActionResult<T>>, onto: (input: I, draft: Draft) => I = (i) => i) =>
    async (input: I): Promise<ActionResult<T>> => {
      let res = await action(input);
      for (let again = false; ; again = true) {
        if (!res) return res; // no answer at all: the form's own words for it
        // «احفظ ورحّل» of a purchase answers with the draft it saved and why its posting was refused
        const kept = res.ok ? (res.data as { draftId?: string; version?: string; failed?: ActionResult<unknown> } | null) : null;
        const accounts = negativeCash(kept?.failed ?? res);
        if (!accounts) return res;
        const yes = await new Promise<boolean>((answer) => setAsked({ accounts, again, answer }));
        setAsked(null);
        if (!yes) return res;
        const id = kept?.draftId ?? draftOf(res);
        res = await action({ ...(id ? onto(input, { id, version: kept?.version ?? versionOf(res) }) : input), cashConfirm: confirmOf(accounts) });
      }
    };
  return { ask, dialog: asked ? <NegativeCashDialog accounts={asked.accounts} again={asked.again} onAnswer={asked.answer} /> : null };
}

/** Inputs that keep their draft as `id` and `version` (vouchers, expenses, journal entries). */
export const ontoId = <I extends object>(input: I, draft: Draft): I => ({ ...input, id: draft.id, version: draft.version });
