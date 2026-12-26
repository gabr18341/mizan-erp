"use client";

import { useTranslations } from "next-intl";
import { useState } from "react";
import { Button } from "@/components/ui/Button";
import { ErrorAlert } from "@/components/ui/Alert";
import { useErrorState } from "@/lib/hooks/useErrorState";
import { openSupplierPaymentAttachmentAction } from "../actions";

/** «افتح صورة الإيصال» of a supplier payment: a 60-second link, made when pressed (the image is read only through the payment, RLS). */
export function PaymentImageLink({ companyId, voucherId }: { companyId: string; voucherId: string }) {
  const t = useTranslations("purchases.payments");
  const [pending, setPending] = useState(false);
  const [failed, setFailed] = useErrorState(false);
  async function open() {
    setPending(true);
    setFailed(false);
    const res = await openSupplierPaymentAttachmentAction({ companyId, voucherId }).catch(() => null);
    setPending(false);
    if (res?.ok) window.open(res.data.url, "_blank", "noopener"); else setFailed(true);
  }
  return (
    <>
      <Button type="button" variant="ghost" icon="eye" pending={pending} onClick={() => void open()}>{t("openImage")}</Button>
      <ErrorAlert error={failed ? t("imageFailed") : null} />
    </>
  );
}
