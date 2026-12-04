"use client";

import { useTranslations } from "next-intl";
import { useRouter } from "next/navigation";
import { useState } from "react";
import { Alert, ErrorAlert } from "@/components/ui/Alert";
import { Card } from "@/components/ui/Card";
import { DataTable } from "@/components/ui/DataTable";
import { CellCheckbox, Switch } from "@/components/ui/inputs";
import { Row, Stack } from "@/components/ui/layout";
import { DescriptionList } from "@/components/ui/List";
import { Restricted } from "@/components/ui/Restricted";
import { LiveStatus } from "@/components/ui/states";
import { StatusBadge } from "@/components/ui/StatusBadge";
import { Tag } from "@/components/ui/Tag";
import { Heading, PageHeader, Text } from "@/components/ui/text";
import { useActionForm } from "@/lib/hooks/useActionForm";
import { setInventoryPermissionAction, setNegativeStockAction } from "../../actions";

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
};

const key = (p: string) => p.replace(/\./g, "_");
/** every inventory permission, in the order «صلاحياتك في المخزون» lists them, each with granted / not granted */
const INVENTORY_PERMS = ["inventory.transfer", "inventory.count", "inventory.count.post", "inventory.adjust", "inventory.opening", "inventory.cost.view",
  "inventory.items.manage", "inventory.prices.manage"] as const;
const without = <T,>(o: Record<string, T>, id: string) => Object.fromEntries(Object.entries(o).filter(([k]) => k !== id)) as Record<string, T>;

/**
 * The inventory section of the settings (T003 9c): the five overridable permissions per role with the company's overrides
 * (role_override_set, owner only), the allow_negative_stock switch (company_update_settings, owner only; absent = allowed), and the
 * caller's own effective inventory permissions. Each change is one RPC; the RPCs decide and audit; the page reads again after it.
 */
export function InventorySettings({ data }: { data: SettingsData }) {
  const t = useTranslations("settings.inventory");
  const router = useRouter();
  const perm = useActionForm(setInventoryPermissionAction);
  const neg = useActionForm(setNegativeStockAction);
  // the asked states not yet confirmed by a fresh read: shown at once; dropped (reverted) on a refusal; dropped when the page's data
  // comes back after router.refresh(), so what stays on screen is the server's answer
  // (kept with the data they were asked over: a new read of the page's data makes them stale, with no effect needed)
  const [askedOver, setAskedOver] = useState<{ of: SettingsData; v: Record<string, boolean> }>({ of: data, v: {} });
  const asked = askedOver.of === data ? askedOver.v : {};
  const setAsked = (f: (a: Record<string, boolean>) => Record<string, boolean>) => setAskedOver((a) => ({ of: data, v: f(a.of === data ? a.v : {}) }));
  const [inFlight, setInFlight] = useState<Record<string, true>>({});
  const [status, setStatus] = useState<string | null>(null);
  const label = (p: string) => t(`permissions.perms.${key(p)}.label`);

  async function change(id: string, value: boolean, send: () => Promise<{ ok: boolean } | undefined>, saved: () => string) {
    setStatus(null);
    setAsked((a) => ({ ...a, [id]: value }));
    setInFlight((f) => ({ ...f, [id]: true }));
    const res = await send();
    setInFlight((f) => without(f, id));
    if (res?.ok) { setStatus(saved()); router.refresh(); }
    else setAsked((a) => without(a, id));
  }
  const toggle = (c: MatrixCell, role: string, granted: boolean) =>
    change(`${c.role}:${c.permission}`, granted, () => perm.submit({ companyId: data.companyId, role: c.role, permission: c.permission as never, granted }),
      () => t("permissions.saved", { granted: String(granted), permission: label(c.permission), role }));
  const setNegative = (allowed: boolean) =>
    change("negative", allowed, () => neg.submit({ companyId: data.companyId, allowed }), () => (allowed ? t("negative.savedOn") : t("negative.savedOff")));
  const negShown = asked.negative ?? data.negativeAllowed;

  const m = data.matrix;
  return (
    <Stack gap="lg">
      <PageHeader eyebrow={t("eyebrow")} title={t("title")} intro={t("intro")} />
      <Alert tone="info">{t("ownerOnly")}</Alert>
      <LiveStatus>{status}</LiveStatus>
      <ErrorAlert error={perm.error ?? neg.error} />
      <Card>
        <Stack>
          <Heading>{t("negative.title")}</Heading>
          <Switch label={t("negative.label")} hint={t("negative.hint")} checked={negShown} disabled={!data.isOwner} pending={Boolean(inFlight.negative)}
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
                      <CellCheckbox label={t("permissions.cell", { permission: label(p), role: r.name })} checked={asked[`${c.role}:${p}`] ?? c.granted}
                        disabled={!data.isOwner} pending={Boolean(inFlight[`${c.role}:${p}`])} onChange={(v) => void toggle(c, r.name, v)} />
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
