import { useTranslations } from "next-intl";
import { Suspense } from "react";
import { AppShell } from "@/components/AppShell";
import { shellLogos } from "@/components/ShellLogos";
import { DesignGate } from "@/components/DesignGate";
import { Eyebrow } from "@/components/ui/Eyebrow";
import { OpeningBalances } from "@/features/accounting/components/OpeningBalances";
import type { OpeningPhase } from "@/features/accounting/components/OpeningBalances";
import { sampleRate } from "../accounting-sample";
import { sampleShell } from "../sample";

function Heading() {
  const t = useTranslations("accounting");
  return (
    <div>
      <Eyebrow>{t("eyebrow")}</Eyebrow>
      <h1 className="mz-h-page">{t("opening.title")}</h1>
    </div>
  );
}

const ROWS = [
  { accountCode: "1111", debit: "1250000", credit: "" },
  { accountCode: "1132", debit: "480000", credit: "" },
  { accountCode: "2112", debit: "", credit: "315000" },
  { accountCode: "3111", debit: "", credit: "1000000" },
];

const STATES: Record<string, { phase: OpeningPhase; undoOpen?: boolean; blocked?: boolean; previous?: boolean; member?: boolean }> = {
  progress: { phase: { kind: "applying", batchNo: 2, batchCount: 5 } },
  interrupted: { phase: { kind: "stopped", nextBatch: 3, batchCount: 5 } },
  // the answer to batch 1 was lost: it may or may not be saved
  "interrupted-first": { phase: { kind: "stopped", nextBatch: 1, batchCount: 5 } },
  undo: { phase: { kind: "idle" }, undoOpen: true },
  // «افحص» found an earlier import of these rows that cannot be continued (undone, or another fiscal year)
  "resume-blocked": { phase: { kind: "idle" }, blocked: true },
  // T002C: an import of the previous fiscal year stopped after 2 of 5 batches (owner: undo offered; member: ask the owner)
  "previous-incomplete": { phase: { kind: "idle" }, previous: true },
  "previous-incomplete-member": { phase: { kind: "idle" }, previous: true, member: true },
};

/**
 * Opening balances as the owner sees them during a batched import. `?state=progress` (batch 2 of 5 being applied),
 * `?state=interrupted` (stopped after 2 of 5, «تابع الاستيراد», rows locked), `?state=interrupted-first`
 * (the answer to batch 1 was lost), `?state=undo` (the undo dialog open).
 */
export default function OpeningPreview({ searchParams }: PageProps<"/design/opening">) {
  return (
    <Suspense fallback={null}>
      <DesignGate>
        <Body searchParams={searchParams} />
      </DesignGate>
    </Suspense>
  );
}

async function Body({ searchParams }: { searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const sp = await searchParams;
  const state = STATES[String(sp.state ?? "progress")] ?? STATES.progress;
  return (
    <AppShell logos={shellLogos} data={sampleShell} rate={sampleRate}>
      <div className="mz-stack mz-stack--lg">
        <Heading />
        <OpeningBalances key={String(sp.state)} companyId={sampleShell.company.id} isOwner={!state.member} hasOpening
          previousIncomplete={state.previous ? { fiscalYear: "2025-01-01", applied: 2, batchCount: 5 } : null}
          preview={{ phase: state.phase, rows: ROWS, undoOpen: state.undoOpen, blocked: state.blocked }} />
      </div>
    </AppShell>
  );
}
