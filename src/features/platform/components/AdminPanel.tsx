import { useTranslations } from "next-intl";
import { ReadFailed } from "@/components/ReadFailed";
import { Alert } from "@/components/ui/Alert";
import { Amount } from "@/components/ui/Amount";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { ChartCard, ChartGrid, PartsBar } from "@/components/ui/ChartCard";
import { DataTable } from "@/components/ui/DataTable";
import { DueDay } from "@/components/ui/DueDay";
import { FilterLinks } from "@/components/ui/FilterLinks";
import { Form } from "@/components/ui/Form";
import { HiddenInput, TextInput } from "@/components/ui/inputs";
import { KpiCard, KpiGrid } from "@/components/ui/KpiCard";
import { Grow, Row, Stack } from "@/components/ui/layout";
import { Link } from "@/components/ui/Link";
import { Pagination } from "@/components/ui/Pagination";
import { SkeletonGroup, SkeletonKpis, SkeletonTable } from "@/components/ui/Skeleton";
import { EmptyState } from "@/components/ui/states";
import { Tabs } from "@/components/ui/Tabs";
import { Heading, Text } from "@/components/ui/text";
import { AdminCredits, AdminMethods, AdminPlans, AdminPlatformSettings, AdminRequests } from "@/features/billing/components/AdminBilling";
import type { AdminBilling, AdminRequest } from "@/features/billing/types";
import { isoToDisplay } from "@/lib/date/dates";
import type { PlanRow } from "@/types/platform";
import { ADMIN_TABS, COMPANIES_PER_PAGE, COMPANY_STATES, REQUEST_FILTERS, REQUESTS_PER_PAGE, adminHref, adminOverviewOf, pageOf, inFilter, searchCompanies } from "../admin-model";
import type { AdminTab, AdminView, CompanyFilter } from "../admin-model";
import type { CompaniesRead } from "../admin-read";
import { AdminCompanies, AdminEnding } from "./AdminCompanies";
import { CurrentInView } from "./CurrentInView";

// The platform panel's sections, drawn from what the page read (src/app/admin/page.tsx; the design preview gives sample figures). `base`: the
// panel's own address.
type Requests = { items: AdminRequest[]; pendingCount: number };
type Credits = AdminBilling["credits"];

const ENDING_SHOWN = 8;
const PENDING_SHOWN = 5;
/** what one read of the requests answers at most (admin_subscription_requests) */
export const REQUESTS_READ = 100;
const PART = { active: "main", trial: "calm", grace: "warn", read_only: "off", suspended: "bad" } as const;
const money = (n: number) => n.toLocaleString("en-US", { minimumFractionDigits: 2, maximumFractionDigits: 2 });
const day = (iso: string) => isoToDisplay(iso.slice(0, 10));

export function AdminTabs({ active, pending, base }: { active: AdminTab; pending: number; base?: string }) {
  const t = useTranslations("admin.tabs");
  return (
    <CurrentInView current={active}>
      <Tabs label={t("label")} active={active} items={ADMIN_TABS.map((id) => ({ id, label: t(id), href: adminHref(id, {}, base), count: id === "requests" && pending > 0 ? pending : undefined }))} />
    </CurrentInView>
  );
}

