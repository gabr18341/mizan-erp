# Exports (T007 Task 13): what each list and report can download

**The decision (E): an Excel-friendly CSV, not `.xlsx`.** The file is made on the server, in a route handler, under the member's own
session, by one builder: `src/lib/export/csv.ts`. No spreadsheet library, no client-side file building (the two older buttons that still
build in the browser use the same builder).

## The file

| Rule | How |
|---|---|
| Arabic opens correctly in Excel | UTF-8 with a BOM, CRLF lines, comma separator, RFC 4180 quoting |
| A typed cell is never a formula | a text starting with `=` `+` `-` `@` tab or CR is written with a leading `'`, in one place (`csvText`) |
| Amounts add up | a number is written plain: no thousands separator, a dot decimal point, no currency sign, no exponent; negative stays a number |
| Digits that are text keep their zeros | a phone, an item code, a tax number are `{ text }` cells, written `="0912345678"` (only digits, spaces, `+`, `-`) |
| Dates | ISO `yyyy-mm-dd` |
| Headers | in the language of the page |
| File name | ASCII: `<name>-<yyyy-mm-dd>.csv`, `Cache-Control: private, no-store`, `attachment` |
| Too many rows | the repository never pages past 10,000 rows (`row_cap`); an export that hits a cap ends with one explanatory line saying to narrow the filter. Never a silently cut file |

## The rule every export follows

An export never holds more than the screen it comes from shows the same member: it reads through **the same repository or service call as
the page**, with the same permission and the same branch scope (`?branch=`), and drops the columns the page drops. Never a national ID,
bank data or another company's rows. Cost columns only with `inventory.cost.view`; payroll only with `hr.payroll.view`.

## Inventory

| Screen | Export today | Permission | Gated columns | Gap |
|---|---|---|---|---|
| Inventory reports (10: balances, valuation, item card, low stock, expiry, negative stock, in transit, slow moving, count differences, write-offs) | `GET /api/inventory/reports/<report>?format=csv` | `inventory` + the report RPC | cost and value columns: `inventory.cost.view` AND returned by the RPC | none. The item card ends with its changes of cost, under their own headings (T013 PR 5b) |
| Items list | `GET /api/inventory/items/export?category=&kind=&status=&branch=` | `inventory` (a till user has it) | average and last cost: `inventory.cost.view`; the stock follows the shell's branch; up to 20,000 items | none (added by T15) |
| Stock slips («الأذون المخزنية», T011) | `GET /api/inventory/slips/export?source=&number=&direction=&warehouse=&item=&user=&from=&to=&branch=` | `inventory` | value: only when the RPC says the caller holds `inventory.cost.view`; up to 5,000 slips, read 500 at a time (200 shifts when the source is the till); a document without a number is named by its day | none |
| Sales not delivered («مبيعات لم تُسلَّم», T012) | `GET /api/inventory/deliveries/export?warehouse=&customer=&item=&days=&branch=` | `inventory.delivery.post`, or a right that reads the branch's sales invoices | none: quantities only; up to 5,000 lines, read 500 at a time | none |
| Item page, stock table | none | | | later — owner decision |
| Categories, units, warehouses, price lists | none | | | later — owner decision |
| Transfers, receipt and issue vouchers, write-offs, counts, opening (lists and documents) | none (print only) | | | later — owner decision |

## Sales

| Screen | Export today | Permission | Gated columns | Gap |
|---|---|---|---|---|
| Sales reports: by day, branch, cashier, item, category, customer, payment method | `GET /api/sales/export/summary?group=…` | `sales.post` or `reports` | none | none (added by T14) |
| Sales reports: item profitability | `GET /api/sales/export/summary?group=profit` | `reports` AND `inventory.cost.view` | cost, margin; late cost, only when an item has some (T013 PR 5c) | none (added by T14) |
| Debts (receivables aging) | `GET /api/sales/export/ar-aging` | `sales.customers.view` | none | none (added by T14) |
| Customer statement | `GET /api/sales/export/statement?customer=…&from=&to=` | `sales.customers.view` | none | none (added by T14) |
| Customers list | `GET /api/sales/export/customers?q=&status=&branch=` | `sales.customers.view` or `.manage` | balance: `sales.customers.view`; never the national ID | none (added by T15) |
| Invoices, returns, receipts, quotes, POS review, POS shifts (lists) | none | | | later — owner decision |

## Purchases

| Screen | Export today | Permission | Gated columns | Gap |
|---|---|---|---|---|
| Purchase reports: by day, supplier, item, and the aging tab | a button on the page, built in the browser by the shared builder (the rows as shown) | purchases right + `inventory.cost.view` (aging: `purchases.payment.post` or `suppliers.manage`) | every figure is cost | none (kept) |
| Payables («علينا للموردين») | `GET /api/purchases/export/ap-aging` | `purchases.payment.post` or `suppliers.manage`, and `inventory.cost.view` | everything is cost | none (added by T14) |
| Supplier statement | `GET /api/purchases/export/supplier-statement?supplier=…&from=&to=` | a purchases right + `inventory.cost.view` | everything is cost | none (added by T14) |
| Suppliers list | `GET /api/purchases/export/suppliers?q=&status=` | a purchases right (no cost view needed, as the page) | never bank data | none (added by T15) |
| Cost of a shipment («تكلفة الشحنة», T013 PR 5b) | `GET /api/purchases/export/import-costs?invoice=` | `purchases.invoice.post` or `purchases.order.create`, and `inventory.cost.view`, in the invoice's branch | everything is cost; a column a kind, the foot as rows, and a last line that says the file is internal | none |
| Import expenses (the tab «الاستيراد», T013 PR 5b) | `GET /api/purchases/export/import-expenses?from=&to=&state=&by=&branch=` | `inventory.cost.view`, and `purchases.invoice.post` or `accounting.period.close` | everything is cost; read 200 at a time up to 5,000 expenses, then it says so; the last line of its own says that the file is internal | none |
| Orders, invoices, returns, payments (lists) | none | | | later — owner decision |

## Accounting

| Screen | Export today | Permission | Gap |
|---|---|---|---|
| Trial balance, income statement, balance sheet, general ledger, cash movement, tax, FX, inter-branch | `GET /api/accounting/reports/<kind>?format=csv` | the report RPC (`reports.profit.view`) | none. The ledger follows every page up to its cap and says so |
| Journals, accounts, vouchers, periods, taxes, mappings | none | | later — owner decision |

## HR

| Screen | Export today | Permission | Gated columns | Gap |
|---|---|---|---|---|
| HR reports: payroll summary, advances, attendance, leave balances | a button on the page, built in the browser by the shared builder (the rows as shown) | payroll: `hr.payroll.view`; advances: `hr.view`, `hr.advances` or `hr.payroll.view`; the rest: the page | the social-insurance number only when the RPC sends it (`hr.employees.manage`) | none (kept) |
| Employees, payroll runs, advances lists | none | | | later — owner decision (payroll and national IDs: never without an explicit rule) |

## Settings

Members, branches, audit log, subscription: no export; later — owner decision.
