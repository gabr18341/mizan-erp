import { getTranslations } from "next-intl/server";
import Link from "next/link";
import { redirect } from "next/navigation";
import { Suspense } from "react";
import { Card } from "@/components/ui/Card";
import { LoginForm } from "@/features/platform/components/LoginForm";
import { platformService } from "@/features/platform/service";
import { safeNext } from "@/lib/actions/safe-next";

export default function LoginPage({ searchParams }: PageProps<"/login">) {
  return (
    <Suspense fallback={null}>
      <Login searchParams={searchParams} />
    </Suspense>
  );
}

async function Login({ searchParams }: { searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const raw = (await searchParams).next;
  const next = safeNext(Array.isArray(raw) ? raw[0] : raw);
  if (await platformService.currentUserId()) redirect(next);
  const t = await getTranslations("auth.login");
  return (
    <Card>
      <div className="mz-stack">
        <h1 className="mz-h-page">{t("title")}</h1>
        <LoginForm next={next} />
        <p className="mz-meta">
          {t("noAccount")}{" "}
          <Link className="mz-link" href={next === "/" ? "/signup" : `/signup?next=${encodeURIComponent(next)}`}>
            {t("toSignup")}
          </Link>
        </p>
      </div>
    </Card>
  );
}
