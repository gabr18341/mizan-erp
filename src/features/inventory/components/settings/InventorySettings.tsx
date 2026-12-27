"use client";

import { useTranslations } from "next-intl";
import { useState } from "react";
import { Alert, ErrorAlert } from "@/components/ui/Alert";
import { Card } from "@/components/ui/Card";
import { DataTable } from "@/components/ui/DataTable";
import { CellCheckbox, Switch } from "@/components/ui/inputs";
import { Row, Stack } from "@/components/ui/layout";
import { DescriptionList } from "@/components/ui/List";
import { Restricted } from "@/components/ui/Restricted";
import { StatusBadge } from "@/components/ui/StatusBadge";
import { Tag } from "@/components/ui/Tag";
import { Heading, PageHeader, Text } from "@/components/ui/text";
import { useActionForm } from "@/lib/hooks/useActionForm";
import { setInventoryPermissionAction, setNegativeStockAction } from "../../actions";
import { shownValue } from "./settings-model";
import type { Asked, ReasonAccountOption } from "./settings-model";
import { VoucherReasons } from "./VoucherReasons";
import type { ReasonsPreview } from "./VoucherReasons";
import type { VoucherReason } from "@/types/voucher";
import { useNotify } from "@/lib/hooks/useNotify";
import { useSettledRefresh } from "@/lib/hooks/useSettledRefresh";

export type MatrixCell = { role: string; permission: string; granted: boolean; byDefault: boolean; overridden: boolean };
export type SettingsData = {
  companyId: string;
  /** the owner changes; everyone else reads */
  isOwner: boolean;
  negativeAllowed: boolean;
  /** the roles' grants, only for a member who may read the company's overrides (settings.manage); null = not shown */
  matrix: { roles: { code: string; name: string }[]; permissions: string[]; cells: MatrixCell[] } | null;
  /** the caller's own effective inventory permissions (my_effective_permissions) */
  mine: string[];
  /** the reasons of the manual stock vouchers (null = the member may not read them), the accounts a reason may be mapped to, and who edits them (accounting.settings.manage) */
  reasons: VoucherReason[] | null;
  reasonAccounts: ReasonAccountOption[];
  canManageReasons: boolean;
};

const key = (p: string) => p.replace(/\./g, "_");
/** every inventory permission, in the order «صلاحياتك في المخزون» lists them, each with granted / not granted */
const INVENTORY_PERMS = ["inventory.transfer", "inventory.count", "inventory.count.post", "inventory.adjust", "inventory.opening", "inventory.cost.view",
  "inventory.items.manage", "inventory.prices.manage", "inventory.voucher", "inventory.voucher.post", "inventory.delivery.post", "inventory.receipt.post"] as const;
const without = <T,>(o: Record<string, T>, id: string) => Object.fromEntries(Object.entries(o).filter(([k]) => k !== id)) as Record<string, T>;

/**
 * The inventory section of the settings (T003 9c): the five overridable permissions per role with the company's overrides
 * (role_override_set, owner only), the allow_negative_stock switch (company_update_settings, owner only; absent = allowed), and the
 * caller's own effective inventory permissions. Each change is one RPC; the RPCs decide and audit; the page reads again after it.
 */
