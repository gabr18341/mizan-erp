// The words and cells every view of a stock slip shares (server): the list, a document's section, the slip and its paper.
import { getLocale, getTranslations } from "next-intl/server";
import type { ReactNode } from "react";
import { Link } from "@/components/ui/Link";
import { StatusBadge } from "@/components/ui/StatusBadge";
import { Tag } from "@/components/ui/Tag";
import { Text } from "@/components/ui/text";
import { hrefWithBranch } from "@/lib/branch/current-branch";
import { slipDocument, sourceHref } from "@/lib/inventory/slips";
import type { ShellPermissions } from "@/types/platform";
import type { SlipKey, SlipRow } from "@/types/slip";
import type { Me, Person } from "@/types/stock";
import { nameOf, unbroken } from "../stock/stock-format";

/** What the slip pages know of the member and his company. */
export type SlipCtx = {
  companyId: string; /** the shell's branch, carried by every link (R42) */ branch: string | null; branchNames: Record<string, string>;
  can: ShellPermissions; allBranches: boolean; me: Me | null; /** by user id and by member id */ people: Record<string, Person>;
};
export const link = (ctx: Pick<SlipCtx, "companyId" | "branch">, path: string) => hrefWithBranch(`/${ctx.companyId}/${path}`, ctx.branch);
export const docHref = (ctx: SlipCtx, k: Pick<SlipKey, "sourceType" | "sourceId" | "direction">) => {
  const to = sourceHref(ctx.companyId, k, ctx);
  return to ? hrefWithBranch(to, ctx.branch) : null;
};

export async function slipWords() {
  const [t, roles, locale] = await Promise.all([getTranslations("inventory.slips"), getTranslations("roles"), getLocale()]);
  const personName = (p: Person) => p.email ?? (roles.has(p.role) ? roles(p.role) : p.role);
  const inOrder = (x: { nameAr: string; nameEn: string | null }) => nameOf(x, locale);
  return {
    t, locale, personName,
    /** «إذن صرف», «إذن إضافة»; the paper of goods sold before is a delivery note (T012), of goods bought before a receipt note (T013) */
    kind: (s: Pick<SlipRow, "direction"> & Partial<Pick<SlipRow, "source">>) => t(s.source === "delivery_note" && s.direction === "out" ? "kind.delivery" : s.source === "receipt_note" && s.direction === "in" ? "kind.receipt" : `kind.${s.direction}`),
    source: (s: Pick<SlipRow, "source">) => t(`source.${s.source}`),
    warehouse: (s: SlipRow) => inOrder({ nameAr: s.warehouseNameAr, nameEn: s.warehouseNameEn }),
    party: (s: SlipRow) => (s.party ? inOrder(s.party) : null),
    name: inOrder,
    /** what the document is called: its number, a shift's till and opening time, the day of a document that has no number */
    document: (s: SlipRow): string | null => { const d = slipDocument(s, t); return d && s.number && !s.shift ? unbroken(d) : d; },
    /** who recorded it: his e-mail, else his role; several people in one shift are said to be several */
    person: (ctx: SlipCtx, s: SlipRow): string => {
      if (s.users > 1) return t("several", { count: s.users });
      const id = s.shift?.cashierId && !s.createdBy ? s.shift.cashierId : s.createdBy;
      if (!id) return "—";
      if (ctx.me && (id === ctx.me.userId || id === ctx.me.memberId)) return t("you");
      const p = ctx.people[id];
      return p ? personName(p) : t("someone");
    },
  };
}
export type SlipWords = Awaited<ReturnType<typeof slipWords>>;

/** «إضافة» or «صرف»: a colour and a word. */
export const KindBadge = ({ slip, w }: { slip: Pick<SlipRow, "direction">; w: SlipWords }) => (
  <StatusBadge tone={slip.direction === "in" ? "posted" : "draft"}>{w.t(`direction.${slip.direction}`)}</StatusBadge>
);

/** The source and its document, a link for who may open it; what it undoes and how many sales it groups are said beside it. */
export function SourceOf({ slip, ctx, w, extra }: { slip: SlipRow; ctx: SlipCtx; w: SlipWords; extra?: ReactNode }) {
  const name = w.document(slip);
  const to = docHref(ctx, slip);
  return (
    <Text as="span">
      {w.source(slip)}{name ? <>{slip.shift ? " · " : " "}{to ? <Link href={to}><bdi>{name}</bdi></Link> : <bdi>{name}</bdi>}</> : null}
      {slip.note?.kind === "immediate" ? <>{" "}<Text as="span" variant="meta"><bdi dir="ltr">{slip.note.number}</bdi></Text></> : null}
      {slip.reversal ? <>{" "}<Tag>{w.t("reversal")}</Tag></> : null}
      {slip.cancelled ? <>{" "}<Tag>{w.t("cancelled")}</Tag></> : null}
      {slip.shift ? <>{" "}<Text as="span" variant="meta">{w.t("sales", { count: slip.documents })}</Text></> : null}
      {extra}
    </Text>
  );
}
