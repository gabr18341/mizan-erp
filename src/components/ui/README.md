# Shared UI components

Every screen is composed from these components. Every `.tsx` file under `src` except `src/components/ui` (features, pages, and any new
file under `src/components` or `src/lib`) may not use raw `<button> <input> <select> <textarea> <table> <dialog> <form> <label>
<fieldset> <style>`, `createElement` of those, `motion.button` and similar, `role="dialog"`, `dangerouslySetInnerHTML`, nor `className` /
`style` (also spread in): that is enforced by ESLint (`no-restricted-syntax`, `eslint.config.mjs`) and fails CI. A need the library does not
meet (a hidden input, a server-action form, a download link, a third-party widget that needs `className`) is met by adding or extending a
component here (`HiddenInput`, `Form action`, `DownloadLink`, ...), never by an exception in feature code. Variants come from props. Texts always come from i18n
(`useTranslations`) and are passed in as props; no component here contains a hard-coded sentence.

Existing screens (accounting, platform, the 9a catalog screens) are on the legacy allowlist `eslint-legacy-ui-files.json`; it
can only shrink (`__tests__/ui-rule.test.ts`). To widen the rule to a new area nothing is needed: new files are covered at once.
To migrate a legacy file: move it onto these components, delete its line from the JSON and from `PINNED` in the test.

A live gallery of everything below: `/design/components` (design preview mode).

All components are RTL-correct (logical CSS properties), keep 44 px touch targets, and are safe to render on the server unless noted "client".

## Layout (`layout.tsx`)
| Component | Props | Use |
|---|---|---|
| `Stack` | `gap?: "md"\|"lg"`, `noPrint?` | vertical rhythm; `lg` between sections |
| `Row` | `noPrint?` | horizontal group that wraps (buttons) |
| `Actions` | | row actions aligned to the end |
| `Columns` | | two columns from tablet up |
| `Grow` | `basis?: number` | a Row child that takes the free width |
| `Panel` | | bordered group inside a card |
| `FilterBar` | | filter controls in an auto-fit grid |
| `StickyBar` | | save bar kept in view above the bottom nav |
| `NoPrint` / `PrintPreview` | | hide on paper / scaled on-screen preview of a print layout |
| `PaperFrame` | | a page that is one printable document without the app shell (the public share link): A4-wide sheet, plain on paper |

```tsx
<Stack gap="lg"><PageHeader title="…" /><Card><Row><Button variant="primary">…</Button></Row></Card></Stack>
```

## Text (`text.tsx`)
- `PageHeader { eyebrow?, title, intro?, actions?, noPrint? }` the only place for the page h1.
- `Heading { level?: "page"|"feature", id? }`, `Text { variant?: "body"|"meta"|"code"|"num"|"label", as?, testId? }`, `SrOnly`.
- `Tag` (small label next to a name), `Link { href, tap?, onClick? }` (text link; for a button-looking link use `Button href`).

## Messages (the owner's table, T014-2)
| What is said | With | Where it appears |
|---|---|---|
| an operation succeeded | `useNotify().success(text, { link?, key? })` | green note, goes by itself; it survives `router.push` |
| check something after it | `useNotify().warning(text, { list? })` | orange note, stays; several warnings = one note with a list |
| the operation was refused | `<ErrorAlert error refusal? action? testId? />` in the form | red note, stays, leaves with its page; inside a `Dialog` it is a line of the dialog |
| a field is wrong | the `error` prop of the input, `rowError` of a table | at the field; `Form` moves to the first one after a submit |
| a question first | `ConfirmDialog` | dialog |
| a group of fields is wrong (no input of its own to say it at) | `<FieldError>` | at the group; `Form` moves to it |
| a lasting state of the page | `Alert { tone?, action? }`, `Banner`; in red or green `PageState { tone, action? }` (a list that could not be read, a file with wrong lines) | where it is drawn |

