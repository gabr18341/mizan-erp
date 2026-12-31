"use client";

import { useTranslations } from "next-intl";
import { useEffect, useState } from "react";
import { Button } from "@/components/ui/Button";
import { Dialog } from "@/components/ui/Dialog";
import { Stack } from "@/components/ui/layout";
import { Text } from "@/components/ui/text";
import { closedHref } from "@/lib/actions/closed-session";

/**
 * T010: this press was refused, what was typed is still on the page behind, and the sign-in opens in a new tab. When he comes back signed in the dialog says that he may
 * press again. A press refused in the meantime opens it anew. It does not say that nothing was saved: an earlier press, whose answer was lost, may have been recorded.
 * PX-1: it asks about the session as soon as it opens: the answer to the press could not clear the dead session (proxy.ts), the answer to this question does.
 */
export function ClosedSessionDialog({ onClose }: { onClose: () => void }) {
  const t = useTranslations("closedSession");
  const [back, setBack] = useState(false);
  useEffect(() => {
    const look = async () => {
      if (document.visibilityState !== "visible") return;
      const res = await fetch("/api/pos/session", { credentials: "same-origin", cache: "no-store" }).catch(() => null);
      if (res?.ok) setBack(true);
    };
    void look();
    document.addEventListener("visibilitychange", look);
    window.addEventListener("focus", look);
    return () => { document.removeEventListener("visibilitychange", look); window.removeEventListener("focus", look); };
  }, []);
  return (
    <Dialog open onClose={onClose} title={t(back ? "backTitle" : "title")} closeLabel={t("stay")} tone={back ? "success" : "warning"} closeButton={false}>
      <Stack>
        <Text>{t(back ? "backText" : "text")}</Text>
        {back ? <Button variant="primary" block onClick={onClose}>{t("goOn")}</Button> : (
          <>
            <Button variant="primary" block onClick={() => window.open(closedHref("/"), "_blank", "noopener")}>{t("signIn")}</Button>
            <Button block onClick={onClose}>{t("stay")}</Button>
          </>
        )}
      </Stack>
    </Dialog>
  );
}
