import { getTranslations } from "next-intl/server";
import Link from "next/link";
import { redirect } from "next/navigation";
import { Suspense } from "react";
import { AuthLoader } from "@/components/Loaders";
import { Banner } from "@/components/ui/Banner";
import { Card } from "@/components/ui/Card";
import { LoginForm } from "@/features/platform/components/LoginForm";
import { platformService } from "@/features/platform/service";
import { safeNext } from "@/lib/actions/safe-next";

export default function LoginPage({ searchParams }: PageProps<"/login">) {
  return (
    <Suspense fallback={<AuthLoader />}>
      <Login searchParams={searchParams} />
    </Suspense>
  );
}

async function Login({ searchParams }: { searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const params = await searchParams;
  const first = (v: string | string[] | undefined) => (Array.isArray(v) ? v[0] : v);
  const next = safeNext(first(params.next));
  const linkInvalid = first(params.error) === "link_invalid";
  const closed = first(params.closed) === "1";
  if (await platformService.currentUserId()) redirect(await platformService.goOn(next));
  const t = await getTranslations("auth.login");
  return (
    <Card>
      <div className="mz-stack">
        <div className="mz-auth__title">
          <h1 className="mz-h-page">{t("title")}</h1>
          <p className="mz-meta">{t("lead")}</p>
        </div>
        {closed && !linkInvalid ? <Banner tone="info">{t("closed")}</Banner> : null}
        {linkInvalid ? (
          // /auth/confirm sends an expired, used or malformed link here: say so and offer the two ways to get a new one.
          <Banner
            tone="error"
            action={
              <span className="mz-row">
                <Link className="mz-link mz-link--tap" href="/forgot-password">
                  {t("linkInvalidReset")}
                </Link>
                <Link className="mz-link mz-link--tap" href="/check-email">
                  {t("linkInvalidResend")}
                </Link>
              </span>
            }
          >
            {t("linkInvalid")}
          </Banner>
        ) : null}
        <LoginForm next={next} />
        <p className="mz-auth__switch">
          {t("noAccount")}{" "}
          <Link className="mz-link mz-link--tap" href={next === "/" ? "/signup" : `/signup?next=${encodeURIComponent(next)}`}>
            {t("toSignup")}
          </Link>
        </p>
      </div>
    </Card>
  );
}