export function InventorySettings({ data, reasonsPreview }: { data: SettingsData; reasonsPreview?: ReasonsPreview }) {
  const t = useTranslations("settings.inventory");
  const { refresh, settling } = useSettledRefresh();
  const notify = useNotify();
  const perm = useActionForm(setInventoryPermissionAction);
  const neg = useActionForm(setNegativeStockAction);
  // each control's asked value, kept until its own answer is on the page (N-3: two changes may be in flight; another control's refresh
  // never shows this one's old value); a refusal drops it, so the server's value shows again
  const [asked, setAsked] = useState<Record<string, Asked>>({});
  /** its answer is on the way, or the page that shows it is */
  const waits = (id: string, server: boolean) => !!asked[id] && (asked[id].inFlight || (settling && asked[id].value !== server));
  const label = (p: string) => t(`permissions.perms.${key(p)}.label`);

  async function change(id: string, value: boolean, serverWas: boolean, send: () => Promise<{ ok: boolean } | undefined>, saved: () => string) {
    setAsked((a) => ({ ...a, [id]: { value, serverWas, inFlight: true } }));
    const res = await send();
    if (res?.ok) { setAsked((a) => ({ ...a, [id]: { value, serverWas, inFlight: false } })); notify.success(saved()); refresh(); }
    else setAsked((a) => without(a, id));
  }
  const toggle = (c: MatrixCell, role: string, granted: boolean) =>
    change(`${c.role}:${c.permission}`, granted, c.granted, () => perm.submit({ companyId: data.companyId, role: c.role, permission: c.permission as never, granted }),
      () => t("permissions.saved", { granted: String(granted), permission: label(c.permission), role }));
  const setNegative = (allowed: boolean) =>
    change("negative", allowed, data.negativeAllowed, () => neg.submit({ companyId: data.companyId, allowed }), () => (allowed ? t("negative.savedOn") : t("negative.savedOff")));
  const negShown = shownValue(data.negativeAllowed, asked.negative);

  const m = data.matrix;
  return (
    <Stack gap="lg">
      <PageHeader eyebrow={t("eyebrow")} title={t("title")} intro={t("intro")} />
      <Alert tone="info">{t("ownerOnly")}</Alert>
      <ErrorAlert error={perm.error ?? neg.error} refusal={perm.error ? perm.refusal : neg.refusal} />
      <Card>
        <Stack>
          <Heading>{t("negative.title")}</Heading>
          <Switch label={t("negative.label")} hint={t("negative.hint")} checked={negShown} disabled={!data.isOwner} pending={waits("negative", data.negativeAllowed)}
            onChange={(v) => void setNegative(v)} />
          <Text variant="meta">{data.negativeAllowed ? t("negative.on") : t("negative.off")}</Text>
        </Stack>
      </Card>
      {m ? (
        <Card>
          <Stack>
            <Heading>{t("permissions.title")}</Heading>
            <Text>{t("permissions.intro")}</Text>
            <DataTable label={t("permissions.title")} rows={m.permissions} rowKey={(p) => p} columns={[
              { key: "perm", header: t("permissions.title"), kind: "name", cell: (p) => <Stack><Text as="span">{label(p)}</Text><Text variant="meta" as="span">{t(`permissions.perms.${key(p)}.desc`)}</Text></Stack> },
              ...m.roles.map((r) => ({
                key: r.code, header: r.name, cell: (p: string) => {
                  const c = m.cells.find((x) => x.role === r.code && x.permission === p);
                  if (!c) return <Text variant="meta" as="span">{t("permissions.notApplicable")}</Text>;
                  return (
                    <Row>
                      <CellCheckbox label={t("permissions.cell", { permission: label(p), role: r.name })} checked={shownValue(c.granted, asked[`${c.role}:${p}`])}
                        disabled={!data.isOwner} pending={waits(`${c.role}:${p}`, c.granted)} onChange={(v) => void toggle(c, r.name, v)} />
                      {c.overridden ? <Tag>{t("permissions.changed")}</Tag> : null}
                    </Row>
                  );
                },
              })),
            ]} />
          </Stack>
        </Card>
      ) : (
        <Restricted title={t("permissions.title")}>{t("permissions.restricted")}</Restricted>
      )}
      <VoucherReasons companyId={data.companyId} reasons={data.reasons} accounts={data.reasonAccounts} canManage={data.canManageReasons} preview={reasonsPreview} />
      <Card aria-label={t("mine.title")}>
        <Stack>
          <Heading>{t("mine.title")}</Heading>
          <Text variant="meta">{t("mine.intro")}</Text>
          <DescriptionList items={INVENTORY_PERMS.map((p) => ({ term: t(`mine.keys.${key(p)}`),
            value: data.mine.includes(p) ? <StatusBadge tone="posted">{t("mine.granted")}</StatusBadge> : <StatusBadge tone="draft">{t("mine.notGranted")}</StatusBadge> }))} />
        </Stack>
      </Card>
    </Stack>
  );
}
