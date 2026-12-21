import type { ReactNode } from "react";
import type { PrintCompany } from "@/lib/print/company";

/**
 * Unified printing: one printed document for every paper a business hands over (sales and purchase invoices, quotes, returns, orders,
 * receipt and payment vouchers, stock vouchers, journal entries, payslips, statements). Five areas, the same on every document:
 *  1. the letterhead: the logo when the company uploaded one (nothing in its place otherwise), the legal name, the English name, the tax
 *     number and the commercial registration, the contact line and the issuing branch; beside it the document's title, number, dates and
 *     status;
 *  2. the start of the document: the parties (customer, supplier, employee, warehouse) in boxes;
 *  3. the body (children): a PrintTable of lines (its head repeats on every page), PrintFacts, PrintAmount;
 *  4. the end of the document: the totals, the amount in words, notes and terms; it never splits across two pages;
 *  5. the signature lines and the closing line («printed by Mizan on …»); the page number («page 1 of 3») is drawn in the page margin by
 *     the @page rule of PrintAction.
 * `screen` shows it on screen too (the public share page, inside PaperFrame); without it the document exists on paper only and the page's
 * own screen (wrapped in NoPrint) is what the user sees; PrintAction with scope "document" prints it alone. Every text arrives translated.
 */
export type PrintLabels = { taxNumber: string; commercialRegistration: string };
export type PrintTerm = { term: ReactNode; value: ReactNode; testId?: string };
export type PrintParty = { label: ReactNode; name: ReactNode; lines?: ReactNode[] };
export type PrintTotal = { term: ReactNode; value: ReactNode; grand?: boolean; testId?: string };
export type PrintStatus = { label: ReactNode; tone?: "ok" | "draft" | "void" };

export function PrintDocument({
  company, logo, labels, title, number, meta = [], status, notice, parties = [], children, totals = [], words, notes = [], aside,
  signatures = [], footer, screen = false, testId,
}: {
  company: PrintCompany;
  /** the company's logo (a signed URL or a data URL); null or absent = the name alone */
  logo?: string | null;
  labels: PrintLabels;
  title: ReactNode;
  number?: ReactNode;
  /** the date, due date, reference... beside the title */
  meta?: PrintTerm[];
  status?: PrintStatus;
  /** a notice under the letterhead (a cancelled or expired document says so on paper too) */
  notice?: ReactNode;
  parties?: PrintParty[];
  children?: ReactNode;
  totals?: PrintTotal[];
  /** the amount in words, with its label */
  words?: { label: ReactNode; value: ReactNode } | null;
  /** notes, terms, the reason of a return... each with its heading */
  notes?: { label: ReactNode; value: ReactNode }[];
  /** anything else beside the totals (a QR) */
  aside?: ReactNode;
  /** the signature lines, by role («المستلم», «المحاسب»...) */
  signatures?: ReactNode[];
  footer?: ReactNode;
  screen?: boolean;
  testId?: string;
}) {
  const Title = screen ? "h1" : "p";
  const hasEnd = totals.length > 0 || !!words || notes.length > 0 || !!aside;
  return (
    <article className={`mz-pd ${screen ? "mz-pd--screen" : "mz-pd--paper"}`} data-testid={testId}>
      <header className="mz-pd__head">
        <Letterhead company={company} logo={logo} labels={labels} />
        <div className="mz-pd__doc">
          <Title className="mz-pd__title">{title}{number ? <> <bdi dir="ltr" className="mz-pd__number">{number}</bdi></> : null}</Title>
          {meta.length > 0 ? <Terms items={meta} className="mz-pd__meta" /> : null}
          {status ? <span className={`mz-pd__status mz-pd__status--${status.tone ?? "ok"}`}>{status.label}</span> : null}
        </div>
      </header>
      {notice ? <div className="mz-pd__notice">{notice}</div> : null}
      {parties.length > 0 ? (
        <div className="mz-pd__parties">
          {parties.map((p, i) => (
            <section key={i} className="mz-pd__party">
              <p className="mz-pd__label">{p.label}</p>
              <p className="mz-pd__party-name">{p.name}</p>
              {(p.lines ?? []).map((l, j) => <p key={j}>{l}</p>)}
            </section>
          ))}
        </div>
      ) : null}
      {children ? <div className="mz-pd__body">{children}</div> : null}
      {hasEnd ? (
        <div className="mz-pd__end">
          <div className="mz-pd__aside">
            {words ? <p className="mz-pd__words"><span className="mz-pd__label">{words.label}</span> {words.value}</p> : null}
            {notes.map((n, i) => <div key={i} className="mz-pd__note">{n.label ? <p className="mz-pd__label">{n.label}</p> : null}<div>{n.value}</div></div>)}
            {aside}
          </div>
          {totals.length > 0 ? (
            <dl className="mz-pd__totals">
              {totals.map((r, i) => (
                <div key={i} className={`mz-pd__total${r.grand ? " mz-pd__total--grand" : ""}`}>
                  <dt>{r.term}</dt>
                  <dd data-testid={r.testId}>{r.value}</dd>
                </div>
              ))}
            </dl>
          ) : null}
        </div>
      ) : null}
      {signatures.length > 0 ? (
        <div className="mz-pd__sign">{signatures.map((s, i) => <p key={i} className="mz-pd__sign-line">{s}</p>)}</div>
      ) : null}
      {footer ? <footer className="mz-pd__foot">{footer}</footer> : null}
    </article>
  );
}

