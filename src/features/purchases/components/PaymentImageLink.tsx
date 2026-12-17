"use client";

import { useTranslations } from "next-intl";
import { useState } from "react";
import { Button } from "@/components/ui/Button";
import { Text } from "@/components/ui/text";
import { openSupplierPaymentAttachmentAction } from "../actions";

/** «افتح صورة الإيصال» of a supplier payment: a 60-second link, made when pressed (the image is read only through the payment, RLS). */
export function PaymentImageLink({ companyId, voucherId }: { companyId: string; voucherId: string }) {
  const t = useTranslations("purchases.payments");
  const [state, setState] = useState<"idle" | "pending" | "failed">("idle");
  async function open() {
    setState("pending");
    const res = await openSupplierPaymentAttachmentAction({ companyId, voucherId }).catch(() => null);
    if (res?.ok) { window.open(res.data.url, "_blank", "noopener"); setState("idle"); } else setState("failed");
  }
  return (
    <>
      <Button type="button" variant="ghost" icon="eye" pending={state === "pending"} onClick={() => void open()}>{t("openImage")}</Button>
      {state === "failed" ? <Text variant="meta">{t("imageFailed")}</Text> : null}
    </>
  );
}
