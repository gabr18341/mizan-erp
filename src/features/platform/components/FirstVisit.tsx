"use client";

import { useTranslations } from "next-intl";
import { useEffect, useState } from "react";
import { Banner } from "@/components/ui/Banner";
import { Button } from "@/components/ui/Button";
import { firstSeenAction } from "../actions";
import { JOINED_KEY } from "./invite/invite-steps";

const joinedHere = () => {
  try { return sessionStorage.getItem(JOINED_KEY) === "1"; } catch { return false; }
};

/**
 * Drawn once in a member's life (T010): the shell's permissions read says that he accepted an invitation and has not opened the company yet. From an
 * effect, so that a page only fetched ahead of a click does not count as a visit. A call that is lost is made again by his next page.
 * In the tab that joined it says one line: the password of this account is now the one he has just chosen.
 */
export function FirstVisit({ companyId }: { companyId: string }) {
  const t = useTranslations("invite");
  const [joined, setJoined] = useState(false);
  useEffect(() => {
    void firstSeenAction({ companyId }).catch(() => undefined);
    // eslint-disable-next-line react-hooks/set-state-in-effect -- what this tab remembers is known only in the browser
    if (joinedHere()) setJoined(true);
  }, [companyId]);
  if (!joined) return null;
  return <Banner tone="success" action={<Button onClick={() => { sessionStorage.removeItem(JOINED_KEY); setJoined(false); }}>{t("joinedOk")}</Button>}>{t("joined")}</Banner>;
}