function Letterhead({ company, logo, labels, compact = false }: { company: PrintCompany; logo?: string | null; labels: PrintLabels; compact?: boolean }) {
  return (
    <div className="mz-pd__co">
      {/* a signed URL of the company's own upload (private bucket): next/image would proxy and cache it; the print needs the file itself */}
      {/* eslint-disable-next-line @next/next/no-img-element */}
      {logo ? <img className="mz-pd__logo" src={logo} alt="" /> : null}
      <div className="mz-pd__co-text">
        <p className="mz-pd__name"><bdi>{company.title}</bdi></p>
        {company.nameEn ? <p className="mz-pd__name-en"><bdi dir="ltr">{company.nameEn}</bdi></p> : null}
        {company.taxNumber || company.commercialRegistration ? (
          <p className="mz-pd__ids">
            {company.taxNumber ? <span data-testid="print-tax-number">{labels.taxNumber}: <bdi dir="ltr">{company.taxNumber}</bdi></span> : null}
            {company.commercialRegistration ? <span>{labels.commercialRegistration}: <bdi dir="ltr">{company.commercialRegistration}</bdi></span> : null}
          </p>
        ) : null}
        {!compact && company.contact ? <p className="mz-pd__contact"><bdi>{company.contact}</bdi></p> : null}
        {!compact && company.branch ? <p className="mz-pd__contact"><bdi>{company.branch}</bdi></p> : null}
      </div>
    </div>
  );
}

function Terms({ items, className }: { items: PrintTerm[]; className: string }) {
  return (
    <dl className={className}>
      {items.map((m, i) => (
        <div key={i} className={`${className}-row`}>
          <dt>{m.term}</dt>
          <dd data-testid={m.testId}>{m.value}</dd>
        </div>
      ))}
    </dl>
  );
}

/**
 * The print header of a report or a statement (A4 landscape): the letterhead on one line (no contact lines), the report's title and its
 * scope (period, branch, currency, when printed). Shown on paper only; the page's own table prints under it (PrintAction scope "report").
 */
export function PrintReportHeader({ company, logo, labels, title, scope = [] }: {
  company: PrintCompany; logo?: string | null; labels: PrintLabels; title: ReactNode; scope?: PrintTerm[];
}) {
  return (
    <div className="mz-pd-report">
      <div className="mz-pd__head mz-pd__head--compact">
        <Letterhead company={company} logo={logo} labels={labels} compact />
        <div className="mz-pd__doc"><p className="mz-pd__title">{title}</p></div>
      </div>
      {scope.length > 0 ? <Terms items={scope} className="mz-pd-report__scope" /> : null}
    </div>
  );
}

export type PrintColumn<T> = { key: string; header: ReactNode; num?: boolean; hidden?: boolean; cell: (row: T, index: number) => ReactNode };

/**
 * The lines of a printed document: a plain table whose head repeats at the top of every page and whose rows never split. `numbered` adds
 * the line number; `foot` fills the closing row by column key (a statement's totals).
 */
export function PrintTable<T>({ label, columns, rows, rowKey, rowTestId, numbered = false, foot, empty }: {
  label: string; columns: PrintColumn<T>[]; rows: T[]; rowKey: (row: T) => string; rowTestId?: (row: T) => string; numbered?: boolean;
  foot?: Partial<Record<string, ReactNode>>; empty?: ReactNode;
}) {
  const cols = columns.filter((c) => !c.hidden);
  const span = cols.length + (numbered ? 1 : 0);
  return (
    <div className="mz-pd-table-wrap">
      <table className="mz-pd-table" aria-label={label}>
        <thead>
          <tr>
            {numbered ? <th scope="col" className="mz-pd-table__no">#</th> : null}
            {cols.map((c) => <th key={c.key} scope="col" className={c.num ? "mz-pd-table__num" : undefined}>{c.header}</th>)}
          </tr>
        </thead>
        <tbody>
          {rows.length === 0 && empty ? <tr><td colSpan={span}>{empty}</td></tr> : null}
          {rows.map((r, i) => (
            <tr key={rowKey(r)} data-testid={rowTestId?.(r)}>
              {numbered ? <td className="mz-pd-table__no">{i + 1}</td> : null}
              {cols.map((c) => <td key={c.key} className={c.num ? "mz-pd-table__num" : undefined}>{c.cell(r, i)}</td>)}
            </tr>
          ))}
        </tbody>
        {foot ? (
          <tfoot className="mz-pd-table__foot">
            <tr>
              {numbered ? <td /> : null}
              {cols.map((c) => <td key={c.key} className={c.num ? "mz-pd-table__num" : undefined}>{foot[c.key] ?? null}</td>)}
            </tr>
          </tfoot>
        ) : null}
      </table>
    </div>
  );
}

/** A section heading inside a printed document's body (the payments, the allocations). */
export function PrintHeading({ children }: { children: ReactNode }) {
  return <p className="mz-pd__heading">{children}</p>;
}

/** Facts as label / value rows (a voucher: received from, method, for). */
export function PrintFacts({ items }: { items: PrintTerm[] }) {
  return <Terms items={items} className="mz-pd-facts" />;
}

/** The amount of a voucher in a box, figures first, the words beside them. */
export function PrintAmount({ value, words, testId }: { value: ReactNode; words?: ReactNode; testId?: string }) {
  return (
    <div className="mz-pd-amount">
      <span className="mz-pd-amount__value" data-testid={testId}>{value}</span>
      {words ? <span className="mz-pd-amount__words">{words}</span> : null}
    </div>
  );
}
