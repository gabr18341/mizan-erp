"use client";

import { useTranslations } from "next-intl";
import { Button } from "@/components/ui/Button";
import { Text } from "@/components/ui/text";
import type { PhoneFix } from "./customer-links";

/**
 * Why a WhatsApp button is off (no phone, or not a Sudanese mobile), with the way to fix it (nav round N1): the link to the customer's
 * phone or WhatsApp field (the one the message goes to) and back, who can add it, or, for the cash customer, that a phone belongs to a named customer only. Nothing when the phone
 * is fine. Without `fix` it says the reason only (as before).
 */
export function PhoneHint({ state, fix }: { state: "ok" | "missing" | "invalid"; fix?: PhoneFix }) {
  const t = useTranslations("sales.share");
  if (state === "ok") return null;
  const wa = fix && "field" in fix && fix.field === "whatsapp";
  if (fix?.kind === "cash") return <Text variant="meta">{t("cashNoPhone")}</Text>;
  return (
    <>
      <Text variant="meta">{state === "missing" ? t("noPhone") : t(wa ? "badWhatsapp" : "badPhone")}{fix?.kind === "none" ? ` ${t("phoneWho")}` : ""}</Text>
      {fix?.kind === "edit" ? <Button variant="ghost" icon="user" href={fix.href}>{state === "missing" ? t("addPhone") : t(wa ? "fixWhatsapp" : "fixPhone")}</Button> : null}
    </>
  );
}
