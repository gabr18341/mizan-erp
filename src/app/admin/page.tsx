import { getTranslations } from "next-intl/server";
import { redirect } from "next/navigation";
import { Suspense } from "react";
import { AuthFrame } from "@/components/AuthFrame";
import { NoPermission } from "@/components/NoPermission";
import { RouteSkeleton } from "@/components/Loaders";
import { ReadFailed } from "@/components/ReadFailed";
import { Main, Row, Stack } from "@/components/ui/layout";
import { Link } from "@/components/ui/Link";
import { PageHeader, Text } from "@/components/ui/text";
import { billingService } from "@/features/billing/service";
import { adminHref, adminView } from "@/features/platform/admin-model";
import type { AdminView } from "@/features/platform/admin-model";
import { readCompanies } from "@/features/platform/admin-read";
import { AdminTabs, BillingSection, CompaniesSection, OverviewSection, REQUESTS_READ, RequestsSection, SectionSkeleton } from "@/features/platform/components/AdminPanel";
import { AdminSignOut } from "@/features/platform/components/AdminSignOut";
import { platformService } from "@/features/platform/service";
import { twoStepHref } from "@/lib/actions/two-step";

type Requests = Extract<Awaited<ReturnType<typeof billingService.adminRequests>>, { ok: true }>["data"];

export default function AdminPage({ searchParams }: PageProps<"/admin">) {
  return (
    <Suspense fallback={<Main><RouteSkeleton /></Main>}>
      <Admin searchParams={searchParams} />
    </Suspense>
  );
}

// The RPC answers INSUFFICIENT_PERMISSION unless the caller is in platform_admins, MFA_REQUIRED below aal2; nothing else is read first. The
// requests are that first read: every tab shows how many wait. The view (tab, search, filters, page) lives in the address.
async function Admin({ searchParams }: Pick<PageProps<"/admin">, "searchParams">) {
  const view = adminView(await searchParams);
  const here = adminHref(view.tab, view);
  const status = view.tab === "requests" ? view.requests : "pending";
  const requests = await billingService.adminRequests({ ...(status === "all" ? {} : { status }), limit: view.tab === "requests" ? REQUESTS_READ : 5 });
  if (!requests.ok) {
    // T005 Task 13b: a platform admin without the second step in this session (MFA_REQUIRED, only ever said to an admin): the code, or
    // the setup of an authenticator when he has none, then back here
    if (requests.code === "MFA_REQUIRED") redirect(twoStepHref(here));
    // only a refusal is «no permission»: a read that failed says so, with a way to try again
    const refused = requests.code === "INSUFFICIENT_PERMISSION" || requests.code === "NOT_AUTHENTICATED";
    // a failed read: outside AuthFrame, which forgets the notes: what an operation did just before stays said
    if (refused) return <AuthFrame><NoPermission /></AuthFrame>;
    const title = (await getTranslations("admin"))("title");
    return <Main><Stack gap="lg"><PageHeader title={title} /><ReadFailed href={here} /></Stack></Main>;
  }
  const [t, mine] = await Promise.all([getTranslations("admin"), platformService.myCompanies()]);
  return (
    <Main>
      <Stack gap="lg">
        <PageHeader eyebrow={t("eyebrow")} title={t("title")} actions={<AdminSignOut />} />
        {/* T005 Task 14: "/" lands a platform admin here; the companies he is a member of (RLS: his own only) stay one tap away */}
        {mine.length > 0 ? (
          <nav aria-label={t("myCompanies")}>
            <Row>
              <Text as="span" variant="meta">{t("myCompanies")}</Text>
              {mine.map((c) => <Link key={c.id} tap href={`/${c.id}`}>{c.name}</Link>)}
            </Row>
          </nav>
        ) : null}
        <AdminTabs active={view.tab} pending={requests.data.pendingCount} />
        <Suspense key={here} fallback={<SectionSkeleton tab={view.tab} />}>
          <Section view={view} requests={requests.data} here={here} />
        </Suspense>
      </Stack>
    </Main>
  );
}

async function Section({ view, requests, here }: { view: AdminView; requests: Requests; here: string }) {
  if (view.tab === "requests") return <RequestsSection requests={requests} view={view} />;
  if (view.tab !== "overview" && view.tab !== "companies") {
    const billing = await billingService.adminOverview();
    return <BillingSection tab={view.tab} billing={billing.ok ? billing.data : null} />;
  }
  const [read, plans, billing] = await Promise.all([readCompanies((status) => platformService.adminCompanies(status)), platformService.listPlans(), billingService.adminOverview()]);
  // the credits too: activating asks about a credit that is kept, so it is never offered without knowing them
  if (!read.ok || !billing.ok) return <ReadFailed href={here} />;
  const shared = { companies: read.data, plans, credits: billing.data.credits };
  return view.tab === "overview" ? <OverviewSection {...shared} requests={requests} /> : <CompaniesSection {...shared} view={view} />;
}
