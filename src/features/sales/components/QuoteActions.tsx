"use client";

import { useTranslations } from "next-intl";
import { useRouter } from "next/navigation";
import { useState } from "react";
import type { ComponentProps } from "react";
import { ErrorAlert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { DateInput } from "@/components/ui/DateInput";
import { FixLink } from "@/components/ui/FixLink";
import { Actions, Row, Stack } from "@/components/ui/layout";
import { isStaleActionError } from "@/lib/actions/stale-action";
import type { ActionResult } from "@/lib/actions/result";
import { useUiMessages } from "@/lib/hooks/useUiMessages";
import type { QuoteStatus } from "@/types/sales";
import { convertQuoteAction, extendQuoteAction, setQuoteStatusAction } from "../quote-actions";
import { afterConvertHref, canConvert, nextStatuses, quoteErrorsOf } from "./quote-model";
import { quoteFix } from "./quote-fix";
import type { QuoteErrors } from "./quote-model";
import { ShareActions } from "./ShareActions";
import { carryBranch } from "@/lib/branch/current-branch";
import { ofThisPage, useNotify } from "@/lib/hooks/useNotify";
import { useErrorState } from "@/lib/hooks/useErrorState";
import { useSettledRefresh } from "@/lib/hooks/useSettledRefresh";

const NONE: QuoteErrors = { form: null, fields: {}, lines: {}, payments: {}, expired: false };
const LABEL = { sent: "markSent", accepted: "markAccepted", rejected: "markRejected" } as const;

/**
 * A quote's actions on its page: its status (sales_quote_save {id, status}), «حوّله إلى فاتورة» (sales_quote_to_invoice) and, for a quote
 * whose date has passed, «مدّد الصلاحية» in place (sales_quote_save {id, valid_until}) so the conversion can be pressed again here.
 * A refusal says why, with the page that fixes it (no default sales warehouse: «المخازن», and back here).
 */
export function QuoteActions({ companyId, id, branchId, status, expired, today, canChange, can, customerId, lines }: {
  companyId: string; id: string; status: QuoteStatus;
  /** the quote's branch: its invoice is of the same one */
  branchId: string;
  /** the quote's customer and lines: a refusal names the stopped item and links to it or to the customer (Task 9 fix round 1) */
  customerId: string; lines: { lineNo: number; itemId: string; name: string }[];
  /** judged on the server in the company's zone (Review Focus 1) */
  expired: boolean;
  /** the company's today: the earliest new end date */
  today: string;
  /** sales.invoice.create: change the status, extend, convert (the RPCs decide) */
  canChange: boolean;
  can: { salesCreate: boolean; salesPost: boolean };
}) {
  const t = useTranslations("sales.quotes.view");
  const tq = useTranslations("sales.quotes.errors");
  const ts = useTranslations("sales.errors");
  const te = useTranslations("errors");
  const ui = useUiMessages();
  const router = useRouter();
  const { refresh, settling } = useSettledRefresh();
  const notify = useNotify();
  const [pending, setPending] = useState<string | null>(null);
  const [errors, setErrors] = useErrorState<QuoteErrors>(NONE);
  const [until, setUntil] = useState("");
  if (!canChange) return null;

  async function act(key: string, call: () => Promise<ActionResult<unknown>>, done: (res: ActionResult<unknown> & { ok: true }) => void) {
    if (pending) return;
    setPending(key);
    setErrors(NONE);
    try {
      const res = await call();
      if (res.ok) done(res);
      // no line grid here: a line's refusal is said in the banner with its item's name (an item stopped since the quote was written)
      else setErrors(quoteErrorsOf(tq, ts, te, res, { lineName: (n) => lines.find((l) => l.lineNo === n)?.name }));
    } catch (e) {
      setErrors({ ...NONE, form: te(isStaleActionError(e) ? "staleVersion" : "network") });
    } finally {
      setPending(null);
    }
  }

  const convert = () => act("convert", () => convertQuoteAction(companyId, id), (res) => {
    notify.success(t("convertedDone"));
    router.push(carryBranch(afterConvertHref(companyId, (res.data as { invoiceId: string }).invoiceId, can, branchId), window.location.search));
  });
  const setStatus = (s: "sent" | "accepted" | "rejected") => act(s, () => setQuoteStatusAction(companyId, id, s), () => {
    notify.success(t("statusChanged"));
    refresh();
  });
  const extend = () => act("extend", () => extendQuoteAction(companyId, id, until), () => {
    setUntil("");
    notify.success(t("extended"));
    refresh();
  });
  const showExtend = (expired || errors.expired) && canConvert(status);

  return (
    <Stack>
      <ErrorAlert error={errors.form} action={<FixLink fix={quoteFix(errors.refusal, { customerId, lines })} />} />
      {showExtend ? (
        <Stack>
          <Row>
            <DateInput label={t("extendLabel")} value={until} onChange={setUntil} messages={ui.date} min={today} required />
          </Row>
          <Row><Button type="button" pending={pending === "extend" || settling} disabled={!until || !!pending} onClick={() => void extend()}>{t("extend")}</Button></Row>
        </Stack>
      ) : null}
      <Actions>
        {canConvert(status) ? (
          <Button type="button" variant="primary" icon="receipt" pending={pending === "convert"} pendingLabel={t("converting")} disabled={!!pending || settling}
            onClick={() => void convert()}>{t("convert")}</Button>
        ) : null}
        {nextStatuses(status).map((s) => (
          <Button key={s} type="button" pending={pending === s} disabled={!!pending || settling} onClick={() => void setStatus(s)}>{t(LABEL[s])}</Button>
        ))}
      </Actions>
    </Stack>
  );
}

/**
 * WhatsApp and print for a quote (as for invoices; a print changes no status). A draft quote sent on WhatsApp becomes «sent» (Open decision
 * 3) through the same status save; a failed status save is said, for the message was sent all the same.
 */
export function QuoteShare({ status, canChange, ...rest }: Omit<ComponentProps<typeof ShareActions>, "docType" | "onSent"> & {
  status: QuoteStatus;
  /** sales.invoice.create: only then is a draft marked sent (a post-only member's save would be refused) */
  canChange: boolean;
}) {
  const t = useTranslations("sales.quotes.view");
  const tq = useTranslations("sales.quotes.errors");
  const ts = useTranslations("sales.errors");
  const te = useTranslations("errors");
  const notify = useNotify();
  const { refresh } = useSettledRefresh();
  const [error, setError] = useErrorState<string | null>(null);
  // the message went; the quote still reads «مسودة» when its save failed: said, with the reason when there is one (as the purchase order)
  const onSent = status === "draft" && canChange ? async () => {
    setError(null);
    const res = await setQuoteStatusAction(rest.companyId, rest.docId, "sent").catch(() => undefined);
    if (res?.ok) notify.success(t("markedSent"), { doc: ofThisPage(rest.docId, rest.vars.number) });
    else setError(`${t("markSentFailed")}${res ? ` ${quoteErrorsOf(tq, ts, te, res).form ?? ""}` : ""}`);
    refresh();
  } : undefined;
  return <><ErrorAlert error={error} /><ShareActions {...rest} docType="sales_quote" onSent={onSent ? () => void onSent() : undefined} /></>;
}
