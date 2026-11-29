import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { AuthFrame } from "@/components/AuthFrame";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { parseOtpType } from "@/lib/actions/auth-confirm";
import { safeNext } from "@/lib/actions/safe-next";

// Interstitial for emailed links: this page changes nothing, so a mail scanner that opens the link cannot spend the
// token. The button is a plain form POST (no client code) to /auth/confirm, which verifies it. The page streams behind
// Suspense (it reads searchParams under Cache Components), so a browser with scripting fully disabled never sees it.
export default function VerifyPage({ searchParams }: PageProps<"/auth/verify">) {
  return (
    <AuthFrame>
      <Suspense fallback={null}>
        <Verify searchParams={searchParams} />
      </Suspense>
    </AuthFrame>
  );
}

async function Verify({ searchParams }: { searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const params = await searchParams;
  const first = (v: string | string[] | undefined) => (Array.isArray(v) ? v[0] : v);
  const tokenHash = first(params.token_hash);
  const type = parseOtpType(first(params.type));
  const t = await getTranslations("auth.verify");
  return (
    <Card>
      <form method="post" action="/auth/confirm" className="mz-stack">
        <h1 className="mz-h-page">{t("title")}</h1>
        <p className="mz-body">{t("intro")}</p>
        {tokenHash && type ? (
          <>
            <input type="hidden" name="token_hash" value={tokenHash} />
            <input type="hidden" name="type" value={type} />
            <input type="hidden" name="next" value={safeNext(first(params.next))} />
            <Button variant="primary" type="submit" block>
              {t("submit")}
            </Button>
          </>
        ) : (
          <Button block href="/login?error=link_invalid">
            {t("invalid")}
          </Button>
        )}
      </form>
    </Card>
  );
}
