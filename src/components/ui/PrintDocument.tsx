import type { ReactNode } from "react";
import type { PrintCompany } from "@/lib/print/company";

/**
 * Unified printing: one printed document for every paper a business hands over (sales and purchase invoices, quotes, returns, orders,
 * receipt and payment vouchers, stock vouchers, journal entries, payslips, statements). Five areas, the same on every document:
 *  1. the letterhead: the logo when the company uploaded one (nothing in its place otherwise), the legal name, the English name, the tax
 *     number and the commercial registration and the contact line; facing it the document's title, its number under it and its status;
 *  2. two facing boxes (the owner's layout, 2026-12-23), labels in one column and values in another: the document's data (`data`: its number,
 *     dates, currency, references, branch, status) and whom or what it concerns (`party`: customer, supplier, employee, warehouse). A
 *     document with no party has one box across the page, its rows in two columns. A value that is not there has no row;
 *  3. the body (children): a PrintTable of lines (its head repeats on every page), PrintFacts, PrintAmount;
 *  4. the end of the document: the totals, the amount in words, notes and terms; it never splits across two pages, nor parts from the signatures; what follows from the
 *     totals (`after`: the payments) comes under it, with the signatures;
 *  5. who did what and when (`trail`), the signature lines and the closing line («printed by Mizan on …»); the page number («page 1 of 3») is drawn in the page margin by
 *     the @page rule of PrintAction.
 * A document that is not in force (status tone "void" or "draft") says so on EVERY page: its status word is drawn large and light across
 * each sheet (a fixed box repeats on every printed page), so page 3 of a cancelled invoice cannot pass as a valid one.
 * `screen` shows it on screen too (the public share page, inside PaperFrame); without it the document exists on paper only and the page's
 * own screen (wrapped in NoPrint) is what the user sees; PrintAction with scope "document" prints it alone. Every text arrives translated.
 */
export type PrintLabels = { taxNumber: string; commercialRegistration: string; number: string; branch: string; status: string; phone: string; address: string };
export type PrintTerm = { term: ReactNode; value: ReactNode; testId?: string };
/** One of the two facing boxes of the head: its heading and its rows. */
export type PrintBox = { title: ReactNode; rows: PrintTerm[] };
export type PrintTotal = { term: ReactNode; value: ReactNode; grand?: boolean; testId?: string };
export type PrintStatus = { label: ReactNode; tone?: "ok" | "draft" | "void" };
/** One step of the document's life: what, by whom, when (a stock document's TimelineStep). */
export type PrintStep = { key: string; label: string; who?: string; when?: string };

