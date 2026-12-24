"use client";

import { useTranslations } from "next-intl";
import { useRouter } from "next/navigation";
import type { ReactNode } from "react";
import { useMemo, useRef, useState } from "react";
import { Alert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { DateInput } from "@/components/ui/DateInput";
import { stopAtUnreadDate } from "@/components/ui/unread-date";
import { FixLink } from "@/components/ui/FixLink";
import { Select, TextInput } from "@/components/ui/inputs";
import { Actions, Row, Stack, StickyBar } from "@/components/ui/layout";
import { LeaveGuard } from "@/components/ui/LeaveGuard";
import { RollCall } from "@/components/ui/RollCall";
import type { RollRow } from "@/components/ui/RollCall";
import { EmptyState } from "@/components/ui/states";
import { Text } from "@/components/ui/text";
import { isStaleActionError } from "@/lib/actions/stale-action";
import type { ActionResult } from "@/lib/actions/result";
import { useUiMessages } from "@/lib/hooks/useUiMessages";
import type { AttendanceDay, LeaveType } from "@/types/hr";
import { recordAttendanceAction } from "../actions";
import { attendanceBatch, exceptionCount } from "../hr-model";
import type { Mark, StoredDay } from "../hr-model";
import { hrErrorsOf } from "./hr-errors";

type Person = { id: string; code: string; name: string };

/**
 * «حضور اليوم» (PRD 06 §3, q6): the branch manager's phone screen. Everyone is present unless marked: one tap on «غائب» or «إجازة» records
 * the exception (the leave takes the first active type, changeable under the row); «تأخير» and «إضافي» open their number. Only what changed
 * is sent (attendance_record, atomic: a refused row marks itself and nothing is written). Sending the same day again changes nothing, so a
 * press after a lost answer is safe. A day in a month whose payroll is approved is refused with who can correct it.
 */
export function AttendanceToday({ companyId, day, today, people, stored, leaveTypes, importHref, reportHref, empty }: {
  /** the page follows the shell's branch (R42): its own empty state */
  empty?: ReactNode;
  companyId: string; day: string; today: string; people: Person[]; stored: AttendanceDay[]; leaveTypes: LeaveType[]; importHref: string | null;
  /** the attendance report (the branch manager's one report: carry 3, fix round 1) */
  reportHref: string | null;
}) {
  const t = useTranslations("hr.attendance");
  const th = useTranslations("hr.errors");
  const te = useTranslations("errors");
  const ui = useUiMessages();
  const router = useRouter();
  const busy = useRef(false);
  const storedMap = useMemo(() => Object.fromEntries(stored.map((s) => [s.employeeId, { status: s.status, leaveTypeId: s.leaveTypeId, lateMinutes: s.lateMinutes, overtimeHours: s.overtimeHours, note: s.note } satisfies StoredDay])), [stored]);
  const initial = (): Record<string, Mark> => Object.fromEntries(stored.map((s) => [s.employeeId, {
    status: s.status, leaveTypeId: s.leaveTypeId ?? undefined, lateMinutes: s.lateMinutes ? String(s.lateMinutes) : "", overtimeHours: s.overtimeHours ? String(s.overtimeHours) : "",
  } satisfies Mark]));
  const [marks, setMarks] = useState<Record<string, Mark>>(initial);
  const [open, setOpen] = useState<Record<string, { late?: boolean; ot?: boolean }>>(() => Object.fromEntries(stored.map((s) => [s.employeeId, { late: s.lateMinutes > 0, ot: s.overtimeHours > 0 }])));
  const [rowErrors, setRowErrors] = useState<Record<string, string>>({});
  const [banner, setBanner] = useState<{ text: string; refusal?: ActionResult<unknown> } | null>(null);
  const [saved, setSaved] = useState<number | null>(null);
  const [pending, setPending] = useState(false);
  const leaves = leaveTypes.filter((l) => l.isActive);
  const batch = attendanceBatch(day, marks, storedMap);
  const count = exceptionCount(marks, storedMap);
  const dirty = batch.rows.length > 0;

  function set(id: string, m: Mark | null) {
    setSaved(null);
    setBanner(null);
    setRowErrors((e) => { const n = { ...e }; delete n[id]; return n; });
    setMarks((all) => { const n = { ...all }; if (m) n[id] = m; else n[id] = { status: "present" }; return n; });
  }
  function press(id: string, what: "absent" | "leave" | "late" | "ot") {
    const cur = marks[id] ?? { status: "present" as const };
    const o = open[id] ?? {};
    if (what === "absent") { setOpen((x) => ({ ...x, [id]: {} })); return set(id, cur.status === "absent" ? null : { status: "absent" }); }
    if (what === "leave") { setOpen((x) => ({ ...x, [id]: {} })); return set(id, cur.status === "leave" ? null : { status: "leave", leaveTypeId: leaves[0]?.id }); }
    // lateness and overtime are kept on a present day, together if need be
    const base: Mark = cur.status === "present" ? cur : { status: "present" };
    if (what === "late") {
      setOpen((x) => ({ ...x, [id]: { ...o, late: !o.late } }));
      return set(id, o.late ? { ...base, lateMinutes: "" } : base);
    }
    setOpen((x) => ({ ...x, [id]: { ...o, ot: !o.ot } }));
    return set(id, o.ot ? { ...base, overtimeHours: "" } : base);
  }

  async function save() {
    if (busy.current || !dirty) return;
    if (batch.problems.length > 0) {
      setRowErrors(Object.fromEntries(batch.problems.map((p) => [p.employeeId, t(`problem.${p.field}`)])));
      return setBanner({ text: t("fixRows") });
    }
    busy.current = true;
    setPending(true);
    let stale = false;
    const res = await recordAttendanceAction({ companyId, rows: batch.rows }).catch((e: unknown) => { stale = isStaleActionError(e); return undefined; });
    busy.current = false;
    setPending(false);
    if (res?.ok) {
      setSaved(batch.rows.length);
      setRowErrors({});
      router.refresh();
      return;
    }
    if (!res) return setBanner({ text: stale ? te("staleVersion") : t("lostAnswer") });
    const e = hrErrorsOf(th, te, res);
    // the server's rows are those sent: back to the employee each one is
    const byEmp: Record<string, string> = {};
    for (const [row, text] of Object.entries(e.rows)) { const sent = batch.rows[Number(row) - 1]; if (sent) byEmp[sent.employee_id] = text; }
    setRowErrors(byEmp);
    setBanner({ text: e.form ?? te("UNKNOWN"), refusal: res });
  }

  const rows: RollRow[] = people.map((p) => {
    const m = marks[p.id] ?? { status: "present" as const };
    const o = open[p.id] ?? {};
    const late = m.status === "present" && !!o.late;
    const ot = m.status === "present" && !!o.ot;
    const marked = m.status !== "present" || late || ot;
    const detail = m.status === "leave" ? (
      <Select label={t("leaveType")} value={m.leaveTypeId ?? ""} onChange={(e) => set(p.id, { ...m, leaveTypeId: e.target.value })}
        options={leaves.map((l) => ({ value: l.id, label: l.nameAr }))} />
    ) : late || ot ? (
      <>
        {late ? <TextInput label={t("lateMinutes")} inputMode="numeric" dir="ltr" autoComplete="off" value={m.lateMinutes ?? ""}
          onChange={(e) => set(p.id, { ...m, lateMinutes: e.target.value })} data-testid={`late-${p.code}`} /> : null}
        {ot ? <TextInput label={t("overtimeHours")} inputMode="decimal" dir="ltr" autoComplete="off" value={m.overtimeHours ?? ""}
          onChange={(e) => set(p.id, { ...m, overtimeHours: e.target.value })} data-testid={`ot-${p.code}`} /> : null}
      </>
    ) : undefined;
    return {
      id: p.id, testId: `att-${p.code}`, marked, error: rowErrors[p.id],
      title: p.name, meta: <bdi dir="ltr">{p.code}</bdi>,
      choices: [
        { value: "absent", label: t("absent"), pressed: m.status === "absent", tone: "danger", onPress: () => press(p.id, "absent"), testId: `absent-${p.code}` },
        { value: "leave", label: t("leave"), pressed: m.status === "leave", tone: "sand", onPress: () => press(p.id, "leave"), testId: `leave-${p.code}` },
        { value: "late", label: t("late"), pressed: late, tone: "tint", onPress: () => press(p.id, "late"), testId: `lateBtn-${p.code}` },
        { value: "ot", label: t("overtime"), pressed: ot, tone: "tint", onPress: () => press(p.id, "ot"), testId: `otBtn-${p.code}` },
      ],
      detail,
    };
  });

  return (
    <Stack gap="lg">
      <LeaveGuard when={dirty && !pending} messages={ui.leave} />
      <Row>
        <DateInput label={t("day")} value={day} max={today} messages={ui.date} onChange={(v) => {
          if (!/^\d{4}-\d{2}-\d{2}$/.test(v) || v === day) return;
          // the other values of the address (the branch) are kept (fix round 1)
          const q = new URLSearchParams(window.location.search);
          q.set("day", v);
          router.push(`?${q.toString()}`);
        }} />
        {importHref ? <Button icon="upload" href={importHref}>{t("import")}</Button> : null}
        {reportHref ? <Button icon="chart" href={reportHref}>{t("report")}</Button> : null}
      </Row>
      <Text>{day === today ? t("defaultToday") : t("defaultDay")}</Text>
      {saved !== null ? <Alert tone="success"><span data-testid="attendance-saved">{t("saved", { count: saved })}</span></Alert> : null}
      {banner ? <Alert tone="error" action={<FixLink refusal={banner.refusal} />}><span data-testid="hr-error">{banner.text}</span></Alert> : null}
      {people.length === 0 ? empty ?? <EmptyState>{t("noEmployees")}</EmptyState> : <RollCall label={t("listLabel")} rows={rows} />}
      {leaves.length === 0 ? <Text variant="meta">{t("noLeaveTypes")}</Text> : null}
      <StickyBar>
        <Actions>
          <Text testId="attendance-count">{count === 0 ? t("allPresent") : t("exceptions", { count })}</Text>
          <Button variant="primary" disabled={!dirty} pending={pending} pendingLabel={t("saving")} onClick={() => { if (!stopAtUnreadDate()) void save(); }} data-testid="attendance-save">{t("save")}</Button>
        </Actions>
      </StickyBar>
    </Stack>
  );
}
