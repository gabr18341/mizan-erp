"use client";

import { useTranslations } from "next-intl";
import { useCallback, useContext, useMemo } from "react";
import type { ReactNode } from "react";
import { FixLink } from "@/components/ui/FixLink";
import { forget, push, remove } from "@/components/ui/notify-store";
import type { NoteDoc, NoteInput, NoteKind } from "@/components/ui/notify-store";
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

/** A record with no page of its own: said by its name or number. */
export const byName = (label: string): NoteDoc => ({ id: label, label });
/** The document whose page this is. */
export const ofThisPage = (id: string, label: string): NoteDoc => ({ id, label, href: typeof window === "undefined" ? undefined : window.location.pathname + window.location.search });

/** which document an orange note is about; `null` for what is no document's matter (a setting, a member) */
export type About = NoteDoc | null;
export type { NoteDoc };

/**
 * The one door to the notification centre (T014-2): what an operation did (`success`, green, goes by itself), what to check after it
 * (`warning`, orange, stays; several = one note with a list), and a refusal said at the moment of the answer (`error`, red, stays). A
 * refusal kept in the form's state is drawn by ErrorAlert instead. `text` is a sentence from i18n. Call it before router.push: the note reaches the next page.
 * An orange note crosses to other pages, so it says its document and is kept per document and operation: only a newer answer about the same two takes its place.
 */
export function useNotify() {
  const inScope = useInScope();
  const te = useTranslations("errors");
  const tn = useTranslations("common.notes");
  return useMemo(() => {
    const say = (kind: NoteKind) => (text: string, { refusal, action, ...more }: NotifyMore = {}) =>
      push({ ...more, kind, text, action: inScope(action ?? (refusal ? <FixLink refusal={refusal} /> : undefined)) });
    const warning = (text: string, doc: About, { op, list, ...more }: NotifyMore & { /** what was done to it, when one document has several */ op?: string } = {}) =>
      say("warning")(text, { key: doc ? `${op ?? "said"}:${doc.id}` : undefined, list, ...more, doc: doc ?? undefined });
    return {
      success: say("success"), error: say("error"), dismiss: remove, warning,
      /** what to check after an operation: nothing for none, the sentence for one, one note with a line for each when there are several */
      warnings: (list: readonly string[], doc: About, more: NotifyMore & { op: string }) => {
        const each = [...new Set(list)];
        if (each.length) warning(each.length > 1 ? tn("check") : each[0], doc, { ...more, list: each.length > 1 ? each : undefined });
      },
      /** «حُفظ», or, when the server had this very record already (`again`), «مسجّل من قبل ولم يُسجَّل مرة أخرى», which stays and says which record. */
      saved: (text: string, again: boolean, doc: About, more: NotifyMore = {}) => {
        if (again) return warning(te("recorded.before"), doc, { op: "before", ...more });
        if (doc) remove(`before:${doc.id}`); // recorded now: what was said of an earlier press on this record is over
        return say("success")(text, more);
      },
    };
  }, [inScope, te, tn]);
}

/** Signed out: nothing of this member is left on the screen or in the tab. */
export const forgetNotes = forget;
