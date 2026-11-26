import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { AuthFrame } from "@/components/AuthFrame";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { InviteAccept } from "@/features/platform/components/InviteAccept";
import { platformService } from "@/features/platform/service";

export default function InvitePage({ params }: PageProps<"/invite/[token]">) {
  return (
    <AuthFrame>
      <Suspense fallback={null}>
        <Invite params={params} />
      </Suspense>
    </AuthFrame>
  );
}

// The token is a secret: it is only passed to the accept action and the login `next` link, never logged.
async function Invite({ params }: { params: Promise<{ token: string }> }) {
  const { token } = await params;
  const [t, userId] = await Promise.all([getTranslations("invite"), platformService.currentUserId()]);
  const next = encodeURIComponent(`/invite/${token}`);
  return (
    <Card>
      <div className="mz-stack">
        <h1 className="mz-h-page">{t("title")}</h1>
        {userId ? (
          <>
            <p className="mz-body">{t("intro")}</p>
            <InviteAccept token={token} />
          </>
        ) : (
          <>
            <p className="mz-body">{t("needLogin")}</p>
            <Button variant="primary" block href={`/login?next=${next}`}>
              {(await getTranslations("auth.login"))("submit")}
            </Button>
            <Button block href={`/signup?next=${next}`}>
              {(await getTranslations("auth.login"))("toSignup")}
            </Button>
          </>
        )}
      </div>
    </Card>
  );
}
