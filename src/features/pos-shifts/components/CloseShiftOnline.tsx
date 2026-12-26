"use client";

import { useTranslations } from "next-intl";
import { useState } from "react";
import type { FormEvent } from "react";
import { Button } from "@/components/ui/Button";
import { Form } from "@/components/ui/Form";
import { TextInput } from "@/components/ui/inputs";
import { Stack } from "@/components/ui/layout";
import { Text } from "@/components/ui/text";
import { parseAmountInput } from "@/lib/money/parse";
import { ConfirmDialog } from "@/components/ui/dialogs";
import { useErrorState } from "@/lib/hooks/useErrorState";
import { useNotify } from "@/lib/hooks/useNotify";
import { closeShiftOnlineAction } from "../actions";
import { closeErrorKey } from "../model";

/**
 * A branch supervisor closes a shift its cashier left open on a device (O41: nobody else may close it on that device). The drawer is
 * counted here; the over / short stays on the shift (its cashier held the drawer) and the supervisor is recorded as the closer. The till
 * learns it at its next contact and asks its cashier to open a new shift.
 */
export function CloseShiftOnline({ companyId, shiftId }: { companyId: string; shiftId: string }) {
  const t = useTranslations("sales.posShifts.close");
  const c = useTranslations("common");
  const notify = useNotify();
  const [counted, setCounted] = useState("");
  const [error, setError] = useErrorState<string | null>(null);
  const [pending, setPending] = useState(false);
  const [confirm, setConfirm] = useState(false);

  async function submit(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    const v = parseAmountInput(counted);
    if (v === null || v === "" || v.startsWith("-") || !/^[0-9]{1,12}(\.[0-9]{1,2})?$/.test(v)) return setError(t("errors.counted"));
    setError(null);
    setConfirm(true);
  }
  async function close() {
    setPending(true);
    try {
      const res = await closeShiftOnlineAction({ companyId, shiftId, counted: parseAmountInput(counted) ?? "" });
      if (res.ok) notify.success(t("done"));
      else setError(t(`errors.${closeErrorKey(res)}`));
    } catch {
      setError(t("errors.other"));
    } finally {
      setPending(false);
      setConfirm(false);
    }
  }

  return (
    <Stack>
      <Text>{t("hint")}</Text>
      <Form onSubmit={submit}>
        <TextInput label={t("counted")} inputMode="decimal" dir="ltr" value={counted} onChange={(e) => { setCounted(e.target.value); setConfirm(false); }}
          error={error ?? undefined} />
        <Button type="submit" variant="primary" pending={pending}>{t("button")}</Button>
      </Form>
      <ConfirmDialog open={confirm} title={t("button")} tone="warning" onClose={() => setConfirm(false)} onConfirm={() => void close()} confirmLabel={t("confirmButton")} cancelLabel={c("cancel")} pending={pending}>
        <Text>{t("confirm")}</Text>
      </ConfirmDialog>
    </Stack>
  );
}
