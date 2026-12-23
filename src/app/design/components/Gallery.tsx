"use client";

import { useState } from "react";
import { sumDecimal } from "@/lib/money/decimal-sum";
import { Alert, ErrorAlert } from "@/components/ui/Alert";
import { Amount } from "@/components/ui/Amount";
import { ApprovalDialog } from "@/components/ui/ApprovalDialog";
import { DateInput, DateRange } from "@/components/ui/DateInput";
import { DateFilter } from "@/components/ui/DateFilter";
import { PrintAction } from "@/components/ui/PrintAction";
import { Form } from "@/components/ui/Form";
import { DownloadLink } from "@/components/ui/DownloadLink";
import { ItemPicker } from "@/components/ui/ItemPicker";
import { SearchSelect } from "@/components/ui/SearchSelect";
import type { SelectOption } from "@/components/ui/SearchSelect";
import { LineItemsGrid } from "@/components/ui/LineItemsGrid";
import { QuantityInput } from "@/components/ui/QuantityInput";
import { Restricted, Warnings } from "@/components/ui/Restricted";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { DataTable } from "@/components/ui/DataTable";
import { ConfirmDialog, FormDialog } from "@/components/ui/dialogs";
import { FileInput } from "@/components/ui/FileInput";
import { CellCheckbox, CellInput, Checkbox, CodeInput, NumberInput, RadioGroup, Select, Switch, TextInput } from "@/components/ui/inputs";
import { Actions, Columns, FilterBar, Row, Stack } from "@/components/ui/layout";
import { PrintReportHeader } from "@/components/ui/PrintDocument";
import { printCompany } from "@/lib/print/company";
import { Link } from "@/components/ui/Link";
import { Pair } from "@/components/ui/Pair";
import { Chip, DescriptionList, List, ListItem } from "@/components/ui/List";
import { Pagination } from "@/components/ui/Pagination";
import { EmptyState, LiveStatus, LoadingState } from "@/components/ui/states";
import { StatusBadge } from "@/components/ui/StatusBadge";
import { Tag } from "@/components/ui/Tag";
import { Heading, PageHeader, Text } from "@/components/ui/text";
import { Tree } from "@/components/ui/Tree";
import { DocumentHeader } from "@/components/ui/DocumentHeader";
import { Tabs } from "@/components/ui/Tabs";
import { BalanceLoader } from "@/components/ui/BalanceLoader";
import { FactGrid } from "@/components/ui/FactGrid";
import { KpiCard, KpiGrid } from "@/components/ui/KpiCard";
import { NavCard, NavCardGrid } from "@/components/ui/NavCard";
import { PageSkeleton, SkeletonKpis } from "@/components/ui/Skeleton";
import { useUiMessages } from "@/lib/hooks/useUiMessages";

type Item = { id: string; code: string; name: string; qty: string; cost: string; active: boolean };
const ITEMS: Item[] = [
  { id: "1", code: "SUG1", name: "سكر الأمل 1 كيلو", qty: "120", cost: "1180.5", active: true },
  { id: "2", code: "RICE5", name: "أرز بسمتي 5 كيلو", qty: "40", cost: "8200", active: false },
];

type Line = { id: string; item: string; qty: string; unit: string };
const PICKER_ITEMS = [
  { id: "1", primary: "سكر الأمل 1 كيلو", secondary: "SUG1", meta: "حبة" },
  { id: "2", primary: "سكر ناعم 2 كيلو", secondary: "SUG2", meta: "حبة" },
  { id: "3", primary: "أرز بسمتي 5 كيلو", secondary: "RICE5", meta: "حبة" },
];