/** What waits for the platform team today: the counts, where the companies stand, what ends soon and the requests to review. */
export function OverviewSection({ companies, requests, plans, credits, base }: { companies: CompaniesRead; requests: Requests; plans: PlanRow[]; credits: Credits; base?: string }) {
  const t = useTranslations("admin");
  const states = useTranslations("billing.states");
  const o = adminOverviewOf(companies.items);
  const late = o.counts.grace + o.counts.read_only;
  const pending = requests.items.filter((r) => r.status === "pending").slice(0, PENDING_SHOWN);
  const more = companies.truncated ? "+" : "";
  const to = (state: CompanyFilter) => adminHref("companies", { state }, base);
  return (
    <Stack gap="lg">
      {companies.truncated ? <Alert tone="warning">{t("truncatedOverview")}</Alert> : null}
      <KpiGrid pairs label={t("kpis.label")}>
        <KpiCard icon="building" label={t("kpis.active")} value={String(o.counts.active)} hint={t("kpis.ofTotal", { count: `${o.total}${more}` })} href={to("active")} />
        <KpiCard icon="calendar" label={t("kpis.trial")} value={String(o.counts.trial)} hint={t("kpis.trialWeek", { count: o.trialsEndingWeek })} href={to("trial")} />
        <KpiCard icon="alert" label={t("kpis.late")} value={String(late)} hint={late > 0 ? t("kpis.lateHint") : t("kpis.lateNone")} tone={late > 0 ? "warn" : undefined} href={to("late")} />
        <KpiCard icon="octagon" label={t("kpis.suspended")} value={String(o.counts.suspended)} hint={t("kpis.suspendedHint")} tone={o.counts.suspended > 0 ? "bad" : undefined} href={to("suspended")} />
        <KpiCard icon="receipt" testId="pending-count" label={t("kpis.pending")} value={String(requests.pendingCount)} tone={requests.pendingCount > 0 ? "warn" : undefined}
          hint={pending[0] ? t.rich("kpis.oldest", { date: () => <bdi dir="ltr">{day(pending[0].createdAt)}</bdi> }) : t("kpis.noPending")} href={adminHref("requests", {}, base)} />
        <KpiCard icon="clock" label={t("kpis.week")} value={String(o.endingWeek)} hint={t("kpis.weekHint")} />
      </KpiGrid>
      <ChartGrid label={t("tabs.overview")}>
        <ChartCard title={t("byState")} link={{ href: adminHref("companies", {}, base), label: t("allCompanies") }}>
          <PartsBar label={t("byState")} parts={COMPANY_STATES.map((s) => ({ key: s, label: states(s), value: o.counts[s], tone: PART[s], href: to(s) }))} />
        </ChartCard>
        <ChartCard wide title={t("ending")} summary={o.ending.length > 0 ? t("endingNote", { shown: Math.min(o.ending.length, ENDING_SHOWN), count: `${o.ending.length}${more}` }) : undefined}>
          <AdminEnding companies={o.ending.slice(0, ENDING_SHOWN)} plans={plans} credits={credits} now={companies.now} empty={<Text>{t("endingNone")}</Text>} />
        </ChartCard>
      </ChartGrid>
      {/* the e-mail of a new request links to /admin#requests */}
      <Stack id="requests" aria-labelledby="requests-title">
        <Row>
          <Heading id="requests-title">{t("pendingTitle")}</Heading>
          <Link tap href={adminHref("requests", {}, base)}>{t("allRequests")}</Link>
        </Row>
        {pending.length === 0 ? <Text>{t("noPending")}</Text> : (
          <DataTable label={t("pendingTitle")} rows={pending} rowKey={(r) => r.id} columns={[
            { key: "request", header: t("columns.request"), kind: "name", cell: (r) => <DueDay day={String(r.number)} note={r.companyName} /> },
            { key: "plan", header: t("columns.plan"), cell: (r) => r.planName },
            { key: "amount", header: t("columns.amount"), kind: "num", cell: (r) => <Amount value={money(r.total)} currency={r.currency} /> },
            { key: "actions", header: t("columns.actions"), kind: "actions", cell: (r) => <Button href={adminHref("requests", {}, base)} aria-label={`${t("review")}: ${r.number}`}>{t("review")}</Button> },
          ]} />
        )}
      </Stack>
    </Stack>
  );
}

