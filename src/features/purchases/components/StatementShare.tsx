"use client";

import { useTranslations } from "next-intl";
import { Alert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { Actions } from "@/components/ui/layout";
import { phoneState, whatsappLink } from "@/lib/whatsapp";
import { statementText } from "../purchase-model";

/**
 * «أرسل الكشف على واتساب» (P32): the supplier's balance as a plain TEXT message (owner rule: never a public link of a statement), with the
 * last movements. A supplier without a usable phone: «أضف الهاتف» on his card and back here.
 */
export function StatementShare({ phone, title, lines, balance, phoneHref }: { phone: string | null; title: string; lines: string[]; balance: string; phoneHref: string | null }) {
  const t = useTranslations("purchases.statement");
  const state = phoneState(phone);
  const link = state === "ok" ? whatsappLink(phone, statementText({ title, lines, balance })) : null;
  return (
    <>
      {state !== "ok" ? (
        <Alert tone="warning" action={phoneHref ? <Button variant="ghost" href={phoneHref}>{t("addPhone")}</Button> : undefined}>
          {state === "missing" ? t("noPhone") : t("badPhone")}{phoneHref ? "" : ` ${t("phoneWho")}`}
        </Alert>
      ) : null}
      <Actions>
        <Button type="button" icon="message" disabled={!link} onClick={() => { if (link) window.open(link, "_blank", "noopener"); }}>{t("send")}</Button>
      </Actions>
    </>
  );
}
