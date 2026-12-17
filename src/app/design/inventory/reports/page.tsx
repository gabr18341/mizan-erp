import { Suspense } from "react";
import { AppShell } from "@/components/AppShell";
import { shellLogos } from "@/components/ShellLogos";
import { DesignGate } from "@/components/DesignGate";
import { ReportsHubView } from "@/features/inventory/components/reports/views-reports";
import { sampleRate } from "../../accounting-sample";
import { previewCtx } from "./preview-ctx";

/** The inventory reports hub with sample data (T003 9c); ?as=store: a member without inventory.cost.view (no valuation card). */
export default function ReportsHubPreview({ searchParams }: PageProps<"/design/inventory/reports">) {
  return <Suspense fallback={null}><DesignGate><Body searchParams={searchParams} /></DesignGate></Suspense>;
}

async function Body({ searchParams }: { searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const sp = await searchParams;
  const { shell, ctx } = previewCtx(sp, "/design/inventory/reports");
  return <AppShell logos={shellLogos} data={shell} rate={sampleRate}><ReportsHubView ctx={{ ...ctx, companyId: "design" }} /></AppShell>;
}
