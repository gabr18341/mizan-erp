"use client";

import { useLocale, useTranslations } from "next-intl";
import { useRouter } from "next/navigation";
import { useState } from "react";
import type { FormEvent } from "react";
import { Alert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { DataTable } from "@/components/ui/DataTable";
import { Stack } from "@/components/ui/layout";
import { FixLink } from "@/components/ui/FixLink";
import { FormDialog } from "@/components/ui/dialogs";
import { SearchSelect } from "@/components/ui/SearchSelect";
import { SrOnly, Text } from "@/components/ui/text";
import { useActionForm } from "@/lib/hooks/useActionForm";
import { useUiMessages } from "@/lib/hooks/useUiMessages";
import type { AccountRow, MappingRow } from "@/types/accounting";
import { setMappingAction } from "../actions";
import { accountOptions } from "./account-options";
import { mappingAccess, mappingCandidates, mappingRows } from "./mapping-model";

type Branch = { id: string; name: string };

/**
 * «ربط الحسابات» (nav round N4 item 2, audit A8 / C28): which account each automatic operation posts to, for the company and per branch,
 * changed with account_mapping_set. ar / ap / inventory are the owner's (O7), the cost keys need inventory.cost.view (R23), the
 * inter-branch account never moves: a member who may not change a key is told who can instead of a button.
 */
export function MappingsManager({ companyId, accounts, mappings, branches, isOwner, costView }: {
  companyId: string; accounts: AccountRow[]; mappings: MappingRow[]; branches: Branch[]; isOwner: boolean; costView: boolean;
}) {
  const t = useTranslations("accounting.mappings");
  const c = useTranslations("common");
  const types = useTranslations("accounting.type");
  const ui = useUiMessages();
  const locale = useLocale();
  const router = useRouter();
  const form = useActionForm(setMappingAction);
  const [editing, setEditing] = useState<{ key: string; branchId: string } | null>(null);
  const [accountId, setAccountId] = useState("");
  const [notice, setNotice] = useState<string | null>(null);
  const byId = new Map(accounts.map((a) => [a.id, a]));
  const branchName = new Map(branches.map((b) => [b.id, b.name]));
  const label = (id: string | null) => {
    const a = id ? byId.get(id) : undefined;
    return a ? `${a.code} — ${locale === "en" && a.nameEn ? a.nameEn : a.nameAr}` : id ? t("hiddenAccount") : t("none");
  };
  const rows = mappingRows(accounts, mappings);
  const keyName = (k: string) => (t.has(`keys.${k}`) ? t(`keys.${k}`) : k);
  const current = editing ? (editing.branchId
    ? mappings.find((m) => m.key === editing.key && m.branchId === editing.branchId)?.accountId ?? rows.find((r) => r.key === editing.key)?.company ?? null
    : rows.find((r) => r.key === editing.key)?.company ?? null) : null;
  // a refusal for the owner only reads as such; anything else is the shared sentence (with its fix)
  const res = form.result;
  const ownerRefusal = !!res && !res.ok && res.code === "INSUFFICIENT_PERMISSION" && (res.detail as { permission?: string } | undefined)?.permission === "owner";
  const error = ownerRefusal ? t("ownerOnly") : form.error;

  function open(key: string) {
    setNotice(null);
    setEditing({ key, branchId: "" });
    setAccountId(rows.find((r) => r.key === key)?.company ?? "");
  }

  function scope(branchId: string) {
    if (!editing) return;
    setEditing({ ...editing, branchId });
    const own = branchId ? mappings.find((m) => m.key === editing.key && m.branchId === branchId)?.accountId : undefined;
    setAccountId(own ?? rows.find((r) => r.key === editing.key)?.company ?? "");
  }

  async function submit(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    if (!editing || !accountId) return;
    const r = await form.submit({ companyId, key: editing.key, accountId, branchId: editing.branchId || null });
    if (r?.ok) {
      setNotice(t("saved", { key: keyName(editing.key) }));
      setEditing(null);
      router.refresh();
    }
  }

  return (
    <Stack gap="lg">
      {notice ? <Alert tone="success">{notice}</Alert> : null}
      <Card>
        {rows.length === 0 ? <Text>{t("empty")}</Text> : (
          <DataTable label={t("title")} rows={rows} rowKey={(r) => r.key} rowAttrs={(r) => ({ "data-testid": `mapping-${r.key}` })} columns={[
            { key: "key", header: t("key"), kind: "name", cell: (r) => keyName(r.key) },
            { key: "company", header: t("companyAccount"), cell: (r) => label(r.company) },
            { key: "branches", header: t("branchAccounts"), cell: (r) => (r.branches.length === 0 ? t("sameForBranches")
              : r.branches.map((b) => `${branchName.get(b.branchId) ?? t("otherBranch")}: ${label(b.accountId)}`).join(" · ")) },
            { key: "change", header: t("change"), kind: "actions", cell: (r) => {
              const access = mappingAccess(r.key, { isOwner, costView });
              return access === "ok"
                ? <Button variant="ghost" onClick={() => open(r.key)}>{t("change")}<SrOnly> {keyName(r.key)}</SrOnly></Button>
                : <Text variant="meta">{t(`who.${access}`)}</Text>;
            } },
          ]} />
        )}
      </Card>
      <Text variant="meta">{t("hint")}</Text>
      {editing ? (
        <FormDialog open title={t("dialogTitle", { key: keyName(editing.key) })} onClose={() => setEditing(null)} onSubmit={submit}
          pending={form.pending} submitLabel={c("save")} cancelLabel={c("cancel")} submitDisabled={!accountId}>
          {error ? <Alert tone="error" action={ownerRefusal ? undefined : <FixLink refusal={res} />}>{error}</Alert> : null}
          {branches.length > 0 ? (
            <SearchSelect label={t("scope")} messages={ui.select} value={editing.branchId} onChange={scope}
              options={[{ value: "", label: t("scopeCompany") }, ...branches.map((b) => ({ value: b.id, label: t("scopeBranch", { name: b.name }) }))]} />
          ) : null}
          <SearchSelect label={t("account")} messages={ui.select} value={accountId} onChange={setAccountId} error={form.fields.accountId}
            placeholder={t("chooseAccount")} required limit={400} hint={current ? t("currentAccount", { account: label(current) }) : undefined}
            options={accountOptions(mappingCandidates(editing.key, accounts, current), { locale, typeName: (k) => types(k) })} />
          <Text variant="meta">{t(`rule.${mappingRule(editing.key)}`)}</Text>
        </FormDialog>
      ) : null}
    </Stack>
  );
}

function mappingRule(key: string): "party" | "cost" | "other" {
  if (key === "ar" || key === "ap" || key === "inventory") return "party";
  if (key === "cogs" || key === "goods_in_transit" || key === "inventory_loss" || key === "inventory_adjust") return "cost";
  return "other";
}
