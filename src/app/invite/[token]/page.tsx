import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { AuthFrame } from "@/components/AuthFrame";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { InviteAccept } from "@/features/platform/components/InviteAccept";
import { inviteLoginHref, inviteSignupHref } from "@/features/platform/components/invite-model";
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
// A signed-in visitor sees which account is signed in, with a way to switch: an invite accepted from another account (the owner opening
// the link on his own phone) is refused NOT_FOUND, and without the email on screen that read as «the link is broken».
async function Invite({ params }: { params: Promise<{ token: string }> }) {
  const { token } = await params;
  const [t, account] = await Promise.all([getTranslations("invite"), platformService.currentAccount()]);
  return (
    <Card>
      <div className="mz-stack">
        <h1 className="mz-h-page">{t("title")}</h1>
        {account ? (
          <>
            <p className="mz-body" data-testid="invite-account">
              {account.email ? t("signedInAs", { email: account.email }) : t("signedIn")}
            </p>
            <p className="mz-body">{t("intro")}</p>
            <InviteAccept token={token} />
          </>
        ) : (
          <>
            <p className="mz-body">{t("needLogin")}</p>
            <Button variant="primary" block href={inviteLoginHref(token)}>
              {t("login")}
            </Button>
            <Button block href={inviteSignupHref(token)}>
              {t("signup")}
            </Button>
          </>
        )}
      </div>
    </Card>
  );
}
