import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { DesignGate } from "@/components/DesignGate";
import { ReadFailed } from "@/components/ReadFailed";
import { Main, Stack } from "@/components/ui/layout";
import { PageHeader } from "@/components/ui/text";
import type { AdminBilling, AdminRequest } from "@/features/billing/types";
import { adminView, toAdminCompany } from "@/features/platform/admin-model";
import { AdminTabs, BillingSection, CompaniesSection, OverviewSection, RequestsSection, SectionSkeleton } from "@/features/platform/components/AdminPanel";
import type { AdminCompanyRow, CompanyStatus, PlanRow } from "@/types/platform";

// The platform panel on fabricated companies (design preview only, MIZAN_DESIGN_PREVIEW=1). ?tab= as the panel; ?empty=1: a platform with no
// company yet; ?many=1: more than one read gives; ?loading=1: the section's skeleton; ?failed=1: a part that could not be read.
const BASE = "/design/platform-admin";
const DAY = 86_400_000;

const PLANS: PlanRow[] = [
  { code: "dukkan", name: "دكان", maxBranches: 1, maxTerminals: 1, maxUsers: 3 }, { code: "pro", name: "احترافية", maxBranches: 5, maxTerminals: 6, maxUsers: 20 },
];
const SEED: [string, CompanyStatus, string | null, number][] = [
  ["مؤسسة البيان", "active", "pro", 76], ["صيدلية النور", "trial", null, 1], ["مطعم الواحة", "active", "dukkan", -2], ["متجر الريان", "active", "pro", 4],
  ["ورشة الأمل", "suspended", "dukkan", 20], ["مخبز السنابل", "trial", null, 12], ["مكتبة المعرفة", "active", "dukkan", 200], ["بقالة الفجر", "active", "dukkan", -27],
  ["شركة النيل الأزرق لتجارة مواد البناء والأدوات الصحية المحدودة", "active", "pro", 25], ["عصائر الربيع", "active", "dukkan", 120],
];

function sampleCompanies(now: number, many: boolean): AdminCompanyRow[] {
  return Array.from({ length: many ? 60 : SEED.length }, (_, i) => {
    const [name, status, planCode, days] = SEED[i % SEED.length];
    const plan = PLANS.find((p) => p.code === planCode) ?? PLANS[0], ends = new Date(now + days * DAY).toISOString();
    return { id: `c${i}`, name: i < SEED.length ? name : `${name} ${i}`, status, planCode, trialEndsAt: status === "trial" ? ends : null, subscriptionEndsAt: status === "trial" ? null : ends,
      maxBranches: plan.maxBranches, maxTerminals: plan.maxTerminals, maxUsers: planCode === "pro" && i === 3 ? null : plan.maxUsers };
  });
}

function sampleRequests(now: number): AdminRequest[] {
  const request = (k: number, o: Partial<AdminRequest>): AdminRequest => ({
    id: `r${k}`, number: `SR-00014${k}`, status: "pending", planCode: "pro", planName: "احترافية", period: "year", extraBranches: 1, extraUsers: 0, total: 1200, amountPaid: 1200, currency: "USD",
    methodName: "تحويل بنكي", transactionNo: `TX-8821${k}`, transferDate: "2026-12-26", createdAt: new Date(now - k * DAY).toISOString(), mode: "renew", quote: null, approvedQuote: null, quoteNow: null,
    staleNow: false, creditBalance: 0, receiptPath: null, rejectReason: null, adminNote: null, baseNumber: null, planPrice: 1200, extraBranchPrice: 0, extraUserPrice: 0, maxBranches: 6, maxUsers: 20,
    companyId: "c0", companyName: "مؤسسة البيان", companyStatus: "active", referenceCode: "MZ-7A2C91F0", ...o,
  } as AdminRequest);
  return [
    request(2, { amountPaid: 1150 }), request(1, { companyId: "c2", companyName: "مطعم الواحة", planName: "دكان", period: "month", total: 45, amountPaid: 45, methodName: "محفظة", referenceCode: "MZ-3D11A0BE", staleNow: true }),
    request(3, { status: "approved", companyName: "عصائر الربيع" }), request(4, { status: "rejected", companyName: "بقالة الفجر", rejectReason: "لم يصل التحويل" }),
  ];
}

export default function PlatformAdminPreview({ searchParams }: PageProps<"/design/platform-admin">) {
  return (
    <Suspense fallback={null}>
      <DesignGate>
        <Body searchParams={searchParams} />
      </DesignGate>
    </Suspense>
  );
}

/** What the panel reads, made up; the clock is read with it, as the real read does (admin-read.ts). */
async function readSample(sp: Awaited<PageProps<"/design/platform-admin">["searchParams"]>) {
  const now = Date.now(), none = sp.empty === "1", many = sp.many === "1";
  return { companies: { items: none ? [] : sampleCompanies(now, many).map((c) => toAdminCompany(c, now)), truncated: many, now }, all: none ? [] : sampleRequests(now) };
}

async function Body({ searchParams }: Pick<PageProps<"/design/platform-admin">, "searchParams">) {
  const sp = await searchParams;
  const t = await getTranslations("admin");
  const view = adminView(sp), none = sp.empty === "1";
  const { companies, all } = await readSample(sp);
  const shown = view.tab === "requests" ? view.requests : "pending";
  const requests = { items: shown === "all" ? all : all.filter((r) => r.status === shown), pendingCount: all.filter((r) => r.status === "pending").length };
  const price = { nameEn: null, priceYearly: null, extraBranchMonthly: 5, extraUserMonthly: null, currency: "USD", isActive: true };
  const billing = {
    plans: PLANS.map((p, i) => ({ ...p, ...price, priceMonthly: 12 + i * 88, sort: i })), pendingCount: requests.pendingCount, whatsappNumber: "249912345678", creditsTruncated: false,
    methods: [{ id: "m1", nameAr: "بنكك", nameEn: null, bankName: "بنك الخرطوم", accountHolder: "ميزان", accountNumber: "1234567", instructionsAr: null, instructionsEn: null, isActive: true, sort: 0 }],
    credits: none ? [] : [{ companyId: "c2", companyName: "مطعم الواحة", currency: "USD", balance: 15, movements: [{ requestNumber: "SR-000120", reason: "downgrade", amount: 15, createdAt: "2026-12-01T00:00:00Z" }] }],
  } as unknown as AdminBilling;
  const shared = { companies, plans: PLANS, credits: billing.credits, base: BASE };
  return (
    <Main>
      <Stack gap="lg">
        <PageHeader eyebrow={t("eyebrow")} title={t("title")} />
        <AdminTabs active={view.tab} pending={requests.pendingCount} base={BASE} />
        {sp.loading === "1" ? <SectionSkeleton tab={view.tab} /> : sp.failed === "1" ? <ReadFailed href={BASE} />
          : view.tab === "overview" ? <OverviewSection {...shared} requests={requests} />
            : view.tab === "companies" ? <CompaniesSection {...shared} view={view} />
              : view.tab === "requests" ? <RequestsSection requests={requests} view={view} base={BASE} />
                : <BillingSection tab={view.tab} billing={billing} base={BASE} />}
      </Stack>
    </Main>
  );
}
