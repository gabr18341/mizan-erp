"use client";

import { useTranslations } from "next-intl";
import { useEffect, useState } from "react";
import { Button } from "@/components/ui/Button";
import { Dialog } from "@/components/ui/Dialog";
import { Stack } from "@/components/ui/layout";
import { Text } from "@/components/ui/text";
import { closedHref } from "@/lib/actions/closed-session";

/**
 * T010: nothing was saved, what was typed is still on the page behind, and the sign-in opens in a new tab. When he comes back signed in the dialog says that he may
 * press save again. A press refused in the meantime opens it anew. `maybeSaved`: an earlier press of the form has no answer yet, so it is not said that nothing was saved.
 */
export function ClosedSessionDialog({ maybeSaved = false, onClose }: { maybeSaved?: boolean; onClose: () => void }) {
  const t = useTranslations("closedSession");
  const [back, setBack] = useState(false);
  useEffect(() => {
    const look = async () => {
      if (document.visibilityState !== "visible") return;
      const res = await fetch("/api/pos/session", { credentials: "same-origin", cache: "no-store" }).catch(() => null);
      if (res?.ok) setBack(true);
    };
    document.addEventListener("visibilitychange", look);
    window.addEventListener("focus", look);
    return () => { document.removeEventListener("visibilitychange", look); window.removeEventListener("focus", look); };
  }, []);
  return (
    <Dialog open onClose={onClose} title={t(back ? "backTitle" : "title")} closeLabel={t("stay")} tone={back ? "success" : "warning"} closeButton={false}>
      <Stack>
        <Text>{t(back ? "backText" : maybeSaved ? "textMaybe" : "text")}</Text>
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
