"use client";

import { useTranslations } from "next-intl";
import { useRouter } from "next/navigation";
import { useState } from "react";
import { Alert, ErrorAlert } from "@/components/ui/Alert";
import { Card } from "@/components/ui/Card";
import { DataTable } from "@/components/ui/DataTable";
import { CellCheckbox, Switch } from "@/components/ui/inputs";
import { Stack } from "@/components/ui/layout";
import { List, ListItem } from "@/components/ui/List";
import { Restricted } from "@/components/ui/Restricted";
import { LiveStatus } from "@/components/ui/states";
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
  const [busy, setBusy] = useState<string | null>(null);
  const [status, setStatus] = useState<string | null>(null);
  const label = (p: string) => t(`permissions.perms.${key(p)}.label`);

  async function toggle(c: MatrixCell, role: string, granted: boolean) {
    setStatus(null);
    setBusy(`${c.role}:${c.permission}`);
    const res = await perm.submit({ companyId: data.companyId, role: c.role, permission: c.permission as never, granted });
    setBusy(null);
    if (res?.ok) { setStatus(t("permissions.saved", { granted: String(granted), permission: label(c.permission), role })); router.refresh(); }
  }
  async function setNegative(allowed: boolean) {
    setStatus(null);
    setBusy("negative");
    const res = await neg.submit({ companyId: data.companyId, allowed });
    setBusy(null);
    if (res?.ok) { setStatus(allowed ? t("negative.savedOn") : t("negative.savedOff")); router.refresh(); }
  }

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
          <Switch label={t("negative.label")} hint={t("negative.hint")} checked={data.negativeAllowed} disabled={!data.isOwner || busy !== null}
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
                    <Stack>
                      <CellCheckbox label={t("permissions.cell", { permission: label(p), role: r.name })} checked={c.granted}
                        disabled={!data.isOwner || busy !== null} onChange={(v) => void toggle(c, r.name, v)} />
                      {c.overridden ? <Tag>{t("permissions.changed")}</Tag> : null}
                    </Stack>
                  );
                },
              })),
            ]} />
          </Stack>
        </Card>
      ) : (
        <Restricted title={t("permissions.title")}>{t("permissions.restricted")}</Restricted>
      )}
      <Card>
        <Stack>
          <Heading>{t("mine.title")}</Heading>
          <Text variant="meta">{t("mine.intro")}</Text>
          {data.mine.length ? (
            <List>{data.mine.map((p) => <ListItem key={p}>{t.has(`mine.keys.${key(p)}`) ? t(`mine.keys.${key(p)}`) : p}</ListItem>)}</List>
          ) : <Text>{t("mine.none")}</Text>}
        </Stack>
      </Card>
    </Stack>
  );
}