- The app imports only `useNotify` and `ErrorAlert`; `Notifications` is mounted once in `Providers`, `notify-store` and `Raised` are its inside. The auth pages and the till's selling screen keep their messages in place.
- The lint rule `mizan/messages` (`scripts/eslint/messages.mjs`) refuses `Alert` and `Banner` in the success or error tone, and the centre's inside, outside `eslint-inline-message-files.json`; that list only shrinks (`messages-rule.test.ts`).
- An orange note crosses to other pages: `warning(text, doc, more?)`, `warnings(list, doc, { op })` and `saved(text, again, doc)` take the document (`{ id, label, href? }`; `ofThisPage(id, number)` on its own page, `byName(name)` for a record without a page, `null` when there is none). It is kept per document and operation. A figure, a way back or an instruction that is needed later stays on the page too, never only in a note.
- What a screen refuses is kept in `useErrorState` (or `useRefusalError`, or comes from `useActionForm`), never in `useState`: each `set` is a new failure and is said again, also with the same sentence (`said-again.test.ts` reads every screen). Under an open dialog a red note is drawn inside it.
- A page that saves without a `<form>` is wrapped in `SavedByButtons` (from `Form`), and a save button that is not the primary one carries `data-saves`: pressing it shows a closed refusal again.
- `key`: the operation. A note of the same key takes the place of the one before it.
- After an operation read the page with `useSettledRefresh()`: buttons are `pending` while `settling`, then follow the server's state; after 15 seconds without an answer they are given back, with an orange note that offers to load the page again. No `done` of the component's own.
- Server error code to text: `useActionForm()` (`.error` for the form, `.fields` per field) and `useErrorMessages()`; never write error sentences in a component.
- Tests: `e2e/notice.ts` (`expectNotice(page, kind, text)`); preview `/design/notes`.

```tsx
const form = useActionForm(saveAction);
<ErrorAlert error={form.error} /> <TextInput label={t("name")} error={form.fields.name} … />
```

## Inputs (`inputs.tsx`, built on `Field`)
`TextInput`, `NumberInput { integer? }` (ltr + keypad), `CodeInput` (ltr), `Select { options? | children }`, `Textarea`,
`Checkbox { label, error? }`, `RadioGroup { legend, name, value, options, onChange, errors? }`, `Fieldset { disabled?, gap? }`,
`CellInput { label, invalid? }` (an input inside a table cell: the accessible name is required).
All take `label`, `hint?`, `error?` plus the normal input attributes. `FileInput` (client): `{ label, buttonLabel, statusText, loadingHint, accept?, disabled?, onFile }`
localized, disabled until hydrated with the hint shown. `Form { onSubmit, gap?, native?, onChange?, formRef? }` (client; stacked, `noValidate` unless `native`; moves to the first wrong field after a submit).
`Button` (existing; same props and look) gained `pending` and `pendingLabel`: disabled, `aria-busy`, no double submit.

## Cards, facts and waiting (`NavCard.tsx`, `FactGrid.tsx`, `KpiCard.tsx`, `Skeleton.tsx`, `BalanceLoader.tsx`, `Spinner.tsx`)
- `NavCardGrid { label }` + `NavCard { href, icon, title, description?, badge? }`: a hub page's sections. The whole card is the link
  (icon tile, title, one-line description, a forward chevron mirrored in RTL that turns into a spinner while the page loads).
- `FactGrid { items: {label, value, icon?, hint?, tone?: "warn"|"good"}[], columns?: 2|3|4 }`: facts of a document or a customer as
  a ruled grid of label / value cells (a `<dl>`) instead of a sentence. `DescriptionList` is the plain two-column form of the same idea.
- `KpiCard { …, icon? }`: a dashboard figure; the icon sits in a tile beside the label. The figure shrinks with the card (container units).
- `Button { icon?, pending?, pendingLabel? }`: `icon` before the label; `pending` shows a spinner (and `pendingLabel`), disables and marks
  busy. A `Button href` shows a spinner while its navigation is on its way (`LinkPending`, client, `useLinkStatus`).
- Skeletons: `Skeleton { width, height }`, `SkeletonText`, `SkeletonKpis`, `SkeletonNavCards`, `SkeletonTable`, `SkeletonForm`,
  `SkeletonHeader`, `SkeletonGroup { label }` and `PageSkeleton { variant: "hub"|"list"|"detail"|"form"|"dashboard"|"report", label }`.
  The group is one polite status; the shapes are hidden from assistive technology; the shimmer stops under reduced motion.
  In a page: `<Suspense fallback={<RouteSkeleton variant="list" />}>` (`src/components/Loaders.tsx` adds the translated label).
