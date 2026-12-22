"use client";

import { RecordedBefore } from "@/components/ui/RecordedBefore";
import { replayed, useCreateOnce } from "@/lib/hooks/useCreateOnce";
import type { CreateOnce } from "@/lib/hooks/useCreateOnce";
import { Text } from "@/components/ui/text";
import { useLocale, useTranslations } from "next-intl";
import { useRouter } from "next/navigation";
import { useMemo, useState } from "react";
import type { FormEvent } from "react";
import { Banner } from "@/components/ui/Banner";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { Dialog } from "@/components/ui/Dialog";
import { Field } from "@/components/ui/Field";
import { Icon } from "@/components/ui/Icon";
import { SearchSelect } from "@/components/ui/SearchSelect";
import { StatusBadge } from "@/components/ui/StatusBadge";
import { useActionForm } from "@/lib/hooks/useActionForm";
import { useUiMessages } from "@/lib/hooks/useUiMessages";
import type { AccountRow } from "@/types/accounting";
import { createAccountAction, deactivateAccountAction, renameAccountAction } from "../actions";
import { accountOptions } from "./account-options";
import { codeFitsParent, suggestCode } from "./chart-codes";

const nameOf = (a: AccountRow, locale: string) => (locale === "en" && a.nameEn ? a.nameEn : a.nameAr);

/**
 * The chart of accounts as an indented table (code order = tree order, code length = level) with «أضف حساب»,
 * rename and deactivate. Every rule is enforced again by account_upsert / account_deactivate.
 */
