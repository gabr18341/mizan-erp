"use client";

import { useTranslations } from "next-intl";
import { ErrorAlert } from "@/components/ui/Alert";
import { Banner } from "@/components/ui/Banner";
import { Button } from "@/components/ui/Button";
import { Dialog } from "@/components/ui/Dialog";
import { Stack } from "@/components/ui/layout";
import { Text } from "@/components/ui/text";
import { logoutAction, logoutEverywhereAction } from "@/features/platform/actions";
import { useActionMutation } from "@/lib/hooks/useActionMutation";

/** «اخرج» (T010): this device, or every device of the account, each with its one sentence. `onOut`: after the server has done it. */
export function SignOutDialog({ onClose, onOut }: { onClose: () => void; onOut: () => void }) {
  const t = useTranslations("shell.signOut");
  const c = useTranslations("common");
  const s = useTranslations("shell");
  const here = useActionMutation(logoutAction, { failOffline: true });
  const all = useActionMutation(logoutEverywhereAction, { failOffline: true });
  const busy = here.isPending || all.isPending;
  const over = !busy && all.data?.ok === false && all.data.code === "NOT_AUTHENTICATED";
  const failed = !busy && !over && [here, all].some((m) => m.isError || (m.data && !m.data.ok));
  const go = async (m: typeof here) => {
    here.reset();
    all.reset();
    // Leave only once it succeeded; otherwise stay and say so.
    if ((await m.mutateAsync(undefined).catch(() => null))?.ok) onOut();
  };
  return (
    <Dialog open onClose={onClose} title={t("title")} closeLabel={c("cancel")} dismissible={!busy} tone="confirm">
      <Stack gap="lg">
        <ErrorAlert error={failed ? s("logoutFailed") : null} />
        {over ? <Banner noPrint tone="warn">{t("allOver")}</Banner> : null}
        <Stack>
          <Button variant="primary" block pending={here.isPending} disabled={busy} data-autofocus onClick={() => void go(here)}>{t("here")}</Button>
          <Text variant="meta">{t("hereNote")}</Text>
        </Stack>
        <Stack>
          <Button block pending={all.isPending} disabled={busy} onClick={() => void go(all)}>{t("all")}</Button>
          <Text variant="meta">{t("allNote")}</Text>
        </Stack>
      </Stack>
    </Dialog>
  );
}