- `BalanceLoader { label, messages?, size?, fullPage? }`: the Mizan scale weighing (the beam tips ±7°, each pan follows its end), CSS only,
  still under reduced motion; up to three messages take turns. Translated: `BrandLoader` (`src/components/Loaders.tsx`), used by the
  company shell while it loads and by the public share page.
- `Icon { name, size?: "sm"|"md"|"lg", flip? }`: line icons (decorative, aria-hidden); `flip` mirrors a directional icon in RTL.

## Data (`DataTable.tsx`, `List.tsx`, `Tree.tsx`, `Pagination.tsx`, `states.tsx`)
- `DataTable<T> { columns, rows, rowKey, rowState?, rowAttrs?, cards? = true, dense?, label? }`. Columns are declared once:
  `{ key, header, kind?: "text"|"name"|"num"|"actions", mobileLabel?, rowHeader?, hidden?, cell, cellTestId?, cellTone? }`.
  On a phone each row is a card (`data-label` from the header). `hidden: true` (use it for permission-based columns such as cost)
  removes the column completely: its header and cells are never rendered, but this does NOT keep data off the page: `rows` passed to a client component are serialized into the page payload whether or not a column renders them. The caller must not select or pass hidden data (cost: read it on the server only when the member may see it).
- `List { variant?: "plain"|"results"|"chips" }` + `ListItem`, `DescriptionList { items: {term,value}[] }`, `Chip { removeLabel, onRemove, note? }`.
- `Tree { rows: {id, depth, label, after?, inactive?, actions?}[] }`, `Pagination { firstHref, nextHref, firstLabel, nextLabel }`,
  `EmptyState { action? }`, `LoadingState`, `StatusBadge`, `Amount` (existing).
- `LiveStatus { children?, statusRef?, focusable? }`: a polite status line that stays mounted (empty, it takes no room), so a message put
  into it later is announced once. Place it outside anything that remounts (a draft's confirmation outside the editor keyed on the stored
  version). `statusRef` lets the parent scroll it into view; `focusable` (tabIndex -1, never in the Tab order) lets a script focus it
  instead of a text box on a touch screen. Gallery: «سطر الحالة (LiveStatus)».

```tsx
<DataTable rows={items} rowKey={(r) => r.id} columns={[
  { key: "name", header: t("name"), kind: "name", cell: (r) => r.name },
  { key: "cost", header: t("cost"), kind: "num", hidden: !canSeeCost, cell: (r) => <Amount … /> },
]} />
```

## Dialogs (`Dialog.tsx` existing, `dialogs.tsx`, `ApprovalDialog.tsx`; all client)
- `Dialog` (existing) gained `dismissible?` (default true; `false` disables the close button and Escape).
- `FormDialog { open, title, onClose, onSubmit, pending?, error?, submitLabel, cancelLabel, wide?, stall? }` fields as children, Save/Cancel built in. While `pending` the submit button is busy and the dialog cannot be dismissed.
- `ConfirmDialog { open, title, onClose, onConfirm, confirmLabel, cancelLabel, backLabel?, stall?, pending?, confirmDisabled?, tone?: "default"|"danger", reason?: { label, value, onChange, required?, error?, hint? }, notices? }` ask before something irreversible; state what will happen as the children. `tone="danger"` styles the button; a required `reason` keeps it off until a non-blank reason is typed. Not dismissible while `pending`.
- `ApprovalDialog { open, title, description?, pinLabel, requiredMessage?, submitLabel, cancelLabel, onApprove(pin), onClose, pending?, error?, fieldError?, stall? }` manager PIN. The PIN is cleared after use, after a refusal and when `onApprove` throws or rejects (`runApproval`). Password managers are told not to save or fill it (`data-1p-ignore`, `data-lpignore`, `data-bwignore`, `data-form-type="other"`, `autocomplete="off"`, no `name`): a PIN is a one-off approval code, not the user's password, and a saved PIN would let anyone at that device approve. TanStack Query keeps mutation variables, so callers using `useActionForm` should reset the mutation after an approval. For the 9b discount/void approvals.
- Stalled requests (m3-5): `stall: { message, onStalled?, afterMs? }` (message = `useUiMessages().stalled`). Without an answer after `afterMs` (60 s, `PENDING_STALL_MS`) the dialog shows the message, Cancel/Escape work again and `onStalled` runs once, so the caller can mark the outcome as unknown (the bulk price update locks its list). Opt-in: dialogs that do not pass it (the live accounting ones) behave as before. `usePendingStall(active, onStalled?, ms?)` gives the same for a hand-built Dialog.
- `OperationList { rows }` (`OperationList.tsx`, T014-5): the lines of the audit log under their days: time, who, a sentence made of pieces (`title`, each with an optional `href`), what
  changed (`facts`, with `before` it draws the arrow in the direction of reading), notes and other documents. It holds no sentence. Preview: `/design/settings/audit`.
