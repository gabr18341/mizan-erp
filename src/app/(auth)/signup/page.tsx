import { getTranslations } from "next-intl/server";
import Link from "next/link";
import { redirect } from "next/navigation";
import { Suspense } from "react";
import { Card } from "@/components/ui/Card";
import { SignupForm } from "@/features/platform/components/SignupForm";
import { platformService } from "@/features/platform/service";
import { safeNext } from "@/lib/actions/safe-next";

export default function SignupPage({ searchParams }: PageProps<"/signup">) {
  return (
    <Suspense fallback={null}>
      <Signup searchParams={searchParams} />
    </Suspense>
  );
}

async function Signup({ searchParams }: { searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const raw = (await searchParams).next;
  const next = safeNext(Array.isArray(raw) ? raw[0] : raw);
  if (await platformService.currentUserId()) redirect(next);
  const t = await getTranslations("auth.signup");
  return (
    <Card>
      <div className="mz-stack">
        <h1 className="mz-h-page">{t("title")}</h1>
        <SignupForm next={next} />
        <p className="mz-meta">
          {t("hasAccount")}{" "}
          <Link className="mz-link" href={next === "/" ? "/login" : `/login?next=${encodeURIComponent(next)}`}>
            {t("toLogin")}
          </Link>
        </p>
      </div>
    </Card>
  );
}
