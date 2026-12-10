"use client";

import { useRouter } from "next/navigation";
import { useEffect, useRef, useState, useSyncExternalStore } from "react";
import { createPortal } from "react-dom";
import { Button } from "./Button";
import { Dialog } from "./Dialog";
import { Row, Stack } from "./layout";
import { Text } from "./text";
import { leaveTarget } from "./leave-guard-model";

export type LeaveMessages = { title: string; body: string; stay: string; leave: string; close: string };

/**
 * Warns before an edited, unsaved form is left (I3). `when` is true while the form holds edits that are not saved (and no save is
 * under way). Closing or reloading the tab asks through the browser (`beforeunload`; its text is the browser's own). A click on any
 * link of the app (back link, page trail, side menu, drawer, a card) is held and asked about in the app's own dialog; "leave" then
 * goes where the link went. The browser's own back button cannot be held by the router and is not covered.
 */
export function LeaveGuard({ when, messages }: { when: boolean; messages: LeaveMessages }) {
  const router = useRouter();
  const [target, setTarget] = useState<string | null>(null);
  const on = useRef(when);
  useEffect(() => { on.current = when; });

  useEffect(() => {
    if (!when) return;
    const beforeUnload = (e: BeforeUnloadEvent) => { e.preventDefault(); e.returnValue = ""; };
    window.addEventListener("beforeunload", beforeUnload);
    // capture phase on the document runs before the router's own handler of the link
    const onClick = (e: MouseEvent) => {
      if (!on.current || !(e.target instanceof Element)) return;
      const a = e.target.closest("a[href]");
      if (!(a instanceof HTMLAnchorElement)) return;
      const to = leaveTarget(e, { href: a.href, target: a.target, download: a.hasAttribute("download") }, window.location.href);
      if (to === null) return;
      e.preventDefault();
      e.stopPropagation();
      setTarget(to);
    };
    document.addEventListener("click", onClick, true);
    return () => {
      window.removeEventListener("beforeunload", beforeUnload);
      document.removeEventListener("click", onClick, true);
    };
  }, [when]);

  // The dialog lives in <body>, outside the page: from the phone drawer the page (<main>) is `inert`, and a modal inside an inert subtree
  // stays inert in the top layer (its buttons could not be pressed). The drawer stays open behind it; "leave" changes the route, which closes it.
  const mounted = useSyncExternalStore(() => () => {}, () => true, () => false);
  if (!mounted) return null;
  return createPortal(
    <Dialog open={target !== null} onClose={() => setTarget(null)} title={messages.title} closeLabel={messages.close}>
      <Stack>
        <Text>{messages.body}</Text>
        <Row>
          <Button variant="danger" onClick={() => { const to = target; setTarget(null); if (to) router.push(to); }}>{messages.leave}</Button>
          <Button onClick={() => setTarget(null)}>{messages.stay}</Button>
        </Row>
      </Stack>
    </Dialog>,
    document.body,
  );
}
