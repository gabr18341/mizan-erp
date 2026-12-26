"use client";

import { useTranslations } from "next-intl";
import type { ReactNode } from "react";
import { recordedIn } from "@/lib/actions/recorded-read";
import type { ActionResult } from "@/lib/actions/result";
import { hrefWithBranch } from "@/lib/branch/current-branch";
import { useKeepBranch } from "@/lib/hooks/useKeepBranch";
import { Button } from "./Button";
import { Raised } from "./Raised";

/**
 * «محاولتك السابقة سُجّلت برقم …»: an earlier press of this form, whose answer was lost, recorded something else than what is on the screen
 * (useDocumentRequestId, useCreateOnce): a warning note on a page, a line in a dialog. It says what was recorded, links to it, and says what the next press will do.
 */
export function RecordedBefore({ answer, open, list, about, use, onNew }: {
  /** the refusal (`earlier` of the hook); null = nothing to say */
  answer: ActionResult<unknown> | null;
  /** the record's page by its id; absent = it has none, or this member may not open it */
  open?: (id: string) => string;
  /** the list to look in when the record could not be named: opened for ALL his branches, since which one it is in is not known either (R42) */
  list?: string;
  /** what tells the record apart, when only the form can say it (its branch, its parent); absent = what was read with it */
  about?: string;
  /** a button that takes the record named, instead of the link */
  use?: ReactNode;
  /** «ابدأ مستنداً جديداً», when a colleague recorded this very document: every press of this form is refused until it is another one */
  onNew?: () => void;
}): ReactNode {
  // nothing to say on almost every render: the parts that read the address are not even mounted
  return answer && !answer.ok ? <Said answer={answer} open={open} list={list} about={about} use={use} onNew={onNew} /> : null;
}

/** These statuses have a sentence of their own; any other is a document's. */
const OWN = /^(made|found|taken|replaces|company|extended|requested|rejected|colleague|applied)$/;

function Said({ answer, open, list, about, use, onNew }: Omit<Parameters<typeof RecordedBefore>[0], "answer"> & { answer: Extract<ActionResult<unknown>, { ok: false }> }) {
  const t = useTranslations("errors.recorded");
  const keep = useKeepBranch();
  const was = recordedIn(answer);
  const label = was?.label ?? "none";
  const key = !was ? "unknown" : OWN.test(was.status) ? was.status : /^(cancelled|reversed|undone)$/.test(was.status) ? "cancelled"
    : was.label === null ? "unknown" : /^(other|same)$/.exec((answer.detail as { by?: string }).by ?? "")?.[0] ?? "posted";
  // a hidden document has no page this member may open
  const href = was && open && was.status !== "hidden" ? open(was.id) : list;
  const link = href ? <Button variant="ghost" href={href === list ? hrefWithBranch(list, null) : keep(href)}>{href === list ? t("list") : t("open", { label })}</Button> : undefined;
  return (
    <Raised kind="warning" of={answer} action={key === "same" && onNew ? <>{link}<Button variant="ghost" onClick={onNew}>{t("startNew")}</Button></> : use ?? link}>
      <span data-testid="recorded-before">{t(key, { label, about: (about ?? was?.about) || "none" })}</span>
    </Raised>
  );
}
