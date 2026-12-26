"use client";

import { useRouter } from "next/navigation";
import { useState } from "react";
import { ErrorAlert, WarningAlert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { ConfirmDialog } from "@/components/ui/dialogs";
import { FileInput } from "@/components/ui/FileInput";
import { Form } from "@/components/ui/Form";
import { TextInput } from "@/components/ui/inputs";
import { Row, Stack } from "@/components/ui/layout";
import { PageHeader, Text } from "@/components/ui/text";
import { fail } from "@/lib/actions/result";
import { useActionForm } from "@/lib/hooks/useActionForm";
import { useErrorState } from "@/lib/hooks/useErrorState";
import { useNotify } from "@/lib/hooks/useNotify";
import { useSettledRefresh } from "@/lib/hooks/useSettledRefresh";
import { useUiMessages } from "@/lib/hooks/useUiMessages";

// The cases of fix round 1 (T014-2) over the shared pieces, each raised as a screen raises it (e2e/notifications.spec.ts).

/** A failure of a plain button: the state is set to the same sentence, nothing clears it first. */
function PlainButton() {
  const [error, setError] = useErrorState<string | null>(null);
  return <><ErrorAlert error={error} /><Button onClick={() => setError("تعذّر الإجراء.")}>زر عادي</Button></>;
}
function FilePick() {
  const ui = useUiMessages();
  const [error, setError] = useErrorState<string | null>(null);
  return <><ErrorAlert error={error} /><FileInput messages={ui.file} label="ملف" buttonLabel="اختر ملفاً" loadingHint="…" statusText="" onFile={() => setError("نوع الملف غير مقبول.")} /></>;
}
/** The dialog closes with the answer, and the page says it. */
function AfterDialog() {
  const [error, setError] = useErrorState<string | null>(null);
  const [open, setOpen] = useState(false);
  return (
    <>
      <ErrorAlert error={error} />
      <Button variant="danger" onClick={() => setOpen(true)}>ألغِ المستند</Button>
      <ConfirmDialog open={open} title="إلغاء المستند" tone="danger" onClose={() => setOpen(false)} confirmLabel="نعم" cancelLabel="عُد"
        onConfirm={() => { setOpen(false); setError("تعذّر الإلغاء."); }}><Text>يُلغى المستند.</Text></ConfirmDialog>
    </>
  );
}
/** A lost request: no refusal comes with it, only the sentence. */
function Lost() {
  const form = useActionForm(async () => { throw new Error("offline"); }, { failOffline: true });
  return <><ErrorAlert error={form.error} refusal={form.refusal} /><Button pending={form.pending} onClick={() => void form.submit(undefined as never)}>طلب ضائع</Button></>;
}
/** The page's own message, raised while a dialog of the same page is open. */
function UnderDialog() {
  const notify = useNotify();
  const [error, setError] = useErrorState<string | null>(null);
  const [open, setOpen] = useState(false);
  return (
    <>
      <ErrorAlert error={error} />
      <Button onClick={() => setOpen(true)}>افتح النافذة</Button>
      <ConfirmDialog open={open} title="نافذة" onClose={() => setOpen(false)} confirmLabel="نفّذ" cancelLabel="عُد"
        onConfirm={() => { setError("اختر موظفاً واحداً على الأقل."); notify.error("خطأ من جواب.", { key: "answer" }); }}><Text>تحتها رسالة الصفحة.</Text></ConfirmDialog>
    </>
  );
}
/** Refused with «check the marked fields», and this form marks none (`marks`: marks its field). */
function Refused({ name, marks = false }: { name: string; marks?: boolean }) {
  const form = useActionForm(async () => fail("VALIDATION_FAILED", marks ? { errors: [{ field: "qty", code: "required" }] } : undefined));
  return (
    <Form onSubmit={(e) => { e.preventDefault(); void form.submit(undefined as never); }}>
      <ErrorAlert error={form.error} refusal={form.refusal} />
      <TextInput label={`حقل ${name}`} error={form.fields.qty} />
      <Button type="submit" pending={form.pending}>{`أرسل ${name}`}</Button>
    </Form>
  );
}
/** Two states of one screen, and a code that the screen words itself: a new failure of one is not a new failure of the others. */
function Several() {
  const [first, setFirst] = useErrorState<string | null>(null);
  const [second, setSecond] = useErrorState<{ form: string | null }>({ form: null });
  const [code, setCode] = useErrorState<"size" | null>(null);
  const [lost, setLost] = useErrorState(false);
  return (
    <>
      <ErrorAlert error={first} /><ErrorAlert error={second.form} /><ErrorAlert error={code ? "الملف أكبر من المسموح." : null} />
      {lost ? <WarningAlert>لم يصل الجواب، فتأكد من السجل.</WarningAlert> : null}
      <Button onClick={() => { setLost(true); setFirst("الخطأ الأول."); }}>أخفق أولاً</Button>
      <Button onClick={() => setSecond({ form: "الخطأ الثاني." })}>أخفق ثانياً</Button>
      <Button onClick={() => { setFirst(null); setLost(false); setSecond({ form: null }); setCode("size"); }}>ملف كبير</Button>
    </>
  );
}
function Settles() {
  const { refresh, settling } = useSettledRefresh();
  return <Button pending={settling} onClick={refresh}>اقرأ الصفحة</Button>;
}

export function Cases({ next }: { next: string }) {
  const router = useRouter();
  const notify = useNotify();
  const doc = (n: number) => ({ id: `inv-${n}`, label: `INV-MAIN-00015${n}`, href: `/design/components?n=${n}` });
  const lines = ["لم تُسدَّد هذه الفاتورة بالكامل.", "صار رصيد صنف سالباً، فصحّحه بجرد أو إذن إضافة.", "خرجت كمية من تشغيلة منتهية الصلاحية."];
  return (
    <Stack gap="lg">
      <PageHeader title="حالات التنبيهات" />
      <Row>
        <PlainButton /><AfterDialog /><Lost /><UnderDialog /><Several /><Settles />
        <Button onClick={() => router.push(next)}>إلى الصفحة الأخرى</Button>
        {[1, 2, 3, 4, 5].map((n) => <Button key={n} onClick={() => notify.warnings(lines, doc(n), { op: "post" })}>{`تحذيرات ${n}`}</Button>)}
        <Button onClick={() => notify.success("سُجّلت.", { doc: doc(9) })}>نجاح بمستند</Button>
        <Button onClick={() => notify.warnings(["جواب أحدث للفاتورة الأولى."], doc(1), { op: "post" })}>تحذير أحدث 1</Button>
      </Row>
      <FilePick />
      <Card><Refused name="أ" marks /></Card>
      <Card><Refused name="ب" /></Card>
    </Stack>
  );
}
