# Shared UI components

Every screen is composed from these components. Feature and page files (`src/features/**`, `src/app/**`) may not use raw
`<button> <input> <select> <textarea> <table> <dialog> <form> <label> <fieldset>`, nor `className` / `style`: that is enforced
by ESLint (`no-restricted-syntax`, `eslint.config.mjs`) and fails CI. Variants come from props. Texts always come from i18n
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

```tsx
<Stack gap="lg"><PageHeader title="…" /><Card><Row><Button variant="primary">…</Button></Row></Card></Stack>
```

## Text (`text.tsx`)
- `PageHeader { eyebrow?, title, intro?, actions?, noPrint? }` the only place for the page h1.
- `Heading { level?: "page"|"feature", id? }`, `Text { variant?: "body"|"meta"|"code"|"num"|"label", as?, testId? }`, `SrOnly`.
- `Tag` (small label next to a name), `Link { href, tap?, onClick? }` (text link; for a button-looking link use `Button href`).

## Messages (`Alert.tsx`)
- `Alert { tone?: "info"|"success"|"warning"|"error", action? }` one component for every message. Errors are announced (`role="alert"`).
- `ErrorAlert { error }` the form-level error line: renders nothing when `error` is empty. Field-level errors are the `error` prop of the inputs.
- Server error code to text: `useActionForm()` (`.error` for the form, `.fields` per field) and `useErrorMessages()`; never write error sentences in a component.

```tsx
const form = useActionForm(saveAction);
<ErrorAlert error={form.error} /> <TextInput label={t("name")} error={form.fields.name} … />
```

## Inputs (`inputs.tsx`, built on `Field`)
`TextInput`, `NumberInput { integer? }` (ltr + keypad), `CodeInput` (ltr), `Select { options? | children }`, `Textarea`,
`Checkbox { label, error? }`, `RadioGroup { legend, name, value, options, onChange, errors? }`, `Fieldset { disabled?, gap? }`,
`CellInput { label, invalid? }` (an input inside a table cell: the accessible name is required).
All take `label`, `hint?`, `error?` plus the normal input attributes. `FileInput` (client): `{ label, buttonLabel, statusText, loadingHint, accept?, disabled?, onFile }`
localized, disabled until hydrated with the hint shown. `Form { onSubmit, gap? }` (noValidate, stacked).
`Button` (existing; same props and look) gained `pending` and `pendingLabel`: disabled, `aria-busy`, no double submit.

## Data (`DataTable.tsx`, `List.tsx`, `Tree.tsx`, `Pagination.tsx`, `states.tsx`)
- `DataTable<T> { columns, rows, rowKey, rowState?, rowAttrs?, cards? = true, dense?, label? }`. Columns are declared once:
  `{ key, header, kind?: "text"|"name"|"num"|"actions", mobileLabel?, rowHeader?, hidden?, cell, cellTestId?, cellTone? }`.
  On a phone each row is a card (`data-label` from the header). `hidden: true` (use it for permission-based columns such as cost)
  removes the column completely: its header and cells are never rendered, so the data cannot reach the page.
- `List { variant?: "plain"|"results"|"chips" }` + `ListItem`, `DescriptionList { items: {term,value}[] }`, `Chip { removeLabel, onRemove, note? }`.
- `Tree { rows: {id, depth, label, after?, inactive?, actions?}[] }`, `Pagination { firstHref, nextHref, firstLabel, nextLabel }`,
  `EmptyState { action? }`, `LoadingState`, `StatusBadge`, `Amount` (existing).

```tsx
<DataTable rows={items} rowKey={(r) => r.id} columns={[
  { key: "name", header: t("name"), kind: "name", cell: (r) => r.name },
  { key: "cost", header: t("cost"), kind: "num", hidden: !canSeeCost, cell: (r) => <Amount … /> },
]} />
```

## Dialogs (`Dialog.tsx` existing, `dialogs.tsx`, `ApprovalDialog.tsx`; all client)
- `FormDialog { open, title, onClose, onSubmit, pending?, error?, submitLabel, cancelLabel, wide? }` fields as children, Save/Cancel built in.
- `ConfirmDialog { open, title, onClose, onConfirm, confirmLabel, cancelLabel, backLabel?, pending?, confirmDisabled?, notices? }` ask before something irreversible; state what will happen and how many as the children.
- `ApprovalDialog { open, title, description?, pinLabel, submitLabel, cancelLabel, onApprove(pin), onClose, pending?, error?, fieldError? }` manager PIN (password field, numeric keypad, cleared after use). For the 9b discount/void approvals.
- Printing: `LabelSheet` (client; barcode labels laid out in millimetres from `src/lib/inventory/label-layout`), lazy-load it with `next/dynamic`.

## Tabs
Not built: nothing in T003 needs it. Add it here, with tests and a README entry, when a screen does.

## Formatting, one place each
Plural and count sentences: ICU `plural` in the i18n messages (Arabic has zero/one/two/few/many/other). Money: `Amount`
(client-safe, strings only). Numbers and quantities: `fmtNum` / `fmtRate` (`format-lite`), never `decimal.js` in a client bundle.