export function PrintDocument({
  company, logo, labels, title, number, numberTerm, data, party, status, notice, children, totals = [], words = [], notes = [], after,
  trail = [], signatures = [], signFields = [], footer, screen = false, testId,
}: {
  company: PrintCompany;
  /** the company's logo (a signed URL or a data URL); null or absent = the name alone */
  logo?: string | null;
  labels: PrintLabels;
  title: ReactNode;
  number?: ReactNode;
  /** what the number is called in the first box («الرقم» by default); null = the box does not repeat it (a statement's day is a row already) */
  numberTerm?: ReactNode | null;
  /** the first box: the date, due date, reference... The number stands before them, the issuing branch and the status after them. */
  data: PrintBox;
  /** the second box: the customer, the supplier, the employee, the warehouse; none = the first box takes the whole width */
  party?: PrintBox | null;
  status?: PrintStatus;
  /** a notice under the letterhead (a cancelled or expired document says so on paper too) */
  notice?: ReactNode;
  /** the body; a function when it is a table of lines that may run over pages: it is given the document's close, for the table's `close` */
  children?: ReactNode | ((close: ReactNode) => ReactNode);
  totals?: PrintTotal[];
  /** the amount in words, with its label (two on a page in both languages) */
  words?: { label: ReactNode; value: ReactNode }[];
  /** notes, terms, the reason of a return... each with its heading */
  notes?: { label: ReactNode; value: ReactNode }[];
  /** what follows from the totals (the payments), under them */
  after?: ReactNode;
  /** who created, sent, approved or cancelled it, and when */
  trail?: PrintStep[];
  /** the signature lines, by role («المستلم», «المحاسب»...) */
  signatures?: ReactNode[];
  /** what each signer writes beside his signature («الاسم», «التاريخ»): a labelled line each, under every signature */
  signFields?: ReactNode[];
  footer?: ReactNode;
  screen?: boolean;
  testId?: string;
}) {
  const Title = screen ? "h1" : "p";
  const hasEnd = totals.length > 0 || words.length > 0 || notes.length > 0;
  const rows: PrintTerm[] = [
    ...(number && numberTerm !== null ? [{ term: numberTerm ?? labels.number, value: <bdi dir="ltr">{number}</bdi> }] : []),
    ...data.rows,
    ...(company.branch.length > 0 ? [{ term: labels.branch, value: <Parts parts={company.branch} /> }] : []),
    ...(status ? [{ term: labels.status, value: status.label }] : []),
  ];
  const mark = status && status.tone && status.tone !== "ok" ? status.label : null;
  // who did what, the signatures and the footer
  const signed = (
    <>
      {trail.length > 0 ? (
        <ul className="mz-pd__trail">
          {trail.map((s) => <li key={s.key}>{s.label}{s.who ? <>: <bdi>{s.who}</bdi></> : null}{s.when ? <> <bdi dir="ltr">{s.when}</bdi></> : null}</li>)}
        </ul>
      ) : null}
      {signatures.length > 0 ? (
        <div className="mz-pd__sign">{signatures.map((s, i) => signFields.length === 0 ? <p key={i} className="mz-pd__sign-line">{s}</p> : (
          <div key={i} className="mz-pd__sign-box">
            <p className="mz-pd__sign-line">{s}</p>
            {signFields.map((f, n) => <p key={n} className="mz-pd__sign-field">{f}</p>)}
          </div>
        ))}</div>
      ) : null}
      {footer ? <footer className="mz-pd__foot">{footer}</footer> : null}
    </>
  );
  // the close is one block: the totals and the signatures never part. With payments under the totals it is two: the totals with the last
  // lines, then the payments with the signatures (one block of all of it could leave page 1 with nothing under the head)
  const close = (
    <div className="mz-pd__close">
      {hasEnd ? (
        <div className="mz-pd__end">
          <div className="mz-pd__aside">
            {words.map((w, i) => <p key={i} className="mz-pd__words"><span className="mz-pd__label">{w.label}</span> {w.value}</p>)}
            {notes.map((n, i) => <div key={i} className="mz-pd__note">{n.label ? <p className="mz-pd__label">{n.label}</p> : null}<div>{n.value}</div></div>)}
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
      {after ? null : signed}
    </div>
  );
  return (
    <article className={`mz-pd ${screen ? "mz-pd--screen" : "mz-pd--paper"}`} data-testid={testId}>
      {mark ? <div className="mz-pd__mark" aria-hidden="true"><span style={{ fontSize: `${markSize(mark)}pt` }}>{mark}</span></div> : null}
      <header className="mz-pd__head">
        <Letterhead company={company} logo={logo} labels={labels} />
        <div className="mz-pd__doc">
          <Title className="mz-pd__title">{title}{number ? <> <bdi dir="ltr" className="mz-pd__number">{number}</bdi></> : null}</Title>
          {status ? <span className={`mz-pd__status mz-pd__status--${status.tone ?? "ok"}`}>{status.label}</span> : null}
        </div>
      </header>
      {notice ? <div className="mz-pd__notice">{notice}</div> : null}
      <Boxes data={{ title: data.title, rows }} party={party} />
      {typeof children === "function" ? <div className="mz-pd__body">{children(close)}</div> : <>{children ? <div className="mz-pd__body">{children}</div> : null}{close}</>}
      {after ? <div className="mz-pd__close"><div className="mz-pd__body">{after}</div>{signed}</div> : null}
    </article>
  );
}

/** Several documents printed together (T012): each starts a sheet of its own. */
export function PrintPapers({ children }: { children: ReactNode }) {
  return <div className="mz-papers">{children}</div>;
}

/** The status word fits the sheet corner to corner, «منتهي الصلاحية» as «ملغاة». */
const markSize = (mark: ReactNode) => Math.min(84, Math.floor(800 / (typeof mark === "string" ? mark.length : 16)));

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
            {company.taxNumber ? <span data-testid="print-tax-number"><bdi>{labels.taxNumber}</bdi>: <bdi dir="ltr">{company.taxNumber}</bdi></span> : null}
            {company.commercialRegistration ? <span><bdi>{labels.commercialRegistration}</bdi>: <bdi dir="ltr">{company.commercialRegistration}</bdi></span> : null}
          </p>
        ) : null}
        {!compact && company.contact.length > 0 ? <p className="mz-pd__contact"><Parts parts={company.contact} /></p> : null}
      </div>
    </div>
  );
}

/** The parts of one line, spaced apart (never a sign that would hang at the end of a line that wraps). */
function Parts({ parts }: { parts: string[] }) {
  return <span className="mz-pd__parts">{parts.map((part, i) => <bdi key={i}>{part}</bdi>)}</span>;
}