/** Every shared component with sample data (design preview only). */
const SELECT_ACCOUNTS: SelectOption[] = [
  ["1101", "الصندوق الرئيسي", "الأصول"], ["1102", "صندوق الفرع — بحري", "الأصول"], ["1103", "بنك الخرطوم", "الأصول"], ["1104", "بنك فيصل الإسلامي", "الأصول"],
  ["1200", "الذمم المدينة", "الأصول"], ["1300", "المخزون", "الأصول"], ["2100", "الموردون", "الخصوم"], ["2200", "ضريبة القيمة المضافة المستحقة", "الخصوم"],
  ["4100", "المبيعات", "الإيرادات"], ["4200", "مردودات المبيعات", "الإيرادات"], ["5101", "مصروف الإيجار", "المصروفات"], ["5102", "مصروف الكهرباء والمياه", "المصروفات"],
  ["5103", "مصروف الرواتب", "المصروفات"], ["5104", "مصروف النقل والترحيل", "المصروفات"], ["5105", "مصروف الصيانة", "المصروفات"], ["5106", "مصروفات بنكية", "المصروفات"],
].map(([code, label, group]) => ({ value: code!, label: label!, hint: code, group, disabled: code === "1200" || code === "2100" }));
const SELECT_CUSTOMERS: SelectOption[] = Array.from({ length: 240 }, (_, i) => ({
  value: `c${i}`, label: `${["محمد", "أحمد", "فاطمة", "عثمان", "إيمان", "الطيب", "هالة", "مصطفى"][i % 8]} ${["عبدالله", "الأمين", "حسن", "إبراهيم", "يوسف", "النور"][i % 6]} — ${["سوق أم درمان", "بحري", "الخرطوم ٢", "كوستي", "مدني"][i % 5]}`,
  hint: `C-${String(i + 1).padStart(4, "0")}`,
}));