/** The companies: searched by name, filtered by where each stands, 50 a page. */
export function CompaniesSection({ companies, view, plans, credits, base = "/admin" }: { companies: CompaniesRead; view: AdminView; plans: PlanRow[]; credits: Credits; base?: string }) {
  const t = useTranslations("admin");
  const states = useTranslations("billing.states");
  const found = searchCompanies(companies.items, view.q);
  const { counts } = adminOverviewOf(found);
  const { items, page, more } = pageOf(found.filter((c) => inFilter(c, view.state)), view.page, COMPANIES_PER_PAGE);
  const href = (v: { state?: AdminView["state"]; page?: number }) => adminHref("companies", { q: view.q, state: view.state, ...v }, base);
  return (
    <Stack gap="lg">
      {companies.truncated ? <Alert tone="warning">{t("truncated")}</Alert> : null}
      <Card>
        <Stack>
          <Form key={view.q} action={base}>
            <HiddenInput name="tab" value="companies" />
            {view.state ? <HiddenInput name="state" value={view.state} /> : null}
            <Row end role="search">
              <Grow basis={240}><TextInput label={t("search")} name="q" type="search" autoComplete="off" maxLength={100} defaultValue={view.q} /></Grow>
              <Button type="submit" icon="search">{t("find")}</Button>
              {view.q ? <Link tap href={adminHref("companies", { state: view.state }, base)}>{t("clearSearch")}</Link> : null}
            </Row>
          </Form>
          <FilterLinks label={t("filterStatus")} active={view.state ?? "all"} items={[
            { id: "all", label: t("all"), href: href({ state: null }), count: found.length },
            ...COMPANY_STATES.map((s) => ({ id: s, label: states(s), href: href({ state: s }), count: counts[s] })),
            // the overview's card opens it: two states in one, offered only while it is the one on the screen
            ...(view.state === "late" ? [{ id: "late", label: t("kpis.late"), href: href({ state: "late" }), count: counts.grace + counts.read_only }] : []),
          ]} />
        </Stack>
      </Card>
      <AdminCompanies companies={items} plans={plans} credits={credits} now={companies.now}
        empty={<EmptyState action={<Row><Button href={adminHref("companies", {}, base)}>{t("allCompanies")}</Button></Row>}>{t("noResults")}</EmptyState>} />
      <Pagination label={t("pages")} firstHref={page > 1 ? href({}) : null} nextHref={more ? href({ page: page + 1 }) : null} firstLabel={t("first")} nextLabel={t("next")} />
    </Stack>
  );
}

export function RequestsSection({ requests, view, base }: { requests: Requests; view: AdminView; base?: string }) {
  const t = useTranslations("admin");
  const { items, page, more } = pageOf(requests.items, view.page, REQUESTS_PER_PAGE);
  const href = (to: number) => adminHref("requests", { requests: view.requests, page: to }, base);
  return (
    <Stack gap="lg">
      <FilterLinks label={t("filterStatus")} active={view.requests} items={REQUEST_FILTERS.map((id) => ({
        id, label: t(`requestFilter.${id}`), href: adminHref("requests", { requests: id }, base), count: id === "pending" ? requests.pendingCount : undefined,
      }))} />
      {requests.items.length >= REQUESTS_READ ? <Alert tone="warning">{t("requestsTruncated")}</Alert> : null}
      <AdminRequests items={items} empty={<EmptyState>{view.requests === "pending" ? t("noPending") : t("noRequests")}</EmptyState>} />
      <Pagination label={t("pages")} firstHref={page > 1 ? href(1) : null} nextHref={more ? href(page + 1) : null} firstLabel={t("first")} nextLabel={t("next")} />
    </Stack>
  );
}

/** Credits, plans with the payment methods, or the settings: one read serves the three. */
export function BillingSection({ tab, billing, base }: { tab: "credits" | "plans" | "settings"; billing: AdminBilling | null; base?: string }) {
  if (!billing) return <ReadFailed href={adminHref(tab, {}, base)} />;
  if (tab === "credits") return <AdminCredits credits={billing.credits} truncated={billing.creditsTruncated} />;
  if (tab === "settings") return <AdminPlatformSettings whatsappNumber={billing.whatsappNumber} />;
  return <Stack gap="lg"><AdminPlans plans={billing.plans} /><AdminMethods methods={billing.methods} /></Stack>;
}

/** What stands while a section is read, in its shape. */
export function SectionSkeleton({ tab }: { tab: AdminTab }) {
  const t = useTranslations("common");
  return (
    <SkeletonGroup label={t("loading")}>
      {tab === "overview" ? <SkeletonKpis count={6} /> : null}
      <SkeletonTable rows={tab === "overview" ? 4 : 8} columns={4} />
    </SkeletonGroup>
  );
}