- Messages (m3-3): no shared component holds a sentence. `useUiMessages()` (`@/lib/hooks/useUiMessages`, i18n namespace `ui`, ICU plurals) returns `date`, `quantity`, `tableErrors` (DataTable `errorSummary`, required with `rowError`), `pickerCount` (ItemPicker `countLabel`), `lineAdded` / `lineRemoved` (LineItemsGrid `addedMessage` / `removedMessage`, plus `errorSummary`) and `stalled`.
- Printing: `LabelSheet` (client; barcode labels laid out in millimetres from `src/lib/inventory/label-layout`), lazy-load it with `next/dynamic`.

## Documents, pickers, dates, switches (fix round 2, for stock documents and reports)
- `LineItemsGrid<T> { rows, rowKey, columns, onAdd, onRemove, addLabel, removeLabel(row,i), removeHeader, rowErrors?(row,i), totals?, emptyLabel?, maxRows?, disabled?, label?, addedMessage?, removedMessage? }` the lines of a document: a DataTable of editable cells (cards on a phone), a remove button per line (accessible name from `removeLabel`), an add button, per-line errors under their line (from `lines[i].field` server errors), and a totals row. The grid has no money or quantity logic: totals come from the caller: sum with `sumDecimal(values, scale = 6)` from `@/lib/money/decimal-sum` (BigInt micro-units, exact, no floats, no decimal.js; returns null for a non-number or too many decimals). Focus follows the action (a new line gets focus on its first control; after a remove, on the line that took its place, else the add button) and a polite live region announces the add/remove.
- `DataTable` also takes `footer` (totals by column key; hidden columns are left out) and `rowError`.
- `ItemPicker { label, query, onQueryChange, options, onPick, onEnter?, loading?, loadingLabel, emptyLabel, countLabel, hint?, error?, disabled?, inputRef? }` (`inputRef`: the search box, to give it focus again after a save; one polite status node is always rendered; only its text changes, m3-7) search-as-you-type combobox (ARIA combobox + listbox, arrows, Enter, Escape). It only displays `options` (`{ id, primary, secondary?, meta? }`); the parent owns the query, the debounce and the request to `/api/inventory/lookup`. Scanner safe: Enter never submits the form; with nothing highlighted it calls `onEnter(query)` so the parent can resolve the exact code. Keyboard model: `combobox-model.ts`.
- `SearchSelect { label, options, messages, value? | defaultValue?, onChange?, name?, required?, placeholder?, clearable?, hint?, error?, disabled?, labelHidden?, limit? }` a select whose list can be searched, for lists that grow (accounts, customers, warehouses, categories, boxes). `options` = `{ value, label, hint?, keywords?, disabled?, group? }` (`hint`: a code shown left-to-right after the label and searched; `keywords`: searched but not shown; `group`: heading; `disabled`: shown, not chosen, e.g. control accounts). Matching (`search-select-model.ts`): every typed word must appear in the label, hint or keywords, in any order; Arabic is folded (أ إ آ → ا, ة → ه, ى → ي, harakat and tatweel ignored, Arabic-Indic digits → Latin); labels starting with the query come first. Keyboard: ARIA combobox + listbox (arrows, Alt+arrows, Home/End, PageUp/PageDown, Enter picks the highlight or the only match and opens a closed list, Tab picks the same way and moves on, Escape closes and restores without closing a dialog around it); typing highlights the first match; Enter never submits the form from this field. The list is drawn only while open, and the matching, keyboard model and list (`search-select-engine.tsx`) are fetched on the first focus or touch of any field. On a touch screen a list of 7 options or fewer opens without the keyboard (inputMode none). The popup is at least 280px wide, kept in the window and anchored to the field's start side; the chosen option's code is part of the field's description. Controlled (`value` + `onChange(value)`) or a plain form field (`name` + `defaultValue`, a hidden input carries the value). The list floats (position: fixed, flips above when there is no room below), so a table cell or a dialog does not cut it; `limit` (80) options are drawn, the rest are reached by typing. `messages` = `useUiMessages().select`. Use the native `Select` for short fixed lists (status, method, currency). `compact` (a field in an editable table's cell: a 24px arrow instead of 40px, no clear button or code chip) keeps a code's room in the narrowest grid (R48). `SearchSelectField` (client) is the same field for a Server Component's form (a report's GET filter): it takes the props without `messages`/`value`/`onChange` and fetches its own sentences; the choice is sent by the hidden input before JavaScript loads too, and a URL value that is not an option stays in the hidden input. A screen's options come from pure mappers: `accountOptions` (features/accounting/components/account-options.ts: name, number as `hint`, type as `group`, control accounts `disabled` on journal lines), `customerOptions` (features/sales/components/customer-options.ts: code as `hint`, phone as a keyword) and `categoryOptions` (lib/inventory/category-tree.ts: a sub-category under its parents' path as `group`, instead of dashes).
- `QuantityInput { label, value, onChange, messages, unit? | units+unitValue+onUnitChange+unitLabel, hint?, error?, decimals? }`: Arabic-Indic/Persian digits become Latin and U+066B becomes "." as typed; nothing is dropped (`normalizeQuantity`). Read the value with `parseQuantity(text, { decimals?, signed? })` from `@/lib/money/numerals`, which returns `{ ok, value }` or the problem. Ruling R41a: an ASCII or Arabic comma is REFUSED; U+066C is accepted only in strict 3-digit groups (١٬٥٠٠ = 1500, «٢٬٥» refused, the same rule as `parseAmountInput`); "1.5.2", "1e3", a sign (unless `signed`), full-width digits and any other stray character are refused, never reshaped; spaces, NBSP and RLM/LRM around the number are trimmed; `decimals` (0 for pieces, 3 for kg) refuses more places. `quantityMessage(problem, messages, decimals)` gives the field error; `messages` = `useUiMessages().quantity`. Label counts (whole) and printer offsets (signed) use the same rules. Accounting amounts use `parseAmountInput`, which is unchanged. No conversion between units.
- `DateInput { label, value, onChange, messages, hint?, error?, required?, defaultToday?, min?, max?, name?, refuse? }` (C3-2): the value is ISO yyyy-mm-dd ("" while no valid date is entered) and the field always shows day/month/year, whatever the browser locale. Digits only work (an iPhone's numeric keypad has no "/"): `25122026` shows `25/12/2026`, the "/" inserted as the next part starts (`maskDateInput`); "/", "-", ".", spaces, Arabic-Indic/Persian digits and a pasted ISO date are accepted. Problems (unfinished, a day that does not exist such as 31/02, outside `min`..`max`, missing when `required`) are shown on blur or submit, never on the first keystroke, linked by aria-describedby. A calendar button (named "اختر من التقويم — <label>") opens the platform's own picker: an invisible native date input lies over it (a tap opens iOS/Android's picker), the button calls `showPicker()` for keyboard users; the picked day is written back. `name` adds a hidden input with the ISO value. `messages` = `useUiMessages().date` (`@/lib/hooks/useUiMessages`). `DateRange { from, to, onChange, fromLabel, toLabel, invalidMessage, messages, hint?, required?, fromError?, toError?, min?, max? }` refuses an end before the start under the end date.
- `Switch { label, checked, onChange, hint? }` (role=switch), `CellCheckbox { label, checked, onChange }` for a permissions matrix, `HiddenInput { name, value }`, `Form { action }` for server actions.
- `DownloadLink { href, filename?, variant? }` a plain anchor with `download` (never `next/link`, so an export route is not prefetched).
- `Restricted { title }` what a section shows instead of data the member may not see (it never receives the data); `Warnings { warnings, unavailable }` the warnings of an RPC: `null` (a replayed request) says they are not available, `[]` or `undefined` shows nothing.
- `Alert tone="success"` now has its own look (a check mark), distinct from info.

## Tabs and the document header (T003 9b)
- `Tabs { label, items: { id, label, href, count? }[], active }` (`Tabs.tsx`, server-safe): views of one list as links (the view is
  in the URL, e.g. `?tab=incoming`, so the server reads it and it works before JavaScript). The current one has `aria-current="page"`
  and is underlined and bold; on a phone the row scrolls sideways. It is a navigation of links, NOT an ARIA `tablist`: no arrow-key
  handling is expected or wanted (Tab moves between the links).
- `DocumentHeader { eyebrow?, title, status: { tone, label }, meta?, timeline: { key, label, who?, when? }[], timelineLabel, links?, actions? }`
  (`DocumentHeader.tsx`, server-safe): the top of a stock document. The number is the page h1 with a `StatusBadge`; `meta` is a
  `DescriptionList` of facts; `timeline` is an ordered list of the steps so far (created, sent, received, posted, reversed, cancelled)
  with who and when already formatted by the caller; `links` names related documents (a reversal and the original it reverses).
- `ApprovalDialog` gained `approver?: { label, options, value, onChange, error?, emptyMessage? }` (who approves; no option shows
  `emptyMessage` and turns approving off) and `children` (what is being approved, shown before the PIN). `FormDialog` gained
  `submitDisabled?` (default off: unchanged markup).
- `DataTable` column `size?: "s"|"m"|"l"|"xl"|"date"|"qty"` (the floor of the box in that column of an `editable` table: its control's room plus 40px, set on the box, never on the cell — R48; `qty` is a quantity over its unit select) and `gridFrom?: "md"|"lg"|"xl"` (an editable table is a grid from 1024 / 1280 (default) / 1440 px and cards below; pick the width where its floors leave ≥40px spare, `e2e/editable-widths.spec.ts` measures it; gallery: «جدول قابل للتحرير») and
  `mobileOnly?` (a line title shown only in the phone's cards).
- **Behaviour changes of shared components (9b):** `DateInput` (m5-1, below) now returns focus to the calendar button after a pick
  and its hidden native input is uncontrolled; `Field`/inputs/`QuantityInput`/`DateInput` gained `labelHidden`; `DataTable` gained
  `editable`, `size`, `mobileOnly`. All other defaults are unchanged.
- `DateInput` (m5-1): a day from the platform's picker is checked like a typed one (`nativeDatePick` in `@/lib/date/dates`: outside
  min/max it is shown with its error and not given to the parent; a year still being typed, 0002, is unfinished). After a pick, focus
  goes back to the calendar button (the opener) only when the native control had focus and is not being typed into (no showPicker).

## Formatting, one place each
Plural and count sentences: ICU `plural` in the i18n messages (Arabic has zero/one/two/few/many/other). Money: `Amount`
(client-safe, strings only). Numbers and quantities: `fmtNum` / `fmtRate` (`format-lite`), never `decimal.js` in a client bundle.

## Reports and settings (T003 9c)
- `DateFilter { label, name, defaultValue, hint?, error?, min?, max? }` (client): a date of a GET filter form. It starts from the URL's value
  (ISO) and keeps its own state; the visible field is submitted under `name` as typed (day/month/year), so the form works before
  JavaScript loads and the URL keeps the filter. The server reads the text with `filterDate` (`@/lib/inventory/reports`: ISO or
  day/month/year, Arabic-Indic digits too). Gallery: «تصفية تقرير (DateFilter) وطباعته (PrintAction)».
- `DateInput` gained `textName?` (the visible field carries the name; no hidden ISO input; exclusive with `name`) and the m5-3 fix:
  the typed text is shown while it is there (`shown = typed ? typed.text : isoToDisplay(value)`), so a parent that applies `onChange`
  later (a transition, a URL-driven filter) does not bring the old date back meanwhile; a different value from the parent still
  replaces the typed text. Gallery: «تاريخ بأب متأخر». Default behaviour otherwise unchanged.
- `Pair { first, second }`: two values beside a pair of words («فواتير / مدفوعات»), read in the order of the words in both languages. Never join two
  values with a slash inside one `dir="ltr"` run or a numeric cell: in Arabic each then stands under the other's word (a test looks for it).
- `PrintAction { label, paper?: "a4" | "a4-landscape", scope?: "report" | "document", running? }` (client): the one print button. While the
  page is shown it puts `mz-print-report` (scope report, the default: the page itself prints) or `mz-print-doc` (scope document: only the
  page's `PrintDocument` prints, the screen is hidden) on `<html>` and one `@page` rule (`PAPER_CSS[paper]`, A4 landscape by default) with
  «صفحة x من y» in the bottom margin, through `usePrintScope`; removed when the page is hidden or unmounted, so nothing leaks into another
  page's printout. `running` stands before the page number on every sheet: the document's number, and its status when it is not in force. It
  prints inside the tap when nothing is loading, else waits for the logo and the fonts, 3 seconds at most.
- Unified printing (`PrintDocument.tsx`), every printed document and report: `PrintDocument { company, logo, labels, title, number?, numberTerm?,
  data, party?, status?, notice?, children, totals?, words?, notes?, after?, trail?, signatures?, footer?, screen? }` — the letterhead (logo when
  uploaded, legal name, English name, tax no. / CR, address, phone, e-mail) facing the title with its number under it and the status, then two
  facing boxes `{ title, rows }`: `data` (the document's own: the number is added before its rows, the issuing branch and the status after) and
  `party` (whom or what it concerns: `partyRows(role, {name, …}, labels)`; none = one box across the page), the body (a `PrintTable`), the totals with the amount in words (`amountWords`), notes, what follows from the totals (`after`: the
  payments), who did what (`trail`), signature lines (with `signFields`, e.g. name and date, each signature is a box with a line for each) and the footer. A `status` of tone `void` or `draft` is drawn across every sheet. Paper
  only by default (pair it with `NoPrint` around the screen and `PrintAction scope="document"`); `screen` shows it on screen too (the share
  pages in a `PaperFrame`). A body that is a table of lines is a function, `{(close) => <PrintTable close={close} … />}`: the totals and
  signatures then stand in one unbreakable group with the last two lines. `PrintReportHeader { company, logo, labels, title, scope?, scopeTitle?, party? }` heads a
  report on paper: put it LAST in the page's `Stack` (the print styles draw it first) with `scope={await reportScope({ shell, branchIds, from,
  to, … })}` (components/print-scope), which always names the branch. `PrintTable { label, columns {key, header, num?, hidden?, cell}, rows,
  rowKey, numbered?, foot?, close?, rowTestId?, empty? }` repeats its head on every page and never splits a row; `PrintFacts`, `PrintAmount
  { value, words? }` (vouchers), `PrintHeading`, `PrintNote` (a word beside a figure of the boxes). Pages get the identity with `companyLetterhead(companyId, { seller?, branchId? })`
  (src/app/(app)/[companyId]/print-letterhead.ts → `Letterhead`, spread it into the component); `seller` = the document's `seller_snapshot`.
  Money on paper is `moneyOn(en)` / `paperCurrency` (lib/print/money): «1,250 ج.س» and «80.00 $» in Arabic, «1,250 SDG» and «80.00 USD» in
  English; an `Amount` inside a printed report takes the same form from the print styles. A paper that holds a part of a document (a payroll run
  of every branch printed by a member of one) says so beside its total and has no signature lines.
  A page never adds up a total for the paper that the database keeps. Black on white for mono printers; the Nile colour only on the title, the
  letterhead rule and the table head rules. Preview: `/design/print?doc=` (`&lines=60`, `&status=cancelled`, `&logo=wide`, `&long=1`).
- Report screens: `Form action={path}` (a GET form), `FilterBar` of shared inputs with `defaultValue` + `name`, `HiddenInput` for the
  shell's `?branch=`, `DataTable footer` for the server's totals, `Pagination` for `after`, `DownloadLink` for the CSV route,
  `Restricted` for the cost-only report, `EmptyState` / `LoadingState`, `Alert` for the cap («تظهر أول N سطر»).
- Settings: `CellCheckbox` (one per role and permission, accessible name «permission — role»), `Switch`, `Tag` («معدّلة لشركتك»),
  `LiveStatus` (the confirmation), `Restricted` (the roles table for a member who may not read the overrides).

## Point of sale (T004 Task 8, `Pos.tsx`)
- `PosShell { label, bar, main, side }` the till: a status bar on top, the cart (main) and the totals and actions (side); one column on a phone.
- `ConnectionBar { tone: "online"|"offline"|"syncing"|"problem", title, children, action? }` the always-visible connection line
  («متصل» / «بدون اتصال — N فاتورة في الانتظار»), a polite live region.
- `TotalDisplay { label, value, sub?, testId? }` the amount due, large and tabular (an `<output>`).
- `PosShell` also takes `bottom` (the phone bar), `sideId` and `sideLabel` (the cart's landmark).
- `PosCatalog.tsx`: `PosTools` (sticky search + chips), `PosChips` (toggle chips), `PosProductGrid` (memoised product cards, roving tabindex,
  arrow keys aware of RTL, `handle.focusFirst()`).
- `PosCart.tsx`: `PosCartHead`, `PosCartLines` (stepper, typed price, delete), `PosUndo` (timed, pauses on hover/focus), `PosMobileBar`.
- `PosPanel` a block of the side panel. Styles: `.mz-pos*` at the end of `src/styles/app.css`.
- `TextInput` (and `Field`) now pass `ref` to the input (the scan box keeps the focus through it). Default behaviour unchanged.

## Dialog tones and the file drop zone
- `Dialog`, `FormDialog` and `ConfirmDialog` take `tone` (`confirm` | `warning` | `danger` | `success` | `info`) and `description` (one line under the title, linked by aria-describedby). The tone colours the sheet's top edge and puts an icon tile beside the title: confirm = teal question mark, warning = amber triangle (`--gold` / `--sand` / `--gold-ink`), danger = red stop sign (`--danger` / `--danger-tint`), success = teal check, info = teal "i". The colour is never alone (icon and title carry the meaning) and the icon is decorative. `ConfirmDialog` defaults to `confirm`; `danger` also makes the confirm button destructive. Use `warning` when the act can be undone but has a consequence (closing a period), `danger` when it cannot (deleting, reversing). The role stays `dialog`. The sheet fades in over 180ms (no transform: it made taps land on the wrong control in a zoomed phone viewport) and the icon pops in; both are off with reduced motion.
- `FileInput` is a drop zone: `{ label, buttonLabel, statusText, loadingHint, messages, accept?, acceptHint?, disabled?, statusTestId?, onFile }`. A file can be dragged onto the zone or chosen (the whole zone is a label of the input). A dropped file is checked against `accept` with `acceptsFile(file, accept)` (extensions, `image/*`, exact types); another type or several files are refused with a message under the zone and `onFile` is not called. While a file is over it the zone turns solid teal and says `messages.release`. `messages` = `useUiMessages().file`; `acceptHint` says what is accepted.

## Not found (`NotFound.tsx`, `NotFoundActions.tsx`)

- `NotFound { messages, logo?, inset? }` the 404 screen, a server component: the code, a plain sentence, then `NotFoundActions` (client:
  the address asked for, left-to-right, a primary home link (plain `<a>`, no next/link) to the current company or `/`, and a ghost back button that goes home
  when there is no history). `messages` = the i18n `ui.notFound` texts, read on the server. Only the actions reach the browser, so
  the not-found boundary every company page carries stays inside the bundle-size budget. `inset` draws it inside the company shell.
  Wired once in `src/components/NotFoundView.tsx`, used by `src/app/not-found.tsx` (unknown addresses, metadata title) and
  `src/app/(app)/[companyId]/not-found.tsx` (`notFound()` in a company page).

## The invitation (T010, `Invitation.tsx`, `ProgressList.tsx`)
- `Arrival`: the answer to a press, where it was pressed: it takes the focus and comes into view when it appears (T010).
- `InvitationSheet { title, by?, facts: { label, value, locked? }[] }` the head of the invitation page: the page's h1, who sent it, its terms on ruled lines; `locked` draws a lock and says why the
  value cannot be changed here. `InvitationEnd { icon, title, about?, next?, action? }` a link that is over: what happened, whose it was, what to do now.
- `CodeField { label, hint?, error?, name }` a code from an e-mail (one field, `one-time-code`, wide figures, left to right). `AccountForPassword { email }` the hidden user name beside a password
  field, for password managers.
- `ProgressList { label, rows: { id, name, about?, state, note?, actions?, asking? }[] }` people on their way somewhere: one line each with a `StatusBadge` and a note, stacked on a phone. While a row
  asks its question (`asking`) its actions take the full width.
