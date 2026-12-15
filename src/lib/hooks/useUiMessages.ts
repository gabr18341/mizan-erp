"use client";

import { useTranslations } from "next-intl";

export type DateMessages = {
  placeholder: string; format: string; notReal: string; required: string; pick: string;
  /** "not before 01/12/2026", given the limit as day/month/year */
  before: (date: string) => string;
  after: (date: string) => string;
};
export type { SelectMessages } from "@/components/ui/SearchSelect";
export type QuantityMessages = { comma: string; format: string; grouping: string; whole: string; decimals: (n: number) => string };

/**
 * The texts the shared components need, from the i18n `ui` namespace (ICU plurals, both languages). The components themselves hold
 * no sentence (src/components/ui/README.md); a screen calls this once and passes the parts it uses.
 */
export function useUiMessages() {
  const t = useTranslations("ui");
  const date: DateMessages = {
    placeholder: t("date.placeholder"), format: t("date.format"), notReal: t("date.notReal"), required: t("date.required"), pick: t("date.pick"),
    before: (d) => t("date.before", { date: d }), after: (d) => t("date.after", { date: d }),
  };
  const quantity: QuantityMessages = {
    comma: t("quantity.comma"), format: t("quantity.format"), grouping: t("quantity.grouping"), whole: t("quantity.whole"),
    decimals: (n) => (n === 0 ? t("quantity.whole") : t("quantity.decimals", { n })),
  };
  return {
    date,
    quantity,
    /** DataTable errorSummary */
    tableErrors: (count: number) => t("table.errorSummary", { count }),
    /** FileInput messages (the drop zone) */
    file: { drop: t("file.drop"), or: t("file.or"), release: t("file.release"), wrongType: t("file.wrongType"), oneFile: t("file.oneFile") },
    /** SearchSelect messages */
    select: { empty: t("select.empty"), clear: t("select.clear"), count: (count: number) => t("select.count", { count }), more: (count: number) => t("select.more", { count }) },
    /** ItemPicker countLabel */
    pickerCount: (count: number) => t("picker.count", { count }),
    /** LineItemsGrid addedMessage / removedMessage */
    lineAdded: (count: number) => t("grid.added", { count }),
    lineRemoved: (count: number) => t("grid.removed", { count }),
    /** FormDialog / ConfirmDialog / Dialog `stall.message` */
    stalled: t("dialog.stalled"),
    /** LeaveGuard messages */
    leave: { title: t("leave.title"), body: t("leave.body"), stay: t("leave.stay"), leave: t("leave.leave"), close: t("leave.close") },
    /** NotFound messages (the 404 screen) */
    notFound: {
      eyebrow: t("notFound.eyebrow"), title: t("notFound.title"), body: t("notFound.body"), pathLabel: t("notFound.pathLabel"),
      home: t("notFound.home"), back: t("notFound.back"),
    },
  };
}
