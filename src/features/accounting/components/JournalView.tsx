import Decimal from "decimal.js";
import { useLocale, useTranslations } from "next-intl";
import { Amount } from "@/components/ui/Amount";
import { Banner } from "@/components/ui/Banner";
import { Card } from "@/components/ui/Card";
import { NoPrint } from "@/components/ui/layout";
import { paperCurrency } from "@/lib/print/money";
import { PrintDocument, PrintTable } from "@/components/ui/PrintDocument";
import type { Letterhead } from "@/components/print-letterhead";
import type { AccountRow, JournalDetail } from "@/types/accounting";
import { entryCover } from "../journal-branches";
import { fmt, fmtDate } from "./format";

/** A posted or reversed entry: read only (posted documents never change). Printed (unified printing) as a signed journal voucher. */
export function JournalView({ entry, accounts, branches = [], allBranches, letterhead }: {
  entry: JournalDetail;
  accounts: AccountRow[];
  branches?: { id: string; nameAr: string; nameEn: string | null }[];
  /** the member works on every branch: every line reached him */
  allBranches: boolean;
  /** unified printing: the company's letterhead (identity and logo) on the printed entry */
  letterhead: Letterhead;
}) {
  const t = useTranslations("accounting.journals");
  const ta = useTranslations("accounting");
  const tp = useTranslations("printDoc");
  const locale = useLocale();
  const byId = new Map(accounts.map((a) => [a.id, a]));
  const branchName = (id: string) => {
    const b = branches.find((x) => x.id === id);
    return b ? (locale === "en" && b.nameEn ? b.nameEn : b.nameAr) : "—";
  };
  const sum = (k: "debit" | "credit") =>
    entry.lines.reduce((acc, l) => acc.plus(l[k] || "0"), new Decimal(0)).toFixed(2);
  const accountName = (id: string) => {
    const a = byId.get(id);
    return a ? (locale === "en" && a.nameEn ? a.nameEn : a.nameAr) : "";
  };
  // his lines may be a part of the entry that balances by itself: it is the whole only when that is known
  const cover = entryCover(entry, { allBranches, branches });
  const part = cover !== "whole";
  const partNote = cover === "part" ? tp("journalPart") : tp("journalMaybe");
  const sourceKey = `sourceTypes.${entry.sourceType}`;
  // an entry has no party: what describes it faces its data; a single row would stand alone in its box, so it joins the data
  const about = [...(t.has(sourceKey) ? [{ term: t("source"), value: t(sourceKey) }] : []), ...(entry.description ? [{ term: t("description"), value: <bdi>{entry.description}</bdi> }] : [])];
  return (
    <>
    <NoPrint>
    {part ? <Banner tone="info"><span data-testid="journal-part-screen">{partNote}</span></Banner> : null}
    <Card>
      <div className="mz-table-wrap">
        <table className="mz-table">
          <thead>
            <tr>
              <th scope="col">{t("account")}</th>
              <th scope="col" className="mz-hide-sm">{t("memo")}</th>
              <th scope="col" className="mz-num">{t("debit")}</th>
              <th scope="col" className="mz-num">{t("credit")}</th>
            </tr>
          </thead>
          <tbody>
            {entry.lines.map((l, i) => {
              const a = byId.get(l.accountId);
              return (
                <tr key={i}>
                  <td className="mz-col-name">
                    <span className="mz-tree__name">
                      <span><span className="mz-code">{a?.code}</span> {a ? (locale === "en" && a.nameEn ? a.nameEn : a.nameAr) : ""}</span>
                      {/* Automatic inter-branch line (1155): added by the engine, never edited by hand. */}
                      {l.counterpartyBranchId ? (
                        <>
                          <span className="mz-tag" title={t("automaticHint")} data-testid="automatic-line">{t("automatic")}</span>
                          <span className="mz-meta">{t("counterparty", { branch: branchName(l.counterpartyBranchId) })}</span>
                        </>
                      ) : null}
                    </span>
                  </td>
                  <td className="mz-hide-sm">{l.memo ?? ""}</td>
                  <td className="mz-num">{l.debit ? <Amount value={fmt(l.debit)} /> : ""}</td>
                  <td className="mz-num">{l.credit ? <Amount value={fmt(l.credit)} /> : ""}</td>
                </tr>
              );
            })}
          </tbody>
          <tfoot>
            <tr>
              <td>{part ? tp("partTotal") : t("totals")}</td>
              <td className="mz-hide-sm" />
              <td className="mz-num"><Amount value={fmt(sum("debit"))} /></td>
              <td className="mz-num"><Amount value={fmt(sum("credit"))} /></td>
            </tr>
          </tfoot>
        </table>
      </div>
    </Card>
    </NoPrint>
    <PrintDocument
      {...letterhead}
      title={tp("kind.journal")}
      number={entry.number ?? undefined}
      data={{ title: tp("box.journal"), rows: [
        { term: t("date"), value: <bdi dir="ltr">{fmtDate(entry.entryDate)}</bdi> },
        { term: t("branch"), value: <bdi>{branchName(entry.branchId)}</bdi> },
        { term: tp("currency"), value: <bdi dir="ltr">{paperCurrency("SDG", locale === "en")}</bdi> },
        ...(about.length < 2 ? about : []),
      ] }}
      party={about.length < 2 ? null : { title: tp("box.describes"), rows: about }}
      status={{ label: ta(`status.${entry.status}`), tone: entry.status === "posted" ? "ok" : entry.status === "draft" ? "draft" : "void" }}
      notes={[...(part ? [{ label: tp("part"), value: <strong data-testid="journal-part">{partNote}</strong> }] : [])]}
      signatures={part ? [] : [tp("sign.preparedBy"), tp("sign.reviewedBy"), tp("sign.approvedBy")]}
      footer={letterhead.footer}
    >
      {(close) => (
        <PrintTable close={close} label={t("editTitle")} rows={entry.lines.map((l, i) => ({ ...l, i }))} rowKey={(l) => String(l.i)} numbered
          foot={{ account: part ? tp("partTotal") : t("totals"), debit: <bdi dir="ltr">{fmt(sum("debit"))}</bdi>, credit: <bdi dir="ltr">{fmt(sum("credit"))}</bdi> }}
          columns={[
            { key: "account", header: t("account"), cell: (l) => <><bdi dir="ltr">{byId.get(l.accountId)?.code ?? ""}</bdi> <bdi>{accountName(l.accountId)}</bdi>
              {l.counterpartyBranchId ? <> · {t("counterparty", { branch: branchName(l.counterpartyBranchId) })}</> : null}</> },
            { key: "memo", header: t("memo"), cell: (l) => (l.memo ? <bdi>{l.memo}</bdi> : "") },
            { key: "debit", header: t("debit"), num: true, cell: (l) => (Number(l.debit) ? <bdi dir="ltr">{fmt(l.debit)}</bdi> : "") },
            { key: "credit", header: t("credit"), num: true, cell: (l) => (Number(l.credit) ? <bdi dir="ltr">{fmt(l.credit)}</bdi> : "") },
          ]} />
      )}
    </PrintDocument>
    </>
  );
}
