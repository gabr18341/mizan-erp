"use client";

import { useTranslations } from "next-intl";
import { useEffect, useState } from "react";
import { Button } from "@/components/ui/Button";
import { Dialog } from "@/components/ui/Dialog";
import { Stack } from "@/components/ui/layout";
import { Text } from "@/components/ui/text";
import { closedHref } from "@/lib/actions/closed-session";
import { ASK_WITHIN, sessionAsk } from "@/lib/actions/session-ask";

/**
 * T010: the session is over, what was typed is still on the page behind, and the sign-in opens in a new tab. When he comes back signed in the dialog says that he may
 * press again. A press refused in the meantime opens it anew. It does not say that nothing was saved: an earlier press, whose answer was lost, may have been recorded.
 * `maybeSaved`: the form knows of such a press, and it is said (T013). Nor does it speak of a press: a page the person came back to opens it too (useFocusRefresh.ts).
 * PX-1: it asks about the session as soon as it opens: the answer to the press could not clear the dead session (proxy.ts), the answer to this question does.
 * It is cut when he leaves for another tab, there to sign in (session-ask.ts). `lost`: the page was drawn again without a session, so what was typed may be gone;
 * an earlier press that may have been recorded is said there too (PX-11).
 */
export function ClosedSessionDialog({ onClose, lost = false, maybeSaved = false }: { onClose: () => void; lost?: boolean; maybeSaved?: boolean }) {
  const t = useTranslations("closedSession");
  const [back, setBack] = useState(false);
  const [session] = useState(() => sessionAsk());
  useEffect(() => {
    const look = async (within?: number) => {
      if (document.visibilityState !== "visible") return session.drop();
      if (await session.ask(within)) setBack(true);
    };
    const again = () => void look();
    void look(ASK_WITHIN);
    document.addEventListener("visibilitychange", again);
    window.addEventListener("focus", again);
    return () => { session.drop(); document.removeEventListener("visibilitychange", again); window.removeEventListener("focus", again); };
  }, [session]);
  const signIn = () => {
    session.drop();
    window.open(closedHref("/"), "_blank", "noopener");
  };
  return (
    <Dialog open onClose={onClose} title={t(back ? "backTitle" : "title")} closeLabel={t("stay")} tone={back ? "success" : "warning"} closeButton={false}>
      <Stack>
        <Text>{t(back ? (lost ? (maybeSaved ? "backLostMaybe" : "backLost") : "backText") : lost ? (maybeSaved ? "lostMaybe" : "lost") : maybeSaved ? "textMaybe" : "text")}</Text>
        {back ? <Button variant="primary" block onClick={onClose}>{t("goOn")}</Button> : (
          <>
            <Button variant="primary" block onClick={signIn}>{t("signIn")}</Button>
            <Button block onClick={onClose}>{t("stay")}</Button>
          </>
        )}
      </Stack>
    </Dialog>
  );
}