/** The two facing boxes of the head; one across the page, its rows in two columns, when there is nothing for the second. */
function Boxes({ data, party }: { data: PrintBox; party?: PrintBox | null }) {
  const boxes = [data, party].filter((b): b is PrintBox => !!b && b.rows.length > 0);
  if (boxes.length === 0) return null;
  return (
    <div className={`mz-pd__boxes${boxes.length === 1 ? " mz-pd__boxes--one" : ""}`}>
      {boxes.map((b, i) => (
        <section key={i} className="mz-pd__box">
          <p className="mz-pd__box-title">{b.title}</p>
          <Terms items={b.rows} className="mz-pd__rows" />
        </section>
      ))}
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
 * scope (period, branch, when printed: reportScope of components/print-scope). Shown on paper only; the page's own table prints under it
 * (PrintAction scope "report"). Put it LAST in the page's Stack: the print styles draw it first, and the screen's own heading stays the first
 * text of the page in the document. A statement (`party`) is a document of one customer or supplier: its scope and its party stand in the two
 * facing boxes of PrintDocument; any other report keeps one compact line, its table needs the room.
 */
export function PrintReportHeader({ company, logo, labels, title, scope = [], scopeTitle, party, notice }: {
  company: PrintCompany; logo?: string | null; labels: PrintLabels; title: ReactNode; scope?: PrintTerm[];
  /** a statement's boxes: the heading of its data, and whose account it is */
  scopeTitle?: ReactNode; party?: PrintBox;
  /** under the letterhead, as on a document: a report that must not leave the company says so */
  notice?: ReactNode;
}) {
  return (
    <div className="mz-pd-report">
      <div className="mz-pd__head mz-pd__head--compact">
        <Letterhead company={company} logo={logo} labels={labels} compact />
        <div className="mz-pd__doc"><h1 className="mz-pd__title">{title}</h1></div>
      </div>
      {notice ? <div className="mz-pd__notice">{notice}</div> : null}
      {party ? <Boxes data={{ title: scopeTitle, rows: scope }} party={party} /> : scope.length > 0 ? <Terms items={scope} className="mz-pd-report__scope" /> : null}
    </div>
  );
}

export type PrintColumn<T> = { key: string; header: ReactNode; num?: boolean; hidden?: boolean; cell: (row: T, index: number) => ReactNode };

/**
 * The lines of a printed document: a plain table whose head repeats at the top of every page and whose rows never split. `numbered` adds
 * the line number; `foot` fills the closing row by column key (a statement's totals). `close` = what must never stand on a page of its own
 * (PrintDocument gives it: totals, signatures): it is the table's last row, in one group with the last two lines, and a group is never split.
 * Asking the browser not to break BETWEEN the table and what follows is not enough: Chrome keeps that promise on the first page only.
 */
export function PrintTable<T>({ label, columns, rows, rowKey, rowTestId, numbered = false, foot, empty, close }: {
  label: string; columns: PrintColumn<T>[]; rows: T[]; rowKey: (row: T) => string; rowTestId?: (row: T) => string; numbered?: boolean;
  foot?: Partial<Record<string, ReactNode>>; empty?: ReactNode; close?: ReactNode;
}) {
  const cols = columns.filter((c) => !c.hidden);
  const span = cols.length + (numbered ? 1 : 0);
  const row = (r: T, i: number) => (
    <tr key={rowKey(r)} data-testid={rowTestId?.(r)}>
      {numbered ? <td className="mz-pd-table__no">{i + 1}</td> : null}
      {cols.map((c) => <td key={c.key} className={c.num ? "mz-pd-table__num" : undefined}>{c.cell(r, i)}</td>)}
    </tr>
  );
  const none = rows.length === 0 && empty ? <tr><td colSpan={span}>{empty}</td></tr> : null;
  const footRow = foot ? (
    <tr className="mz-pd-table__foot">
      {numbered ? <td /> : null}
      {cols.map((c) => <td key={c.key} className={c.num ? "mz-pd-table__num" : undefined}>{foot[c.key] ?? null}</td>)}
    </tr>
  ) : null;
  const tail = close ? Math.max(rows.length - 2, 0) : rows.length;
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
          {none}
          {rows.slice(0, tail).map(row)}
          {close ? null : footRow}
        </tbody>
        {close ? (
          <tbody className="mz-pd-table__tail">
            {rows.slice(tail).map((r, i) => row(r, tail + i))}
            {footRow}
            <tr className="mz-pd-table__close"><td colSpan={span}>{close}</td></tr>
          </tbody>
        ) : null}
      </table>
    </div>
  );
}

/** A section heading inside a printed document's body (the payments, the allocations). */
export function PrintHeading({ children }: { children: ReactNode }) {
  return <p className="mz-pd__heading">{children}</p>;
}

/** A text of several lines as it was written: each line on its own, a blank one kept. */
export function PrintLines({ text }: { text: string }) {
  return <>{text.trim().split(/\r\n|\r|\n/).map((line, i) => <p key={i}><bdi>{line || "\u00a0"}</bdi></p>)}</>;
}

/** A word beside a figure of the head's boxes (what it leaves out), smaller and lighter than the figure. */
export function PrintNote({ children }: { children: ReactNode }) {
  return <small className="mz-pd__beside">{children}</small>;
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