export function ChartOfAccounts({
  companyId,
  accounts,
  canManage,
  initialAdd,
}: {
  companyId: string;
  accounts: AccountRow[];
  canManage: boolean;
  /** Design preview only: open the add dialog under this parent code. */
  initialAdd?: { parentCode: string };
}) {
  const t = useTranslations("accounting.accounts");
  const a = useTranslations("accounting");
  const te = useTranslations("errors");
  const locale = useLocale();
  const [query, setQuery] = useState("");
  const [showInactive, setShowInactive] = useState(false);
  const once = useCreateOnce();
  const [adding, setAdding] = useState<boolean>(!!initialAdd);
  // Each opening of the add dialog mounts a fresh one: parent, suggested code and form state start over (a saved 5519
  // must not stay in the code box of the next opening).
  const [addSeq, setAddSeq] = useState(0);
  const [renaming, setRenaming] = useState<AccountRow | null>(null);
  const [deactivating, setDeactivating] = useState<AccountRow | null>(null);
  const [notice, setNotice] = useState<string | null>(null);

  const visible = useMemo(() => {
    const q = query.trim().toLowerCase();
    return accounts.filter(
      (x) =>
        (showInactive || x.isActive) &&
        (q === "" || x.code.startsWith(q) || x.nameAr.toLowerCase().includes(q) || (x.nameEn ?? "").toLowerCase().includes(q)),
    );
  }, [accounts, query, showInactive]);

  return (
    <div className="mz-stack mz-stack--lg">
      {notice ? <Banner tone="info">{notice}</Banner> : null}
      <div className="mz-row">
        <div style={{ flex: "1 1 240px" }}>
          <Field label={t("search")} type="search" value={query} onChange={(e) => setQuery(e.target.value)} />
        </div>
        <label className="mz-check">
          <input type="checkbox" checked={showInactive} onChange={(e) => setShowInactive(e.target.checked)} />
          <span>{t("showInactive")}</span>
        </label>
        {canManage ? (
          <Button variant="primary" onClick={() => { setNotice(null); setAddSeq((n) => n + 1); setAdding(true); }}>
            {t("add")}
          </Button>
        ) : null}
      </div>

      <Card>
        {visible.length === 0 ? (
          <>{/* D9 (nav N3): who adds them, for a member who reads only */}<p className="mz-body">{t("empty")}</p>{canManage ? null : <Text variant="meta">{t("whoAdds")}</Text>}</>
        ) : (
          <div className="mz-table-wrap">
            <table className="mz-table mz-table--dense">
              <thead>
                <tr>
                  <th scope="col">{t("columns.code")}</th>
                  <th scope="col">{t("columns.name")}</th>
                  <th scope="col" className="mz-hide-sm">{t("columns.type")}</th>
                  <th scope="col" className="mz-hide-sm">{t("columns.nature")}</th>
                  {canManage ? <th scope="col"><span className="mz-sr">{t("columns.actions")}</span></th> : null}
                </tr>
              </thead>
              <tbody>
                {visible.map((x) => (
                  <tr key={x.id} className={[x.isGroup ? "is-group" : "", x.isActive ? "" : "is-inactive"].join(" ")}>
                    <td><span className="mz-code">{x.code}</span></td>
                    <td className="mz-col-name">
                      <span className="mz-tree__name" style={{ paddingInlineStart: `${(x.code.length - 1) * 16}px` }}>
                        <span className={x.isGroup ? "mz-tree__group" : undefined}>{nameOf(x, locale)}</span>
                        {x.systemKey ? (
                          <span className="mz-lock" title={t("systemHint")}>
                            <Icon name="lock" />
                            {t("system")}
                          </span>
                        ) : null}
                        {x.isControl ? (
                          <span className="mz-lock" title={t("controlHint")} data-testid={`control-tag-${x.code}`}>{t("control")}</span>
                        ) : null}
                        {!x.isActive ? <StatusBadge tone="cancelled">{t("inactive")}</StatusBadge> : null}
                      </span>
                    </td>
                    <td className="mz-hide-sm">{a(`type.${x.type}`)}</td>
                    <td className="mz-hide-sm">{a(`side.${x.normalBalance}`)}</td>
                    {canManage ? (
                      <td>
                        <div className="mz-actions">
                          <Button variant="ghost" onClick={() => { setNotice(null); setRenaming(x); }}>
                            {t("rename")}
                            <span className="mz-sr"> {x.code}</span>
                          </Button>
                          {x.isActive && !x.systemKey && !x.isControl ? (
                            <Button variant="ghost" onClick={() => { setNotice(null); setDeactivating(x); }}>
                              {t("deactivate")}
                              <span className="mz-sr"> {x.code}</span>
                            </Button>
                          ) : null}
                        </div>
                      </td>
                    ) : null}
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
      </Card>

      {canManage ? (
        <>
          <AddAccountDialog
            key={`a-${addSeq}`}
            once={once}
            companyId={companyId}
            accounts={accounts}
            open={adding}
            initialParentCode={addSeq === 0 ? initialAdd?.parentCode : undefined}
            onClose={() => setAdding(false)}
            onSaved={(again) => { setAdding(false); setNotice(again ? te("recorded.before") : t("saved")); }}
          />
          <RenameDialog key={`r-${renaming?.id ?? ""}`} companyId={companyId} account={renaming} onClose={() => setRenaming(null)}
            onSaved={() => { setRenaming(null); setNotice(t("saved")); }} />
          <DeactivateDialog key={`d-${deactivating?.id ?? ""}`} companyId={companyId} account={deactivating} onClose={() => setDeactivating(null)}
            onDone={() => { setDeactivating(null); setNotice(t("deactivated")); }} />
        </>
      ) : null}
    </div>
  );
}

function AddAccountDialog({
  companyId,
  accounts,
  once,
  open,
  initialParentCode,
  onClose,
  onSaved,
}: {
  companyId: string;
  accounts: AccountRow[];
  once: CreateOnce;
  open: boolean;
  initialParentCode?: string;
  onClose: () => void;
  onSaved: (again: boolean) => void;
}) {
  const t = useTranslations("accounting.accounts");
  const a = useTranslations("accounting");
  const c = useTranslations("common");
  const types = useTranslations("accounting.type");
  const ui = useUiMessages();
  const locale = useLocale();
  const router = useRouter();
  const form = useActionForm(createAccountAction);
  const groups = useMemo(() => accounts.filter((x) => x.isGroup && x.isActive), [accounts]);
  const byId = useMemo(() => new Map(accounts.map((x) => [x.id, x])), [accounts]);

  const initialParent = groups.find((g) => g.code === initialParentCode) ?? null;
  const [isGroup, setIsGroup] = useState(false);
  const [parentId, setParentId] = useState(initialParent?.id ?? "");
  const [code, setCode] = useState(() => (initialParent ? suggestFor(initialParent) ?? "" : ""));
  const [normal, setNormal] = useState<"debit" | "credit">(initialParent?.normalBalance ?? "debit");
  const [codeTouched, setCodeTouched] = useState(false);

  function suggestFor(p: AccountRow) {
    return suggestCode(p.code, accounts.filter((x) => x.parentId === p.id).map((x) => x.code));
  }

  const parent = parentId ? byId.get(parentId) ?? null : null;
  const suggestion = parent ? suggestFor(parent) : null;
  const full = parent !== null && suggestion === null;
  const grand = parent?.parentId ? byId.get(parent.parentId) ?? null : null;
  const codeOk = parent ? codeFitsParent(code.trim(), parent.code) : true;

  function chooseParent(id: string) {
    setParentId(id);
    const p = byId.get(id);
    if (p) {
      setNormal(p.normalBalance);
      setCode(suggestFor(p) ?? "");
      setCodeTouched(false);
    }
  }

  async function onSubmit(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    if (!parent || !codeOk || full) return;
    const data = new FormData(e.currentTarget);
    const res = await form.submit(once.send({
      companyId,
      parentId: parent.id,
      code: code.trim(),
      nameAr: String(data.get("nameAr") ?? ""),
      nameEn: String(data.get("nameEn") ?? "").trim() || undefined,
      isGroup,
      normalBalance: normal,
      type: parent.type,
    }));
    if (once.refused(res) || !res) router.refresh();
    if (res?.ok) {
      router.refresh();
      onSaved(replayed(res));
    }
  }

  const codeError = form.fields.code ?? (codeTouched && parent && !codeOk ? t("codeMismatch", { parent: parent.code }) : undefined);

  return (
    <Dialog open={open} onClose={onClose} title={t("addTitle")} closeLabel={c("cancel")}>
      <form onSubmit={onSubmit} className="mz-stack" noValidate>
        <RecordedBefore answer={once.earlierOf()} />
        {form.error && !once.earlierOf() ? <Banner tone="error">{form.error}</Banner> : null}
        <fieldset className="mz-field" style={{ border: 0, padding: 0, margin: 0 }}>
          <legend className="mz-field__label">{t("kind")}</legend>
          <div className="mz-seg">
            <label>
              <input type="radio" name="kind" checked={isGroup} onChange={() => setIsGroup(true)} />
              {t("kindGroup")}
            </label>
            <label>
              <input type="radio" name="kind" checked={!isGroup} onChange={() => setIsGroup(false)} />
              {t("kindLeaf")}
            </label>
          </div>
          <span className="mz-field__hint">{isGroup ? t("kindGroupHint") : t("kindLeafHint")}</span>
        </fieldset>
        <SearchSelect label={t("parent")} messages={ui.select} value={parentId} required onChange={chooseParent} error={form.fields.parentId}
          placeholder={t("parentChoose")} limit={400} options={accountOptions(groups, { locale, typeName: (k) => types(k) })} />
        {full && parent ? (
          <Banner tone="warn">
            {grand ? t("full", { parent: parent.code, grand: `${grand.code} ${nameOf(grand, locale)}` }) : t("fullRoot", { parent: parent.code })}
          </Banner>
        ) : null}
        <div className="mz-grid-2">
          <Field
            label={t("code")}
            name="code"
            value={code}
            inputMode="numeric"
            dir="ltr"
            required
            disabled={!parent || full}
            onChange={(e) => { setCode(e.target.value); setCodeTouched(true); }}
            onBlur={() => setCodeTouched(true)}
            hint={parent && !full ? t("codeHint", { parent: parent.code }) : undefined}
            error={codeError}
          />
          <fieldset className="mz-field" style={{ border: 0, padding: 0, margin: 0 }}>
            <legend className="mz-field__label">{t("nature")}</legend>
            <div className="mz-seg">
              <label>
                <input type="radio" name="normal" checked={normal === "debit"} onChange={() => setNormal("debit")} />
                {a("side.debit")}
              </label>
              <label>
                <input type="radio" name="normal" checked={normal === "credit"} onChange={() => setNormal("credit")} />
                {a("side.credit")}
              </label>
            </div>
            <span className="mz-field__hint">{t("natureHint")}</span>
          </fieldset>
        </div>
        <Field label={t("nameAr")} name="nameAr" required maxLength={120} error={form.fields.nameAr} />
        <Field label={`${t("nameEn")} (${c("optional")})`} name="nameEn" maxLength={120} dir="ltr" error={form.fields.nameEn} />
        <div className="mz-row">
          <Button variant="primary" type="submit" disabled={form.pending || !parent || full || !codeOk}>
            {c("save")}
          </Button>
        </div>
      </form>
    </Dialog>
  );
}

function RenameDialog({ companyId, account, onClose, onSaved }: {
  companyId: string; account: AccountRow | null; onClose: () => void; onSaved: () => void;
}) {
  const t = useTranslations("accounting.accounts");
  const c = useTranslations("common");
  const router = useRouter();
  const form = useActionForm(renameAccountAction);

  async function onSubmit(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    if (!account) return;
    const data = new FormData(e.currentTarget);
    const res = await form.submit({
      companyId,
      id: account.id,
      nameAr: String(data.get("nameAr") ?? ""),
      nameEn: String(data.get("nameEn") ?? "").trim() || null,
    });
    if (res?.ok) {
      router.refresh();
      onSaved();
    }
  }

  return (
    <Dialog open={!!account} onClose={onClose} title={account ? t("renameTitle", { code: account.code }) : ""} closeLabel={c("cancel")}>
      {account ? (
        <form key={account.id} onSubmit={onSubmit} className="mz-stack">
          {form.error ? <Banner tone="error">{form.error}</Banner> : null}
          {account.systemKey ? <Banner tone="info">{t("systemHint")}</Banner> : null}
          {account.isControl ? <Banner tone="info">{t("controlHint")}</Banner> : null}
          <Field label={t("nameAr")} name="nameAr" required maxLength={120} defaultValue={account.nameAr} error={form.fields.nameAr} />
          <Field label={`${t("nameEn")} (${c("optional")})`} name="nameEn" maxLength={120} dir="ltr" defaultValue={account.nameEn ?? ""} error={form.fields.nameEn} />
          <div className="mz-row">
            <Button variant="primary" type="submit" disabled={form.pending}>{c("save")}</Button>
          </div>
        </form>
      ) : null}
    </Dialog>
  );
}

function DeactivateDialog({ companyId, account, onClose, onDone }: {
  companyId: string; account: AccountRow | null; onClose: () => void; onDone: () => void;
}) {
  const t = useTranslations("accounting.accounts");
  const c = useTranslations("common");
  const locale = useLocale();
  const router = useRouter();
  const form = useActionForm(deactivateAccountAction);

  return (
    <Dialog open={!!account} onClose={onClose} title={t("deactivate")} closeLabel={c("cancel")}>
      {account ? (
        <div className="mz-stack">
          {form.error ? <Banner tone="error">{form.error}</Banner> : null}
          <p className="mz-body">{t("deactivateConfirm", { code: account.code, name: nameOf(account, locale) })}</p>
          <div className="mz-row">
            <Button
              variant="danger"
              disabled={form.pending}
              onClick={async () => {
                const res = await form.submit({ companyId, accountId: account.id });
                if (res?.ok) {
                  router.refresh();
                  onDone();
                }
              }}
            >
              {t("deactivate")}
            </Button>
          </div>
        </div>
      ) : null}
    </Dialog>
  );
}
