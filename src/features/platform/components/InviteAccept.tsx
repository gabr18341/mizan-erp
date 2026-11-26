"use client";

import { useTranslations } from "next-intl";
import { useRouter } from "next/navigation";
import { useState } from "react";
import { Banner } from "@/components/ui/Banner";
import { Button } from "@/components/ui/Button";
import { useActionForm } from "@/lib/hooks/useActionForm";
import { acceptInviteAction } from "../actions";

export function InviteAccept({ token }: { token: string }) {
  const t = useTranslations("invite");
  const router = useRouter();
  const form = useActionForm(acceptInviteAction);
  const [done, setDone] = useState(false);

  return (
    <div className="mz-stack">
      {form.result && !form.result.ok ? (
        <Banner tone="error">{form.result.code === "NOT_FOUND" ? t("invalid") : form.error}</Banner>
      ) : null}
      <Button
        variant="primary"
        block
        disabled={form.pending || done}
        onClick={async () => {
          const res = await form.submit({ token });
          if (res?.ok) {
            setDone(true);
            router.replace(`/${(res.data as { company_id: string }).company_id}`);
          }
        }}
      >
        {t("accept")}
      </Button>
    </div>
  );
}
