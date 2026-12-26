"use client";

import { useTranslations } from "next-intl";
import { useCallback, useContext, useMemo } from "react";
import type { ReactNode } from "react";
import { FixLink } from "@/components/ui/FixLink";
import { forget, push, remove } from "@/components/ui/notify-store";
import type { NoteInput, NoteKind } from "@/components/ui/notify-store";
import type { ActionResult } from "@/lib/actions/result";
import { FixBack, FixScope } from "@/lib/nav/fix-scope";

/** The notes are drawn above the shell: an action keeps the company, the member's flags and the way back of the screen that raised it. */
export function useInScope(): (action: ReactNode) => ReactNode {
  const scope = useContext(FixScope);
  const back = useContext(FixBack);
  return useCallback(function inScope(action: ReactNode) {
    return action ? <FixScope.Provider value={scope}><FixBack.Provider value={back}>{action}</FixBack.Provider></FixScope.Provider> : undefined;
  }, [scope, back]);
}

export type NotifyMore = Omit<NoteInput, "kind" | "text" | "bound"> & { /** the server's refusal: its fix action comes with it */ refusal?: ActionResult<unknown> | null };

/**
 * The one door to the notification centre (T014-2): what an operation did (`success`, green, goes by itself), what to check after it
 * (`warning`, orange, stays; several = one note with a `list`), and a refusal said at the moment of the answer (`error`, red, stays). A
 * refusal kept in the form's state is drawn by ErrorAlert instead. `text` is a sentence from i18n. Call it before router.push: the note reaches the next page.
 */
export function useNotify() {
  const inScope = useInScope();
  const te = useTranslations("errors");
  const tn = useTranslations("common.notes");
  return useMemo(() => {
    const say = (kind: NoteKind) => (text: string, { refusal, action, ...more }: NotifyMore = {}) =>
      push({ ...more, kind, text, action: inScope(action ?? (refusal ? <FixLink refusal={refusal} /> : undefined)) });
    return {
      success: say("success"), warning: say("warning"), error: say("error"), dismiss: remove,
      /** what to check after an operation: nothing for none, the sentence for one, one note with a line for each when there are several */
      warnings: (list: readonly string[], more: NotifyMore = {}) => {
        const each = [...new Set(list)];
        if (each.length) say("warning")(each.length > 1 ? tn("check") : each[0], { ...more, list: each.length > 1 ? each : undefined });
      },
      /** «حُفظ», or, when the server had this very record already (`again`), «مسجّل من قبل ولم يُسجَّل مرة أخرى», which stays. One takes the other's place. */
      saved: (text: string, again: boolean, more: NotifyMore = {}) =>
        (again ? say("warning")(te("recorded.before"), { key: "saved", ...more }) : say("success")(text, { key: "saved", ...more })),
    };
  }, [inScope, te, tn]);
}

/** Signed out: nothing of this member is left on the screen or in the tab. */
export const forgetNotes = forget;
