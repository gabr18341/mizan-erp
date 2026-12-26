"use client";

import { useRouter } from "next/navigation";
import { useState } from "react";
import { ErrorAlert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { ConfirmDialog } from "@/components/ui/dialogs";
import { Form } from "@/components/ui/Form";
import { TextInput } from "@/components/ui/inputs";
import { Row, Stack } from "@/components/ui/layout";
import { Heading, PageHeader, Text } from "@/components/ui/text";
import { useErrorState } from "@/lib/hooks/useErrorState";
import { useNotify } from "@/lib/hooks/useNotify";
import { fail } from "@/lib/actions/result";

const CLOSED = fail("PERIOD_CLOSED");

/** Each kind of message, raised as a screen raises it. */
export function NotesGallery() {
  const notify = useNotify();
  const router = useRouter();
  const [open, setOpen] = useState(false);
  const [error, setError] = useErrorState<string | null>(null);
  const [inDialog, setInDialog] = useState<string | null>(null);
  const [name, setName] = useState("");
  const [amount, setAmount] = useState("");
  const [wrong, setWrong] = useState<{ name?: string; amount?: string }>({});
  return (
    <Stack gap="lg">
      <PageHeader title="التنبيهات" />
      <Row>
        <Button onClick={() => notify.success("سُجّل السداد PV-000118.", { key: "pay", link: { label: "افتح سند الصرف", href: "/design/components" } })}>نجاح</Button>
        <Button onClick={() => notify.warning("راجع بعد الاعتماد:", { id: "inv-1", label: "INV-000151", href: "/design/components" }, { op: "post", list: ["صار رصيد صنف سالباً", "خرجت كمية من تشغيلة منتهية"] })}>تحذيرات</Button>
        <Button onClick={() => { for (let i = 1; i <= 7; i++) notify.warning(`تحذير رقم ${i}`, null); }}>سبعة تحذيرات</Button>
        <Button onClick={() => { notify.success("حُفظ العميل."); router.push("/design/components"); }}>احفظ وانتقل</Button>
        <Button onClick={() => router.push("/design/components")}>غادر الصفحة</Button>
        <Button onClick={() => setOpen(true)}>اسأل</Button>
      </Row>
      <ErrorAlert error={error} refusal={CLOSED} />
      <Card>
        <Form onSubmit={(e) => {
          e.preventDefault();
          const w = { name: name ? undefined : "اكتب الاسم.", amount: Number(amount) > 0 ? undefined : "اكتب المبلغ." };
          setWrong(w);
          setError(!w.name && !w.amount ? "الفترة المحاسبية لهذا التاريخ مغلقة." : null);
        }}>
          <Heading>نموذج</Heading>
          <TextInput label="الاسم" value={name} onChange={(e) => setName(e.target.value)} error={wrong.name} />
          {Array.from({ length: 24 }, (_, i) => <Text key={i}>سطر {i + 1}</Text>)}
          <TextInput label="المبلغ" value={amount} onChange={(e) => setAmount(e.target.value)} error={wrong.amount} />
          {Array.from({ length: 24 }, (_, i) => <Text key={i}>سطر {i + 25}</Text>)}
          <Button type="submit" variant="primary">أرسل النموذج</Button>
        </Form>
      </Card>
      <ConfirmDialog open={open} title="هل تعكس الإتلاف؟" onClose={() => { setOpen(false); setInDialog(null); }} confirmLabel="اعكس" cancelLabel="عُد" tone="danger"
        onConfirm={() => { notify.warning("تنبيه ينتظر إغلاق النافذة", null); setInDialog("تعذّر العكس."); }} notices={<ErrorAlert error={inDialog} />}>
        <Text>يعود المخزون كما كان.</Text>
      </ConfirmDialog>
    </Stack>
  );
}
