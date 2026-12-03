"use client";

import { useState } from "react";
import { Alert, ErrorAlert } from "@/components/ui/Alert";
import { Amount } from "@/components/ui/Amount";
import { ApprovalDialog } from "@/components/ui/ApprovalDialog";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { DataTable } from "@/components/ui/DataTable";
import { ConfirmDialog, FormDialog } from "@/components/ui/dialogs";
import { FileInput } from "@/components/ui/FileInput";
import { Checkbox, CodeInput, NumberInput, RadioGroup, Select, TextInput } from "@/components/ui/inputs";
import { Actions, Columns, FilterBar, Row, Stack } from "@/components/ui/layout";
import { Link } from "@/components/ui/Link";
import { Chip, DescriptionList, List, ListItem } from "@/components/ui/List";
import { Pagination } from "@/components/ui/Pagination";
import { EmptyState, LoadingState } from "@/components/ui/states";
import { StatusBadge } from "@/components/ui/StatusBadge";
import { Tag } from "@/components/ui/Tag";
import { Heading, PageHeader, Text } from "@/components/ui/text";
import { Tree } from "@/components/ui/Tree";

type Item = { id: string; code: string; name: string; qty: string; cost: string; active: boolean };
const ITEMS: Item[] = [
  { id: "1", code: "SUG1", name: "سكر الأمل 1 كيلو", qty: "120", cost: "1180.5", active: true },
  { id: "2", code: "RICE5", name: "أرز بسمتي 5 كيلو", qty: "40", cost: "8200", active: false },
];