export function Gallery() {
  const [cost, setCost] = useState(true);
  const [kind, setKind] = useState("stock");
  const [dialog, setDialog] = useState<"form" | "confirm" | "danger" | "warning" | "success" | "info" | "approve" | "approver" | "pending" | null>(null);
  const [approverId, setApproverId] = useState("m2");
  const [file, setFile] = useState("لم يُختر ملف");
  const [lines, setLines] = useState<Line[]>([{ id: "a", item: "سكر الأمل 1 كيلو", qty: "12", unit: "كرتونة" }, { id: "b", item: "أرز بسمتي 5 كيلو", qty: "", unit: "حبة" }]);
  const [query, setQuery] = useState("سك");
  const [account, setAccount] = useState("");
  const [picked, setPicked] = useState("");
  const [liveMessage, setLiveMessage] = useState<string | null>(null);
  const [qty, setQty] = useState("2");
  const [qtyUnit, setQtyUnit] = useState("p");
  const [lineQty, setLineQty] = useState("12");
  const [lineUnit, setLineUnit] = useState("p");
  const [submits, setSubmits] = useState(0);
  const [docDate, setDocDate] = useState("");
  const [dueDate, setDueDate] = useState("");
  const ui = useUiMessages();
  const [range, setRange] = useState({ from: "2026-12-01", to: "2026-12-31" });
  const [negative, setNegative] = useState(true);
  const [perm, setPerm] = useState({ view: true, edit: false });
  const [reason, setReason] = useState("");
  // m5-3: a parent that applies the change later (a URL-driven filter, a transition): the field keeps what is typed meanwhile
  const [lateDate, setLateDate] = useState("2026-12-03");
  const close = () => setDialog(null);
  return (
    <Stack gap="lg">
      <PageHeader eyebrow="المكونات" title="المكونات المشتركة" intro="كل شاشة تُركَّب من هذه المكونات فقط." actions={<Button variant="primary">إجراء رئيسي</Button>} />

      <Card>
        <Stack>
          <Heading>بطاقات الأقسام (NavCard)</Heading>
          <NavCardGrid label="أقسام المخزون">
            <NavCard href="#items" icon="box" title="الأصناف" description="ابحث عن صنف بالاسم أو الرمز أو الباركود." />
            <NavCard href="#transfers" icon="truck" title="التحويلات" description="انقل البضاعة بين المخازن والفروع." badge="جديد" />
            <NavCard href="#reports" icon="chart" title="التقارير" description="الأرصدة والقيمة والحركة." />
          </NavCardGrid>
        </Stack>
      </Card>

      <Card>
        <Stack>
          <Heading>الأرقام (KpiCard بأيقونة)</Heading>
          <KpiGrid label="أرقام اليوم">
            <KpiCard label="مبيعات اليوم" value="1,250,000" unit="ج.س" icon="trend" hint="12 فاتورة · بعد المرتجعات" href="#sales" />
            <KpiCard label="ديونك عند العملاء" value="430,000" unit="ج.س" icon="wallet" tone="warn" hint="5 عملاء · المتأخر 120,000" />
            <KpiCard label="أصناف ناقصة" value="3" icon="alert" hint="تحت الحد الأدنى — اطلبها" />
          </KpiGrid>
        </Stack>
      </Card>

      <Card>
        <Stack>
          <Heading>المعلومات مقسّمة (FactGrid)</Heading>
          <FactGrid items={[
            { label: "التاريخ", icon: "calendar", value: "06/12/2026" },
            { label: "العميل", icon: "user", value: "محمد أحمد" },
            { label: "الإجمالي", icon: "receipt", value: "10,000 ج.س" },
            { label: "المدفوع", icon: "check", value: "4,000 ج.س", tone: "good" },
            { label: "المتبقي", icon: "wallet", value: "6,000 ج.س", tone: "warn", hint: "يستحق في 05/01/2027" },
          ]} />
          <DescriptionList items={[{ term: "رقم الفاتورة", value: "INV-MAIN-000001" }, { term: "الفرع", value: "الفرع الرئيسي" }]} />
        </Stack>
      </Card>

      <Card>
        <Stack>
          <Heading>الانتظار: الأزرار، الهياكل، والميزان</Heading>
          <Row>
            <Button variant="primary" pending pendingLabel="جارٍ الحفظ…">احفظ</Button>
            <Button icon="print">اطبع</Button>
            <Button icon="plus" href="#new">فاتورة جديدة</Button>
          </Row>
          <SkeletonKpis />
          <PageSkeleton variant="list" label="جارٍ تحميل الصفحة" />
          <BalanceLoader label="لحظة، نوازن أرقامك" messages={["نرتّب حساباتك…", "نوازن المخزون والمبيعات…", "نجهّز أرقامك لك…"]} />
        </Stack>
      </Card>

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
          <FileInput messages={ui.file} label="الملف" buttonLabel="اختر ملفاً" statusText={file} loadingHint="جارٍ التجهيز…" accept=".xlsx,.csv" acceptHint="ملف Excel (xlsx) أو CSV" onFile={(f) => setFile(f.name)} />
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
          <Heading>جدول قابل للتحرير (gridFrom)</Heading>
          <Text variant="meta">editable: لكل صندوق حد أدنى على الصندوق نفسه (size: s، m، l، xl، date، qty). gridFrom يحدد العرض الذي يصير منه الجدول شبكة: md 1024، lg 1280، xl 1440؛ وتحته بطاقات. qty: الكمية فوق وحدتها.</Text>
          <DataTable editable gridFrom="md" label="سطور مثال" rows={[{ id: "1", name: "سكر الأمل 1 كيلو" }]} rowKey={(r) => r.id}
            columns={[
              { key: "name", header: "الصنف", kind: "name", cell: (r) => r.name },
              { key: "qty", header: "الكمية", size: "qty", cell: () => (
                <QuantityInput labelHidden label="الكمية — سكر الأمل" value={lineQty} onChange={setLineQty} units={[{ value: "p", label: "حبة" }, { value: "c", label: "كرتونة" }]} unitValue={lineUnit} onUnitChange={setLineUnit} unitLabel="الوحدة — سكر الأمل" decimals={3} messages={ui.quantity} />
              ) },
              { key: "note", header: "ملاحظة", size: "l", cell: () => <TextInput labelHidden label="ملاحظة — سكر الأمل" value="" onChange={() => {}} /> },
            ]} />
        </Stack>
      </Card>

      <Card>
        <Stack>
          <Heading>القوائم والشجرة</Heading>
          <List><ListItem>سطر أول</ListItem><ListItem>سطر ثانٍ</ListItem></List>
          <List variant="chips"><Chip removeLabel="احذف 6221111111117" onRemove={() => {}}><bdi dir="ltr">6221111111117</bdi></Chip></List>
          <DescriptionList items={[{ term: "متوسط التكلفة", value: <Amount value="1180.5" currency="SDG" /> }, { term: "آخر تكلفة", value: "—" },
            { term: "فواتير / مدفوعات", value: <Pair first="23,400 ج.س" second="5,850 ج.س" /> }, { term: "في خانة رقمية", value: <Text variant="num" as="span"><Pair first="3" second="10" /></Text> }]} />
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

      <Card data-testid="gallery-live-status">
        <Stack>
          <Heading>سطر الحالة (LiveStatus)</Heading>
          <Text variant="meta">يبقى في الصفحة فارغاً ولا يأخذ مكاناً؛ ما يُكتب فيه يُعلَن لقارئ الشاشة مرة واحدة (تأكيد الحفظ خارج المحرّر).</Text>
          <Row>
            <Button onClick={() => setLiveMessage("حُفظت المسودة ADJ-MAIN-12.")}>اعرض رسالة الحفظ</Button>
            <Button variant="ghost" onClick={() => setLiveMessage(null)}>أفرغ السطر</Button>
          </Row>
          <LiveStatus focusable>{liveMessage}</LiveStatus>
        </Stack>
      </Card>

      <Card>
        <Stack>
          <Heading>قائمة قابلة للبحث (SearchSelect)</Heading>
          <Columns>
            <SearchSelect label="الحساب" options={SELECT_ACCOUNTS} messages={ui.select} value={account} onChange={setAccount} placeholder="اختر الحساب" required
              hint="اكتب جزءاً من الاسم أو الرقم: «ايجار» أو «٥١٠١». الحسابات الرئيسية لا تُختار." />
            <SearchSelect label="العميل" options={SELECT_CUSTOMERS} messages={ui.select} defaultValue="" name="customer" placeholder="كل العملاء" clearable />
          </Columns>
          <Text variant="meta" testId="select-value">الحساب المختار: {account || "—"}</Text>
        </Stack>
      </Card>

      <Card>
        <Stack>
          <Heading>أسطر المستند</Heading>
          <Form onSubmit={(e) => { e.preventDefault(); setSubmits((n) => n + 1); }}>
          <ItemPicker label="الصنف" query={query} onQueryChange={setQuery} loadingLabel="جارٍ البحث…" emptyLabel="لا نتائج" countLabel={ui.pickerCount}
            options={PICKER_ITEMS.filter((o) => o.primary.includes(query.trim()) || o.secondary.toLowerCase().includes(query.trim().toLowerCase()))}
            onPick={(o) => { setPicked(o.primary); setQuery(o.primary); }} onEnter={(q) => setPicked(q)} hint="يقبل الماسح: Enter يفتح الصنف المطابق" />
          <Text variant="meta" testId="picker-submits">مرات إرسال النموذج: {submits}</Text>
          </Form>
          {picked ? <Text variant="meta">الصنف المختار: {picked}</Text> : null}
          <LineItemsGrid
            rows={lines} rowKey={(l) => l.id} addLabel="أضف سطراً" addedMessage={ui.lineAdded} removedMessage={ui.lineRemoved} errorSummary={ui.tableErrors} removeLabel={(l) => `احذف ${l.item}`} removeHeader="حذف"
            onAdd={() => setLines((c) => [...c, { id: String(c.length + 1) + Math.random(), item: "صنف جديد", qty: "1", unit: "حبة" }])}
            onRemove={(l) => setLines((c) => c.filter((x) => x.id !== l.id))}
            rowErrors={(l) => (l.qty === "" ? "الكمية مطلوبة" : undefined)}
            totals={{ item: "الإجمالي", qty: sumDecimal(lines.map((l) => l.qty)) ?? "—" }}
            columns={[
              { key: "item", header: "الصنف", kind: "name", cell: (l) => l.item },
              { key: "unit", header: "الوحدة", cell: (l) => l.unit },
              { key: "qty", header: "الكمية", kind: "num", cell: (l) => <CellInput label={`الكمية — ${l.item}`} value={l.qty} onChange={(e) => setLines((c) => c.map((x) => (x.id === l.id ? { ...x, qty: e.target.value } : x)))} invalid={l.qty === ""} /> },
            ]}
          />
          <QuantityInput label="الكمية" value={qty} onChange={setQty} units={[{ value: "p", label: "حبة" }, { value: "k", label: "كيلو" }]} unitValue={qtyUnit} onUnitChange={setQtyUnit} unitLabel="الوحدة" decimals={qtyUnit === "p" ? 0 : 3} messages={ui.quantity} hint="تقبل الأرقام العربية" />
          <DateInput label="تاريخ المستند" value={docDate} onChange={setDocDate} messages={ui.date} defaultToday="Africa/Khartoum" hint="يوم/شهر/سنة — اليوم بتوقيت الشركة" />
          <Form onSubmit={(e) => e.preventDefault()}>
            <DateInput label="تاريخ التسليم" value={dueDate} onChange={setDueDate} messages={ui.date} name="due" min="2026-01-01" max="2027-12-31" hint="اكتب الأرقام فقط (25122026) أو اختر من التقويم" />
            <Text variant="meta" testId="due-date-value">القيمة: {dueDate || "—"}</Text>
            <Row>
              <Button onClick={() => setDueDate("2026-07-01")}>ضع تاريخاً من الخارج</Button>
              <Button onClick={() => setDueDate("")}>امسح التاريخ</Button>
              <Button type="reset" onClick={() => setDueDate("")}>أعد النموذج</Button>
            </Row>
          </Form>
          <DateRange from={range.from} to={range.to} onChange={setRange} messages={ui.date} fromLabel="من تاريخ" toLabel="إلى تاريخ" invalidMessage="تاريخ البداية بعد تاريخ النهاية" />
          <Switch label="السماح بالمخزون السالب" checked={negative} onChange={setNegative} hint="يؤثر على كل المخازن" />
          <Row>
            <Text variant="meta">عرض</Text><CellCheckbox label="المبيعات — عرض" checked={perm.view} onChange={(v) => setPerm((p) => ({ ...p, view: v }))} />
            <Text variant="meta">تعديل</Text><CellCheckbox label="المبيعات — تعديل" checked={perm.edit} onChange={(v) => setPerm((p) => ({ ...p, edit: v }))} />
          </Row>
          <Row><DownloadLink href="/design/components" filename="items.csv" variant="button">نزّل CSV</DownloadLink><DownloadLink href="/design/components" filename="items.csv">أو كرابط</DownloadLink></Row>
          <Restricted title="التكلفة مخفية">لا تملك صلاحية عرض التكلفة. اطلب من المالك منحك إياها.</Restricted>
          <Warnings warnings={[{ code: "RATE_STALE", message: "سعر الدولار قديم — حدّثه" }]} unavailable="التنبيهات غير متاحة لأن الطلب أُعيد" />
          <Warnings warnings={null} unavailable="التنبيهات غير متاحة لأن الطلب أُعيد" />
        </Stack>
      </Card>

      <Card>
        <Stack>
          <Heading>المستند: التبويبات والترويسة</Heading>
          <Tabs label="التحويلات" active="incoming" items={[
            { id: "outgoing", label: "صادرة", href: "/design/components?tab=outgoing" },
            { id: "incoming", label: "واردة", href: "/design/components?tab=incoming", count: 3 },
            { id: "drafts", label: "مسودات", href: "/design/components?tab=drafts" },
          ]} />
          <DocumentHeader eyebrow="إتلاف" title="ADJ-MAIN-12" status={{ tone: "posted", label: "منفّذ" }} timelineLabel="سجل المستند"
            meta={[{ term: "المخزن", value: "المخزن الرئيسي" }, { term: "السبب", value: "منتهي الصلاحية" }]}
            timeline={[
              { key: "c", label: "أنشأه", who: "store@example.test", when: "03/12/2026 10:15" },
              { key: "p", label: "نفّذه", who: "manager@example.test", when: "03/12/2026 11:00" },
            ]}
            links={[{ label: "مستند العكس ADR-MAIN-3", href: "/design/components" }]} />
        </Stack>
      </Card>

      <Card data-testid="gallery-report-filter">
        <Stack>
          <Heading>تصفية تقرير (DateFilter) وطباعته (PrintAction)</Heading>
          <Form action="/design/components">
            <FilterBar>
              <DateFilter label="من يوم (تصفية)" name="gfrom" defaultValue="2026-11-01" />
              <DateFilter label="إلى يوم (تصفية)" name="gto" defaultValue="" />
            </FilterBar>
            <Row><Button type="submit" variant="primary">اعرض</Button><PrintAction label="اطبع" /></Row>
          </Form>
          <PrintReportHeader company={printCompany({ name: "النيل للتجارة", tax_number: "300123456700003", city: "الخرطوم" }, { en: false })}
            labels={{ taxNumber: "الرقم الضريبي", commercialRegistration: "السجل التجاري", number: "الرقم", branch: "الفرع", status: "الحالة", phone: "الهاتف", address: "العنوان" }} title="رأس الطباعة: يظهر على الورق فقط"
            scope={[{ term: "الفترة", value: "01/11/2026 – 30/11/2026" }]} />
          <DateInput label="تاريخ بأب متأخر" value={lateDate} onChange={(v) => { setTimeout(() => setLateDate(v), 1000); }} messages={ui.date}
            hint={`القيمة عند الأب: ${lateDate || "—"}`} />
        </Stack>
      </Card>
      <Card>
        <Row>
          <Button onClick={() => setDialog("approver")}>موافقة باختيار المعتمِد</Button>
          <Button onClick={() => setDialog("danger")}>نافذة خطرة بسبب</Button>
          <Button onClick={() => setDialog("form")}>نافذة نموذج</Button>
          <Button onClick={() => setDialog("pending")}>نافذة قيد الحفظ</Button>
          <Button onClick={() => setDialog("confirm")}>نافذة تأكيد</Button>
          <Button onClick={() => setDialog("warning")}>نافذة تحذير</Button>
          <Button onClick={() => setDialog("success")}>نافذة نجاح</Button>
          <Button onClick={() => setDialog("info")}>نافذة معلومة</Button>
          <Button onClick={() => setDialog("approve")}>موافقة المدير</Button>
        </Row>
      </Card>
      <FormDialog open={dialog === "form"} title="وحدة جديدة" onClose={close} onSubmit={(e) => { e.preventDefault(); close(); }} submitLabel="احفظ" cancelLabel="إلغاء">
        <TextInput label="الاسم بالعربية" required />
      </FormDialog>
      <FormDialog open={dialog === "pending"} title="حفظ قيد التنفيذ" pending stall={{ message: ui.stalled }} onClose={close} onSubmit={(e) => e.preventDefault()} submitLabel="احفظ" cancelLabel="إلغاء">
        <Text>الطلب قيد التنفيذ: لا تُغلق النافذة حتى ينتهي.</Text>
      </FormDialog>
      <ConfirmDialog open={dialog === "warning"} title="إغلاق الفترة المحاسبية" tone="warning" description="لن تُقبل قيود جديدة بتاريخ نوفمبر بعد الإغلاق." onClose={close} onConfirm={close} confirmLabel="أغلق الفترة" cancelLabel="إلغاء">
        <Text>يمكن للمالك إعادة فتح الفترة لاحقاً من الإعدادات.</Text>
      </ConfirmDialog>
      <ConfirmDialog open={dialog === "success"} title="اكتمل الجرد" tone="success" description="طُبّقت فروقات 12 صنفاً على المخزن الرئيسي." onClose={close} onConfirm={close} confirmLabel="اعرض التقرير" cancelLabel="إغلاق">
        <Text>يمكنك طباعة تقرير الفروقات الآن أو لاحقاً من صفحة الجرد.</Text>
      </ConfirmDialog>
      <ConfirmDialog open={dialog === "info"} title="سعر الدولار" tone="info" description="آخر تحديث للسعر كان قبل 3 أيام." onClose={close} onConfirm={close} confirmLabel="حدّث السعر" cancelLabel="لاحقاً">
        <Text>الفواتير بالدولار تُحسب بآخر سعر محفوظ.</Text>
      </ConfirmDialog>
      <ConfirmDialog open={dialog === "confirm"} title="تحديث جماعي" description="سيتغير 38 سعراً بنسبة 10%." onClose={close} onConfirm={close} confirmLabel="طبّق التحديث" cancelLabel="إلغاء">
        <Text>سيتغير 38 سعراً بنسبة 10%.</Text>
      </ConfirmDialog>
      <ConfirmDialog open={dialog === "danger"} title="عكس القيد" onClose={() => { setReason(""); close(); }} onConfirm={close} confirmLabel="اعكس القيد" cancelLabel="إلغاء" tone="danger" description="لا يمكن التراجع عن هذه الخطوة."
        reason={{ label: "سبب العكس", value: reason, onChange: setReason, required: true, hint: "يُحفظ في سجل التدقيق" }}>
        <Text>سيُنشأ قيد عكسي ولا يمكن حذفه.</Text>
      </ConfirmDialog>
      <ApprovalDialog open={dialog === "approve"} title="موافقة المدير" description="الخصم أعلى من الحد المسموح" pinLabel="الرمز السري" submitLabel="وافق" cancelLabel="إلغاء" onApprove={close} onClose={close} />
      <ApprovalDialog open={dialog === "approver"} title="موافقة على الإتلاف" pinLabel="رمز PIN للمعتمِد" submitLabel="وافق" cancelLabel="إلغاء" onApprove={close} onClose={close}
        approver={{ label: "المعتمِد", value: approverId, onChange: setApproverId, options: [{ value: "m2", label: "manager@example.test — مدير فرع" }, { value: "m1", label: "owner@example.test — المالك" }] }}>
        <Text>سكر الأمل 1 كيلو — 5 حبة (تالف)</Text>
      </ApprovalDialog>
    </Stack>
  );
}
