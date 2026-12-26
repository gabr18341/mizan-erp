"use client";

import { useTranslations } from "next-intl";
import { Banner } from "@/components/ui/Banner";
import { Button } from "@/components/ui/Button";
import { forget } from "@/components/ui/notify-store";
import { Stack } from "@/components/ui/layout";
import { dropSales } from "@/features/sales/components/sale-stash-drop";
import { leaveByDocument } from "@/lib/actions/two-step";
import { useActionMutation } from "@/lib/hooks/useActionMutation";
import { forgetTillSession } from "@/lib/pos/till-session";
import { logoutAction } from "../actions";

/** Sign-out on the platform admin page (it has no app shell): the same steps as the shell's button. */
export function AdminSignOut() {
  const t = useTranslations();
  const logout = useActionMutation(logoutAction);
  return (
    <Stack>
      <Button type="button" icon="logout" pending={logout.isPending} data-testid="admin-logout" onClick={async () => {
        // Leave only once signOut succeeded; otherwise stay and say so.
        const res = await logout.mutateAsync(undefined).catch(() => null);
        if (res?.ok) {
          dropSales(window.sessionStorage);
          forget();
          forgetTillSession(window.localStorage);
          // a document load, not the router: its cache may hold this session's redirects for the next account
          leaveByDocument("/login", window.location);
        }
      }}>{t("auth.logout")}</Button>
      {logout.isError || (logout.data && !logout.data.ok) ? <Banner tone="error">{t("shell.logoutFailed")}</Banner> : null}
    </Stack>
  );
}
