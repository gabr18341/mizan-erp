"use client";

import { useTranslations } from "next-intl";
import { useRouter } from "next/navigation";
import { useState } from "react";
import { Banner } from "@/components/ui/Banner";
import { Button } from "@/components/ui/Button";
import { dropSales } from "@/features/sales/components/sale-stash-drop";
import { leaveByDocument } from "@/lib/actions/two-step";
import { useActionForm } from "@/lib/hooks/useActionForm";
import { useActionMutation } from "@/lib/hooks/useActionMutation";
import { forgetTillSession } from "@/lib/pos/till-session";
import { acceptInviteAction, logoutAction } from "../actions";
import { inviteLoginHref, isNoOpenInvite } from "./invite-model";

export function InviteAccept({ token }: { token: string }) {
  const t = useTranslations();
  const router = useRouter();
  const form = useActionForm(acceptInviteAction);
  const logout = useActionMutation(logoutAction);
  const [done, setDone] = useState(false);

  return (
    <div className="mz-stack">
      {form.result && !form.result.ok ? (
        <Banner tone="error">{isNoOpenInvite(form.result.code) ? t("invite.invalid") : form.error}</Banner>
      ) : null}
      <Button
        variant="primary"
        block
        disabled={form.pending || done}
        onClick={async () => {
          const res = await form.submit({ token });
          if (res?.ok) {
            setDone(true);
            router.replace(`/${(res.data as { company_id: string }).company_id}`); // branch-free: a company just joined
          }
        }}
      >
        {t("invite.accept")}
      </Button>
      {/* Sign out, then sign in again and come back to this invite (the same steps as the shell's sign-out). */}
      <Button
        block
        icon="logout"
        data-testid="invite-switch-account"
        disabled={form.pending || done}
        pending={logout.isPending}
        onClick={async () => {
          const res = await logout.mutateAsync(undefined).catch(() => null);
          if (res?.ok) {
            dropSales(window.sessionStorage);
            forgetTillSession(window.localStorage);
            leaveByDocument(inviteLoginHref(token), window.location);
          }
        }}
      >
        {t("invite.switchAccount")}
      </Button>
      {logout.isError || (logout.data && !logout.data.ok) ? <Banner tone="error">{t("shell.logoutFailed")}</Banner> : null}
    </div>
  );
}