/** Every shared component with sample data (design preview only). */
export function Gallery() {
  const [cost, setCost] = useState(true);
  const [kind, setKind] = useState("stock");
  const [dialog, setDialog] = useState<"form" | "confirm" | "approve" | null>(null);
  const [file, setFile] = useState("لم يُختر ملف");
  const close = () => setDialog(null);
  return (
    <Stack gap="lg">
      <PageHeader eyebrow="المكونات" title="المكونات المشتركة" intro="كل شاشة تُركَّب من هذه المكونات فقط." actions={<Button variant="primary">إجراء رئيسي</Button>} />

      <Card>
        <Stack>
          <Heading>التنبيهات</Heading>
          <Alert tone="info">رسالة معلومات</Alert>
          <Alert tone="success">حُفظ الصنف</Alert>
          <Alert tone="warning" action={<Link href="#x">راجع الأسعار</Link>}>قد يكون التحديث طُبّق فعلاً</Alert>
          <Alert tone="error">تعذّر الحفظ — أعد المحاولة</Alert>
          <ErrorAlert error={null} />
        </Stack>
      </Card>

      <Card>
        <Stack>
          <Heading>الحقول</Heading>
          <Columns>
            <TextInput label="الاسم" hint="يظهر في الفاتورة" defaultValue="سكر" />
            <TextInput label="الاسم بالإنجليزية" error="الحقل مطلوب" defaultValue="" />
            <NumberInput label="السعر" defaultValue="1600" hint="بالجنيه" />
            <CodeInput label="الباركود" defaultValue="6221111111117" />
            <Select label="التصنيف" defaultValue="a" options={[{ value: "a", label: "سكر وحلويات" }, { value: "b", label: "مواد غذائية" }]} />
          </Columns>
          <RadioGroup legend="النوع" name="kind" value={kind} onChange={setKind} options={[{ value: "stock", label: "مخزني" }, { value: "service", label: "خدمة" }]} />
          <Checkbox label="الصنف نشط" defaultChecked />
          <FileInput label="الملف" buttonLabel="اختر ملفاً" statusText={file} loadingHint="جارٍ التجهيز…" accept=".xlsx,.csv" onFile={(f) => setFile(f.name)} />
          <Row>
            <Button variant="primary" pending pendingLabel="جارٍ الحفظ…">احفظ</Button>
            <Button>ثانوي</Button>
            <Button variant="ghost">نصّي</Button>
            <Button variant="danger">احذف</Button>
          </Row>
        </Stack>
      </Card>

      <Card>
        <Stack>
          <Heading>الجدول (بطاقات على الجوال)</Heading>
          <Checkbox label="أظهر عمود التكلفة (صلاحية)" checked={cost} onChange={(e) => setCost(e.target.checked)} />
          <DataTable
            rows={ITEMS}
            rowKey={(r) => r.id}
            rowState={(r) => (r.active ? undefined : "inactive")}
            columns={[
              { key: "code", header: "الرمز", cell: (r) => <Text variant="code">{r.code}</Text> },
              { key: "name", header: "الاسم", kind: "name", cell: (r) => <>{r.name} <Tag>موزون</Tag></> },
              { key: "qty", header: "الكمية", kind: "num", cell: (r) => r.qty },
              { key: "cost", header: "متوسط التكلفة", kind: "num", hidden: !cost, cell: (r) => <Amount value={r.cost} currency="SDG" /> },
              { key: "status", header: "الحالة", cell: (r) => <StatusBadge tone={r.active ? "posted" : "cancelled"}>{r.active ? "نشط" : "موقوف"}</StatusBadge> },
              { key: "act", header: "إجراءات", kind: "actions", cell: () => <Button variant="ghost">عدّل</Button> },
            ]}
          />
          <Pagination firstHref="#first" nextHref="#next" firstLabel="العودة إلى الأول" nextLabel="الصفحة التالية" />
        </Stack>
      </Card>

      <Card>
        <Stack>
          <Heading>القوائم والشجرة</Heading>
          <List><ListItem>سطر أول</ListItem><ListItem>سطر ثانٍ</ListItem></List>
          <List variant="chips"><Chip removeLabel="احذف 6221111111117" onRemove={() => {}}><bdi dir="ltr">6221111111117</bdi></Chip></List>
          <DescriptionList items={[{ term: "متوسط التكلفة", value: <Amount value="1180.5" currency="SDG" /> }, { term: "آخر تكلفة", value: "—" }]} />
          <Tree rows={[
            { id: "a", depth: 0, label: "مواد غذائية", actions: <Actions><Button variant="ghost">عدّل</Button></Actions> },
            { id: "b", depth: 1, label: "سكر وحلويات" },
            { id: "c", depth: 1, label: "قديم", inactive: true, after: <StatusBadge tone="cancelled">موقوف</StatusBadge> },
          ]} />
          <FilterBar><Select label="الحالة" options={[{ value: "a", label: "نشط" }]} /><Select label="النوع" options={[{ value: "a", label: "الكل" }]} /></FilterBar>
          <EmptyState action={<Button variant="primary">أضف صنفاً</Button>}>لا أصناف بعد</EmptyState>
          <LoadingState>جارٍ البحث…</LoadingState>
        </Stack>
      </Card>

      <Card>
        <Row>
          <Button onClick={() => setDialog("form")}>نافذة نموذج</Button>
          <Button onClick={() => setDialog("confirm")}>نافذة تأكيد</Button>
          <Button onClick={() => setDialog("approve")}>موافقة المدير</Button>
        </Row>
      </Card>
      <FormDialog open={dialog === "form"} title="وحدة جديدة" onClose={close} onSubmit={(e) => { e.preventDefault(); close(); }} submitLabel="احفظ" cancelLabel="إلغاء">
        <TextInput label="الاسم بالعربية" required />
      </FormDialog>
      <ConfirmDialog open={dialog === "confirm"} title="تحديث جماعي" onClose={close} onConfirm={close} confirmLabel="طبّق التحديث" cancelLabel="إلغاء">
        <Text>سيتغير 38 سعراً بنسبة 10%.</Text>
      </ConfirmDialog>
      <ApprovalDialog open={dialog === "approve"} title="موافقة المدير" description="الخصم أعلى من الحد المسموح" pinLabel="الرمز السري" submitLabel="وافق" cancelLabel="إلغاء" onApprove={close} onClose={close} />
    </Stack>
  );
}
