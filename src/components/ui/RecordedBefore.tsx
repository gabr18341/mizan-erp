"use client";

import { useTranslations } from "next-intl";
import type { ReactNode } from "react";
import { recordedIn } from "@/lib/actions/recorded";
import type { ActionResult } from "@/lib/actions/result";
import { useKeepBranch } from "@/lib/hooks/useKeepBranch";
import { Banner } from "./Banner";
import { Button } from "./Button";

/**
 * «محاولتك السابقة سُجّلت برقم …»: an earlier press of this form, whose answer was lost, recorded something else than what is on the screen
 * (useDocumentRequestId, useCreateOnce). It says what was recorded, links to it, and says what the next press will do.
 */
export function RecordedBefore({ answer, open, list }: {
  /** the refusal (`earlier` of the hook), or the success of a press that was recorded before; null = nothing to say */
  answer: ActionResult<unknown> | null;
  /** the record's page by its id; absent = it has none, or this member may not open it */
  open?: (id: string) => string;
  /** the list to look in when the record could not be named */
  list?: string;
}): ReactNode {
  // nothing to say on almost every render: the parts that read the address are not even mounted
  return answer ? <Said answer={answer} open={open} list={list} /> : null;
}

/** These statuses have a sentence of their own; any other is a document's. */
const OWN = ["made", "taken", "replaces", "company", "extended", "sent", "rejected", "colleague"];

function Said({ answer, open, list }: { answer: ActionResult<unknown>; open?: (id: string) => string; list?: string }) {
  const t = useTranslations("errors.recorded");
  const keep = useKeepBranch();
  if (answer.ok) return <Banner tone="info"><span data-testid="recorded-before">{t("before")}</span></Banner>;
  const was = recordedIn(answer);
  const label = was?.label ?? "none";
  const by = (answer.detail as { by?: string } | undefined)?.by;
  const key = !was ? "unknown" : OWN.includes(was.status) ? was.status : was.status === "applied" ? "import"
    : ["cancelled", "reversed", "undone"].includes(was.status) ? "cancelled" : was.label === null ? "unknown" : by === "other" ? "other" : "posted";
  // a hidden document has no page this member may open
  const href = was && open && was.status !== "hidden" ? open(was.id) : list;
  return (
    <Banner tone="warn" action={href ? <Button variant="ghost" href={href.startsWith("#") ? href : keep(href)}>{href === list ? t("list") : t("open", { label })}</Button> : undefined}>
      <span data-testid="recorded-before">{t(key, { label })}</span>
    </Banner>
  );
}
