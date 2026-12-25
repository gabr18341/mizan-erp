import { getTranslations } from "next-intl/server";
import Link from "next/link";
import { redirect } from "next/navigation";
import { Suspense } from "react";
import { AuthLoader } from "@/components/Loaders";
import { Banner } from "@/components/ui/Banner";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { SignupForm } from "@/features/platform/components/SignupForm";
import { platformService } from "@/features/platform/service";
import { bookingUrl, signupOpen } from "@/features/platform/signup-gate";
import { safeNext } from "@/lib/actions/safe-next";

export default function SignupPage({ searchParams }: PageProps<"/signup">) {
  return (
    <Suspense fallback={<AuthLoader />}>
      <Signup searchParams={searchParams} />
    </Suspense>
  );
}

async function Signup({ searchParams }: { searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const raw = (await searchParams).next;
  const next = safeNext(Array.isArray(raw) ? raw[0] : raw);
  if (await platformService.currentUserId()) redirect(await platformService.goOn(next));
  const t = await getTranslations("auth.signup");
  return (
    <Card>
      <div className="mz-stack">
        <div className="mz-auth__title">
          <h1 className="mz-h-page">{t("title")}</h1>
          <p className="mz-meta">{t("lead")}</p>
        </div>
        {signupOpen ? (
          <SignupForm next={next} />
        ) : (
          <>
            <Banner tone="warn">{t("closed")}</Banner>
            <Button variant="primary" block href={bookingUrl(t("bookingText"))}>
              {t("bookViaWhatsapp")}
            </Button>
          </>
        )}
        <p className="mz-auth__switch">
          {t("hasAccount")}{" "}
          <Link className="mz-link mz-link--tap" href={next === "/" ? "/login" : `/login?next=${encodeURIComponent(next)}`}>
            {t("toLogin")}
          </Link>
        </p>
      </div>
    </Card>
  );
}
