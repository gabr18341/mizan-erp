import { useTranslations } from "next-intl";
import { BalanceLoader } from "@/components/ui/BalanceLoader";
import { PageSkeleton } from "@/components/ui/Skeleton";
import type { PageSkeletonVariant } from "@/components/ui/Skeleton";

/** The skeleton of a page while its data streams in (a page's Suspense fallback), in the shape of that page. */
export function RouteSkeleton({ variant = "list" }: { variant?: PageSkeletonVariant }) {
  const t = useTranslations("common");
  return <PageSkeleton variant={variant} label={t("loadingPage")} />;
}

/** The Mizan scale weighing, with its turning messages: the whole-screen wait (the company shell, the first load, a shared document). */
export function BrandLoader({ fullPage = true, size = "lg" }: { fullPage?: boolean; size?: "sm" | "md" | "lg" }) {
  const t = useTranslations("common");
  return <BalanceLoader label={t("balancing")} messages={[t("balance1"), t("balance2"), t("balance3")]} size={size} fullPage={fullPage} />;
}

/** The auth pages' wait (a page streaming in, or the move between login and signup): the scale, inside the auth frame. */
export function AuthLoader() {
  const t = useTranslations("common");
  return <BalanceLoader label={t("loadingPage")} size="md" />;
}
