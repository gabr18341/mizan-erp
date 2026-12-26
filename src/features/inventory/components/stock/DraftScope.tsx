"use client";

import { useTranslations } from "next-intl";
import { useCallback, useContext, useLayoutEffect, useMemo, useRef, useState } from "react";
import type { ReactNode } from "react";
import { WarningAlert } from "@/components/ui/Alert";
import { LeaveGuard } from "@/components/ui/LeaveGuard";
import { useUiMessages } from "@/lib/hooks/useUiMessages";
import { LiveStatus } from "@/components/ui/states";
import { Ctx } from "./draft-scope-ctx";
import type { Refocus, Report } from "./draft-scope-ctx";

// The provider of the draft scope (see draft-scope-ctx.ts for what it is) and my own save's notice. The hooks are re-exported here.
export { useClearOnDateSaved, useDateRefusal, useDraftDirty, useOwnSave, useReportDateRefusal, useReportDraft } from "./draft-scope-ctx";

type Last = { version: string; current: string; saved: string } | null;

/**
 * Whether a report from a freshly keyed editor means unsaved edits were dropped: the version moved, the editor had edits
 * (what it showed differed from what was stored), and those edits are not what is stored now (after our own save they are).
 */
export function discardedEdits(last: Last, version: string, saved: string): boolean {
  return !!last && last.version !== version && last.current !== last.saved && last.current !== saved;
}

/**
 * Whether my save's confirmation still holds after a report: when the version moved, the new stored content must be what the editor
 * showed when I saved (my save); anything else came from another session, and the confirmation ends there.
 */
export function savedNoticeStays(last: Last, version: string, saved: string): boolean {
  return !last || last.version === version || last.current === saved;
}

export function DraftScope({ version, children }: { version: string; children: ReactNode }) {
  const tc = useTranslations("inventory.stock.common");
  const ui = useUiMessages();
  const [dirty, setDirty] = useState(false);
  const [discarded, setDiscarded] = useState(false);
  const [notice, setNotice] = useState<string | null>(null);
  const [refocus, setRefocus] = useState<Refocus>(null);
  const [dateRefusal, setDateRefusal] = useState<string | null>(null);
  const statusRef = useRef<HTMLParagraphElement>(null);
  const versionRef = useRef(version);
  // the version the editor's next report belongs to: layout effects run before every passive effect of the same commit
  useLayoutEffect(() => { versionRef.current = version; }, [version]);
  const last = useRef<Last>(null);
  const report = useCallback<Report>((current, saved) => {
    const d = discardedEdits(last.current, versionRef.current, saved);
    if (d) setDiscarded(true);
    else if (current !== saved) setDiscarded(false);
    // the next edit, or a version someone else saved, ends my confirmation
    if (current !== saved || !savedNoticeStays(last.current, versionRef.current, saved)) setNotice(null);
    last.current = { version: versionRef.current, current, saved };
    setDirty(current !== saved);
  }, []);
  // an editor that goes away (the draft was sent or cancelled) leaves nothing unsaved behind; `last` is kept for a remount
  const release = useCallback(() => setDirty(false), []);
  const requestRefocus = useCallback((to: Exclude<Refocus, null>) => setRefocus(to), []);
  const refocused = useCallback(() => setRefocus(null), []);
  const value = useMemo(() => ({ dirty, report, release, notice, setNotice, refocus, requestRefocus, refocused, statusRef, dateRefusal, setDateRefusal }), [dirty, report, release, notice, refocus, requestRefocus, refocused, dateRefusal]);
  return (
    <Ctx.Provider value={value}>
      <LeaveGuard when={dirty} messages={ui.leave} />
      {discarded ? <WarningAlert>{tc("editsDiscarded")}</WarningAlert> : null}
      {children}
    </Ctx.Provider>
  );
}

/** My own save's confirmation: place it next to the keyed editor, never inside it. Always mounted, so it is announced once. */
export function DraftSavedNotice() {
  const { notice, statusRef } = useContext(Ctx);
  return <LiveStatus statusRef={statusRef} focusable>{notice}</LiveStatus>;
}
