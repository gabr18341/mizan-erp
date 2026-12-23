import type {
  AccountRow, CashAccountRow, FiscalYearRow, InterbranchReport, JournalDetail, RateInfo, StatementReport, StatementRow, VoucherRow,
} from "@/types/accounting";
import { sampleShell } from "./sample";

// Fabricated sample data for the accounting design previews only. Never read from or written to the database.
// The chart is the owner-approved template (supermarket), as onboarding copies it.

type Raw = [string, string | null, string, string, string, string, boolean, string, string | null];
const RAW: Raw[] = [
  ["a0000000-0000-4000-8000-000000000000", null, "1", "الأصول", "Assets", "asset", true, "debit", null],
  ["a0000000-0000-4000-8000-000000000001", "a0000000-0000-4000-8000-000000000000", "11", "الأصول المتداولة", "Current Assets", "asset", true, "debit", null],
  ["a0000000-0000-4000-8000-000000000002", "a0000000-0000-4000-8000-000000000001", "111", "النقدية بالخزينة", "Cash on Hand", "asset", true, "debit", null],
  ["a0000000-0000-4000-8000-000000000003", "a0000000-0000-4000-8000-000000000002", "1111", "الخزينة الرئيسية", "Main Cash Box", "asset", false, "debit", "cash"],
  ["a0000000-0000-4000-8000-000000000004", "a0000000-0000-4000-8000-000000000002", "1112", "العهد النقدية", "Petty Cash", "asset", false, "debit", null],
  ["a0000000-0000-4000-8000-000000000005", "a0000000-0000-4000-8000-000000000001", "112", "البنوك والمحافظ الإلكترونية", "Banks & E-Wallets", "asset", true, "debit", null],
  ["a0000000-0000-4000-8000-000000000006", "a0000000-0000-4000-8000-000000000005", "1121", "الحساب البنكي الرئيسي", "Main Bank Account", "asset", false, "debit", "bank_default"],
  ["a0000000-0000-4000-8000-000000000007", "a0000000-0000-4000-8000-000000000005", "1122", "المحافظ وتطبيقات الدفع", "Mobile Wallets & Payment Apps", "asset", false, "debit", null],
  ["a0000000-0000-4000-8000-000000000008", "a0000000-0000-4000-8000-000000000001", "113", "العملاء والمدينون", "Accounts Receivable", "asset", true, "debit", null],
  ["a0000000-0000-4000-8000-000000000009", "a0000000-0000-4000-8000-000000000008", "1131", "العملاء", "Customers", "asset", false, "debit", "ar"],
  ["a0000000-0000-4000-8000-00000000000a", "a0000000-0000-4000-8000-000000000008", "1132", "أوراق القبض (شيكات)", "Notes Receivable", "asset", false, "debit", null],
  ["a0000000-0000-4000-8000-00000000000b", "a0000000-0000-4000-8000-000000000001", "114", "المخزون", "Inventory", "asset", true, "debit", null],
  ["a0000000-0000-4000-8000-00000000000c", "a0000000-0000-4000-8000-00000000000b", "1141", "المستودع الرئيسي", "Main Warehouse", "asset", false, "debit", "inventory"],
  ["a0000000-0000-4000-8000-00000000000d", "a0000000-0000-4000-8000-00000000000b", "1142", "بضاعة في الطريق", "Goods in Transit", "asset", false, "debit", "goods_in_transit"],
  ["a0000000-0000-4000-8000-00000000000e", "a0000000-0000-4000-8000-000000000001", "115", "أرصدة مدينة أخرى", "Other Debit Balances", "asset", true, "debit", null],
  ["a0000000-0000-4000-8000-00000000000f", "a0000000-0000-4000-8000-00000000000e", "1151", "سلف الموظفين", "Employee Advances", "asset", false, "debit", "employee_advances"],
  ["a0000000-0000-4000-8000-000000000010", "a0000000-0000-4000-8000-00000000000e", "1152", "مصروفات مدفوعة مقدماً", "Prepaid Expenses", "asset", false, "debit", null],
  ["a0000000-0000-4000-8000-000000000011", "a0000000-0000-4000-8000-00000000000e", "1153", "دفعات مقدمة للموردين", "Advances to Suppliers", "asset", false, "debit", null],
  ["a0000000-0000-4000-8000-000000000012", "a0000000-0000-4000-8000-00000000000e", "1154", "ضريبة القيمة المضافة – مدخلات", "VAT Input", "asset", false, "debit", "tax_input"],
  ["a0000000-0000-4000-8000-0000000000ff", "a0000000-0000-4000-8000-00000000000e", "1155", "جاري الفروع", "Inter-branch Current Account", "asset", false, "debit", "interbranch"],
  ["a0000000-0000-4000-8000-000000000013", "a0000000-0000-4000-8000-000000000000", "12", "الأصول الثابتة", "Fixed Assets", "asset", true, "debit", null],
  ["a0000000-0000-4000-8000-000000000014", "a0000000-0000-4000-8000-000000000013", "121", "الأصول الثابتة بالتكلفة", "Fixed Assets at Cost", "asset", true, "debit", null],
  ["a0000000-0000-4000-8000-000000000015", "a0000000-0000-4000-8000-000000000014", "1211", "الأراضي", "Land", "asset", false, "debit", null],
  ["a0000000-0000-4000-8000-000000000016", "a0000000-0000-4000-8000-000000000014", "1212", "المباني", "Buildings", "asset", false, "debit", null],
  ["a0000000-0000-4000-8000-000000000017", "a0000000-0000-4000-8000-000000000014", "1213", "الأثاث والمفروشات", "Furniture & Fixtures", "asset", false, "debit", null],
  ["a0000000-0000-4000-8000-000000000018", "a0000000-0000-4000-8000-000000000014", "1214", "أجهزة الحاسب والمعدات المكتبية", "Computers & Office Equipment", "asset", false, "debit", null],
  ["a0000000-0000-4000-8000-000000000019", "a0000000-0000-4000-8000-000000000014", "1215", "السيارات ووسائل النقل", "Vehicles", "asset", false, "debit", null],
  ["a0000000-0000-4000-8000-00000000001a", "a0000000-0000-4000-8000-000000000014", "1216", "الآلات والمعدات", "Machinery & Equipment", "asset", false, "debit", null],
  ["a0000000-0000-4000-8000-00000000001b", "a0000000-0000-4000-8000-000000000013", "122", "مجمع الإهلاك", "Accumulated Depreciation", "asset", true, "credit", null],
  ["a0000000-0000-4000-8000-00000000001c", "a0000000-0000-4000-8000-00000000001b", "1221", "مجمع إهلاك المباني", "Acc. Dep. \u2013 Buildings", "asset", false, "credit", null],
  ["a0000000-0000-4000-8000-00000000001d", "a0000000-0000-4000-8000-00000000001b", "1222", "مجمع إهلاك الأثاث", "Acc. Dep. \u2013 Furniture", "asset", false, "credit", null],
  ["a0000000-0000-4000-8000-00000000001e", "a0000000-0000-4000-8000-00000000001b", "1223", "مجمع إهلاك أجهزة الحاسب", "Acc. Dep. \u2013 Computers", "asset", false, "credit", null],
  ["a0000000-0000-4000-8000-00000000001f", "a0000000-0000-4000-8000-00000000001b", "1224", "مجمع إهلاك السيارات", "Acc. Dep. \u2013 Vehicles", "asset", false, "credit", null],
  ["a0000000-0000-4000-8000-000000000020", "a0000000-0000-4000-8000-00000000001b", "1225", "مجمع إهلاك الآلات", "Acc. Dep. \u2013 Machinery", "asset", false, "credit", null],
  ["a0000000-0000-4000-8000-000000000021", null, "2", "الخصوم", "Liabilities", "liability", true, "credit", null],
  ["a0000000-0000-4000-8000-000000000022", "a0000000-0000-4000-8000-000000000021", "21", "الخصوم المتداولة", "Current Liabilities", "liability", true, "credit", null],
  ["a0000000-0000-4000-8000-000000000023", "a0000000-0000-4000-8000-000000000022", "211", "الموردون والدائنون", "Accounts Payable", "liability", true, "credit", null],
  ["a0000000-0000-4000-8000-000000000024", "a0000000-0000-4000-8000-000000000023", "2111", "الموردون", "Suppliers", "liability", false, "credit", "ap"],
  ["a0000000-0000-4000-8000-000000000025", "a0000000-0000-4000-8000-000000000023", "2112", "أوراق الدفع", "Notes Payable", "liability", false, "credit", null],
  ["a0000000-0000-4000-8000-000000000026", "a0000000-0000-4000-8000-000000000022", "212", "أرصدة دائنة أخرى", "Other Credit Balances", "liability", true, "credit", null],
  ["a0000000-0000-4000-8000-000000000027", "a0000000-0000-4000-8000-000000000026", "2121", "رواتب مستحقة", "Accrued Salaries", "liability", false, "credit", "salaries_payable"],
  ["a0000000-0000-4000-8000-000000000028", "a0000000-0000-4000-8000-000000000026", "2122", "مصروفات مستحقة", "Accrued Expenses", "liability", false, "credit", null],
  ["a0000000-0000-4000-8000-000000000029", "a0000000-0000-4000-8000-000000000026", "2123", "دفعات مقدمة من العملاء", "Customer Advances", "liability", false, "credit", null],
  ["a0000000-0000-4000-8000-00000000002a", "a0000000-0000-4000-8000-000000000026", "2124", "تأمينات مستلمة", "Deposits Received", "liability", false, "credit", null],
  ["a0000000-0000-4000-8000-00000000002b", "a0000000-0000-4000-8000-000000000026", "2125", "تأمينات اجتماعية مستحقة", "Social Insurance Payable", "liability", false, "credit", null],
  ["a0000000-0000-4000-8000-00000000002c", "a0000000-0000-4000-8000-000000000022", "213", "الضرائب المستحقة", "Taxes Payable", "liability", true, "credit", null],
  ["a0000000-0000-4000-8000-00000000002d", "a0000000-0000-4000-8000-00000000002c", "2131", "ضريبة القيمة المضافة – مخرجات", "VAT Output", "liability", false, "credit", "tax_output"],
  ["a0000000-0000-4000-8000-00000000002e", "a0000000-0000-4000-8000-00000000002c", "2132", "ضريبة أرباح الأعمال المستحقة", "Business Profit Tax Payable", "liability", false, "credit", null],
  ["a0000000-0000-4000-8000-00000000002f", "a0000000-0000-4000-8000-00000000002c", "2133", "ضريبة الدخل المستقطعة من الرواتب", "Payroll Tax Withheld", "liability", false, "credit", null],
  ["a0000000-0000-4000-8000-000000000030", "a0000000-0000-4000-8000-00000000002c", "2134", "زكاة مستحقة", "Zakat Payable", "liability", false, "credit", null],
  ["a0000000-0000-4000-8000-000000000031", "a0000000-0000-4000-8000-000000000021", "22", "الخصوم طويلة الأجل", "Long-term Liabilities", "liability", true, "credit", null],
  ["a0000000-0000-4000-8000-000000000032", "a0000000-0000-4000-8000-000000000031", "221", "القروض والتمويل", "Loans & Financing", "liability", true, "credit", null],
  ["a0000000-0000-4000-8000-000000000033", "a0000000-0000-4000-8000-000000000032", "2211", "قروض بنكية طويلة الأجل", "Long-term Bank Loans", "liability", false, "credit", null],
  ["a0000000-0000-4000-8000-000000000034", "a0000000-0000-4000-8000-000000000031", "222", "المخصصات", "Provisions", "liability", true, "credit", null],
  ["a0000000-0000-4000-8000-000000000035", "a0000000-0000-4000-8000-000000000034", "2221", "مخصص مكافأة نهاية الخدمة", "End-of-Service Provision", "liability", false, "credit", null],
  ["a0000000-0000-4000-8000-000000000036", null, "3", "حقوق الملكية", "Equity", "equity", true, "credit", null],
  ["a0000000-0000-4000-8000-000000000037", "a0000000-0000-4000-8000-000000000036", "31", "رأس المال", "Capital", "equity", true, "credit", null],
  ["a0000000-0000-4000-8000-000000000038", "a0000000-0000-4000-8000-000000000037", "311", "رأس المال المدفوع", "Paid-up Capital", "equity", true, "credit", null],
  ["a0000000-0000-4000-8000-000000000039", "a0000000-0000-4000-8000-000000000038", "3111", "رأس المال", "Capital", "equity", false, "credit", null],
  ["a0000000-0000-4000-8000-00000000003a", "a0000000-0000-4000-8000-000000000036", "32", "الاحتياطيات والأرباح", "Reserves & Earnings", "equity", true, "credit", null],
  ["a0000000-0000-4000-8000-00000000003b", "a0000000-0000-4000-8000-00000000003a", "321", "الأرباح والاحتياطيات", "Earnings & Reserves", "equity", true, "credit", null],
  ["a0000000-0000-4000-8000-00000000003c", "a0000000-0000-4000-8000-00000000003b", "3211", "الاحتياطي القانوني", "Legal Reserve", "equity", false, "credit", null],
  ["a0000000-0000-4000-8000-00000000003d", "a0000000-0000-4000-8000-00000000003b", "3212", "الأرباح المحتجزة (المرحلة)", "Retained Earnings", "equity", false, "credit", "retained_earnings"],
  ["a0000000-0000-4000-8000-00000000003e", "a0000000-0000-4000-8000-00000000003b", "3213", "أرباح وخسائر العام الجاري", "Current Year Profit/Loss", "equity", false, "credit", "current_year_earnings"],
  ["a0000000-0000-4000-8000-00000000003f", "a0000000-0000-4000-8000-00000000003b", "3214", "الأرصدة الافتتاحية", "Opening Balances", "equity", false, "credit", "opening_balance"],
  ["a0000000-0000-4000-8000-000000000040", "a0000000-0000-4000-8000-000000000036", "33", "جاري الشركاء", "Partners' Current Accounts", "equity", true, "debit", null],
  ["a0000000-0000-4000-8000-000000000041", "a0000000-0000-4000-8000-000000000040", "331", "المسحوبات", "Drawings", "equity", true, "debit", null],
  ["a0000000-0000-4000-8000-000000000042", "a0000000-0000-4000-8000-000000000041", "3311", "مسحوبات الشركاء", "Partners' Drawings", "equity", false, "debit", null],
  ["a0000000-0000-4000-8000-000000000043", null, "4", "الإيرادات", "Revenue", "revenue", true, "credit", null],
  ["a0000000-0000-4000-8000-000000000044", "a0000000-0000-4000-8000-000000000043", "41", "إيرادات النشاط", "Operating Revenue", "revenue", true, "credit", null],
  ["a0000000-0000-4000-8000-000000000045", "a0000000-0000-4000-8000-000000000044", "411", "المبيعات", "Sales", "revenue", true, "credit", null],
  ["a0000000-0000-4000-8000-000000000046", "a0000000-0000-4000-8000-000000000045", "4111", "مبيعات البضائع", "Sales of Goods", "revenue", false, "credit", "sales"],
  ["a0000000-0000-4000-8000-000000000047", "a0000000-0000-4000-8000-000000000045", "4112", "إيرادات الخدمات", "Service Revenue", "revenue", false, "credit", null],
  ["a0000000-0000-4000-8000-000000000048", "a0000000-0000-4000-8000-000000000044", "412", "مردودات وخصومات المبيعات", "Sales Returns & Discounts", "revenue", true, "debit", null],
  ["a0000000-0000-4000-8000-000000000049", "a0000000-0000-4000-8000-000000000048", "4121", "مردودات المبيعات", "Sales Returns", "revenue", false, "debit", "sales_returns"],
  ["a0000000-0000-4000-8000-00000000004a", "a0000000-0000-4000-8000-000000000048", "4122", "الخصم المسموح به", "Discounts Allowed", "revenue", false, "debit", "sales_discount"],
  ["a0000000-0000-4000-8000-00000000004b", "a0000000-0000-4000-8000-000000000043", "42", "إيرادات أخرى", "Other Revenue", "revenue", true, "credit", null],
  ["a0000000-0000-4000-8000-00000000004c", "a0000000-0000-4000-8000-00000000004b", "421", "إيرادات متنوعة", "Miscellaneous Revenue", "revenue", true, "credit", null],
  ["a0000000-0000-4000-8000-00000000004d", "a0000000-0000-4000-8000-00000000004c", "4211", "أرباح فروق العملة", "Foreign Exchange Gains", "revenue", false, "credit", "fx_gain"],
  ["a0000000-0000-4000-8000-00000000004e", "a0000000-0000-4000-8000-00000000004c", "4212", "أرباح بيع أصول ثابتة", "Gain on Sale of Assets", "revenue", false, "credit", null],
  ["a0000000-0000-4000-8000-00000000004f", "a0000000-0000-4000-8000-00000000004c", "4213", "إيرادات أخرى متنوعة", "Other Income", "revenue", false, "credit", null],
  ["a0000000-0000-4000-8000-000000000050", "a0000000-0000-4000-8000-00000000004c", "4214", "خصم مكتسب", "Discounts Received", "revenue", false, "credit", null],
  ["a0000000-0000-4000-8000-000000000051", null, "5", "المصروفات", "Expenses", "expense", true, "debit", null],
  ["a0000000-0000-4000-8000-000000000052", "a0000000-0000-4000-8000-000000000051", "51", "تكلفة المبيعات", "Cost of Sales", "expense", true, "debit", null],
  ["a0000000-0000-4000-8000-000000000053", "a0000000-0000-4000-8000-000000000052", "511", "تكلفة البضاعة", "Cost of Goods", "expense", true, "debit", null],
  ["a0000000-0000-4000-8000-000000000054", "a0000000-0000-4000-8000-000000000053", "5111", "تكلفة البضاعة المباعة", "Cost of Goods Sold", "expense", false, "debit", "cogs"],
  ["a0000000-0000-4000-8000-000000000055", "a0000000-0000-4000-8000-000000000053", "5112", "مصاريف شحن المشتريات", "Freight-in", "expense", false, "debit", null],
  ["a0000000-0000-4000-8000-000000000056", "a0000000-0000-4000-8000-000000000053", "5113", "تسويات المخزون (عجز وتلف)", "Inventory Adjustments", "expense", false, "debit", "inventory_loss"],
  ["a0000000-0000-4000-8000-000000000057", "a0000000-0000-4000-8000-000000000053", "5114", "تسويات جرد المخزون", "Stock Count Adjustments", "expense", false, "debit", "inventory_adjust"],
  ["a0000000-0000-4000-8000-000000000058", "a0000000-0000-4000-8000-000000000051", "52", "المصروفات العمومية والإدارية", "General & Administrative Expenses", "expense", true, "debit", null],
  ["a0000000-0000-4000-8000-000000000059", "a0000000-0000-4000-8000-000000000058", "521", "الرواتب والأجور", "Salaries & Wages", "expense", true, "debit", null],
  ["a0000000-0000-4000-8000-00000000005a", "a0000000-0000-4000-8000-000000000059", "5211", "الرواتب والأجور", "Salaries & Wages", "expense", false, "debit", "salaries_expense"],
  ["a0000000-0000-4000-8000-00000000005b", "a0000000-0000-4000-8000-000000000059", "5212", "البدلات والحوافز", "Allowances & Bonuses", "expense", false, "debit", null],
  ["a0000000-0000-4000-8000-00000000005c", "a0000000-0000-4000-8000-000000000059", "5213", "التأمينات الاجتماعية", "Social Insurance", "expense", false, "debit", null],
  ["a0000000-0000-4000-8000-000000000079", "a0000000-0000-4000-8000-000000000059", "5214", "أجور نقدية", "Cash Wages", "expense", false, "debit", null],
  ["a0000000-0000-4000-8000-00000000005d", "a0000000-0000-4000-8000-000000000058", "522", "مصروفات التشغيل", "Operating Expenses", "expense", true, "debit", null],
  ["a0000000-0000-4000-8000-00000000005e", "a0000000-0000-4000-8000-00000000005d", "5221", "الإيجارات", "Rent", "expense", false, "debit", null],
  ["a0000000-0000-4000-8000-00000000005f", "a0000000-0000-4000-8000-00000000005d", "5222", "الكهرباء والمياه", "Electricity & Water", "expense", false, "debit", null],
  ["a0000000-0000-4000-8000-000000000060", "a0000000-0000-4000-8000-00000000005d", "5223", "الاتصالات والإنترنت", "Telecom & Internet", "expense", false, "debit", null],
  ["a0000000-0000-4000-8000-000000000061", "a0000000-0000-4000-8000-00000000005d", "5224", "الوقود والمولدات", "Fuel & Generators", "expense", false, "debit", null],
  ["a0000000-0000-4000-8000-000000000062", "a0000000-0000-4000-8000-00000000005d", "5225", "الصيانة والإصلاح", "Repairs & Maintenance", "expense", false, "debit", null],
  ["a0000000-0000-4000-8000-000000000063", "a0000000-0000-4000-8000-00000000005d", "5226", "القرطاسية والمطبوعات", "Stationery & Printing", "expense", false, "debit", null],
  ["a0000000-0000-4000-8000-000000000064", "a0000000-0000-4000-8000-00000000005d", "5227", "الرسوم الحكومية والتراخيص", "Government Fees & Licenses", "expense", false, "debit", null],
  ["a0000000-0000-4000-8000-000000000065", "a0000000-0000-4000-8000-00000000005d", "5228", "العمولات والمصاريف البنكية", "Bank Charges", "expense", false, "debit", null],
  ["a0000000-0000-4000-8000-000000000066", "a0000000-0000-4000-8000-00000000005d", "5229", "الضيافة والنظافة", "Hospitality & Cleaning", "expense", false, "debit", null],
  ["a0000000-0000-4000-8000-000000000067", "a0000000-0000-4000-8000-000000000051", "53", "مصروفات البيع والتسويق", "Selling & Marketing Expenses", "expense", true, "debit", null],
  ["a0000000-0000-4000-8000-000000000068", "a0000000-0000-4000-8000-000000000067", "531", "مصروفات البيع", "Selling Expenses", "expense", true, "debit", null],
  ["a0000000-0000-4000-8000-000000000069", "a0000000-0000-4000-8000-000000000068", "5311", "الدعاية والإعلان", "Advertising", "expense", false, "debit", null],
  ["a0000000-0000-4000-8000-00000000006a", "a0000000-0000-4000-8000-000000000068", "5312", "عمولات المبيعات", "Sales Commissions", "expense", false, "debit", null],
  ["a0000000-0000-4000-8000-00000000006b", "a0000000-0000-4000-8000-000000000068", "5313", "مصاريف التوصيل والنقل", "Delivery & Transport", "expense", false, "debit", null],
  ["a0000000-0000-4000-8000-00000000006c", "a0000000-0000-4000-8000-000000000051", "54", "الإهلاكات", "Depreciation", "expense", true, "debit", null],
  ["a0000000-0000-4000-8000-00000000006d", "a0000000-0000-4000-8000-00000000006c", "541", "مصروف الإهلاك", "Depreciation Expense", "expense", true, "debit", null],
  ["a0000000-0000-4000-8000-00000000006e", "a0000000-0000-4000-8000-00000000006d", "5411", "إهلاك الأصول الثابتة", "Fixed Assets Depreciation", "expense", false, "debit", null],
  ["a0000000-0000-4000-8000-00000000006f", "a0000000-0000-4000-8000-000000000051", "55", "مصروفات أخرى", "Other Expenses", "expense", true, "debit", null],
  ["a0000000-0000-4000-8000-000000000070", "a0000000-0000-4000-8000-00000000006f", "551", "مصروفات متنوعة", "Miscellaneous Expenses", "expense", true, "debit", null],
  ["a0000000-0000-4000-8000-000000000071", "a0000000-0000-4000-8000-000000000070", "5511", "خسائر فروق العملة", "Foreign Exchange Losses", "expense", false, "debit", "fx_loss"],
  ["a0000000-0000-4000-8000-000000000072", "a0000000-0000-4000-8000-000000000070", "5512", "خسائر بيع أصول ثابتة", "Loss on Sale of Assets", "expense", false, "debit", null],
  ["a0000000-0000-4000-8000-000000000073", "a0000000-0000-4000-8000-000000000070", "5513", "فوائد ومصاريف التمويل", "Finance Costs", "expense", false, "debit", null],
  ["a0000000-0000-4000-8000-000000000074", "a0000000-0000-4000-8000-000000000070", "5514", "الديون المعدومة", "Bad Debts", "expense", false, "debit", null],
  ["a0000000-0000-4000-8000-000000000075", "a0000000-0000-4000-8000-000000000070", "5515", "فروق التقريب", "Rounding Differences", "expense", false, "debit", "rounding"],
  ["a0000000-0000-4000-8000-000000000076", "a0000000-0000-4000-8000-000000000070", "5516", "عجز وزيادة الصندوق", "Cash Over & Short", "expense", false, "debit", "cash_over_short"],
  ["a0000000-0000-4000-8000-000000000077", "a0000000-0000-4000-8000-000000000070", "5517", "مصروف ضريبة أرباح الأعمال", "Business Profit Tax Expense", "expense", false, "debit", null],
  ["a0000000-0000-4000-8000-000000000078", "a0000000-0000-4000-8000-000000000070", "5518", "مصروف الزكاة", "Zakat Expense", "expense", false, "debit", null],];

const BOX_CODES = new Set(["1111", "1121"]);
const CONTROL_CODES = new Set(["1131", "1141", "2111"]);

export const sampleAccounts: AccountRow[] = RAW.map(([id, parentId, code, nameAr, nameEn, type, isGroup, nb, systemKey]) => ({
  id,
  parentId,
  code,
  nameAr,
  nameEn,
  type: type as AccountRow["type"],
  isGroup,
  currency: "SDG",
  normalBalance: nb as AccountRow["normalBalance"],
  systemKey,
  isControl: CONTROL_CODES.has(code),
  isActive: true,
  isCashBox: BOX_CODES.has(code),
}));

export const acc = (code: string) => sampleAccounts.find((a) => a.code === code)!;

const [B1, B2] = sampleShell.branches.map((b) => b.id);
export const sampleBranchIds = { main: B1, kh: B2 };

export const sampleCashAccounts: CashAccountRow[] = [
  { id: "c0000000-0000-4000-8000-000000000001", accountId: acc("1111").id, branchId: B1, kind: "cash", name: "الخزينة الرئيسية", currency: "SDG", isActive: true, code: "1111" },
  { id: "c0000000-0000-4000-8000-000000000002", accountId: acc("1121").id, branchId: B1, kind: "bank", name: "بنك الخرطوم — بنكك", currency: "SDG", isActive: true, code: "1121" },
  { id: "c0000000-0000-4000-8000-000000000003", accountId: "c1000000-0000-4000-8000-000000000003", branchId: B2, kind: "cash", name: "خزينة فرع الخرطوم", currency: "SDG", isActive: true, code: "1113" },
  { id: "c0000000-0000-4000-8000-000000000004", accountId: "c1000000-0000-4000-8000-000000000004", branchId: B1, kind: "cash", name: "خزينة الدولار", currency: "USD", isActive: true, code: "1114" },
];

export const sampleRate: RateInfo = { currency: "USD", rate: "2650", effectiveAt: "2026-11-30T06:10:00Z", stale: false };
export const sampleStaleRate: RateInfo = { currency: "USD", rate: "2600", effectiveAt: "2026-11-28T09:00:00Z", stale: true };

const V = (n: number) => `d0000000-0000-4000-8000-00000000000${n}`;
export const sampleRecentExpenses: VoucherRow[] = [
  { id: V(1), number: "EXP-MAIN-000012", type: "expense", status: "posted", voucherDate: "2026-11-30", branchId: B1, cashAccountId: sampleCashAccounts[0].id, toCashAccountId: null, counterAccountId: acc("5222").id, counterpartyName: null, hasParty: false, currency: "SDG", amount: "45000", notes: "فاتورة نوفمبر", postedAt: "2026-11-30T09:00:00Z", createdAt: "2026-11-30T09:00:00Z" },
  { id: V(2), number: "EXP-MAIN-000011", type: "expense", status: "posted", voucherDate: "2026-11-29", branchId: B1, cashAccountId: sampleCashAccounts[0].id, toCashAccountId: null, counterAccountId: acc("5313").id, counterpartyName: null, hasParty: false, currency: "SDG", amount: "12500", notes: null, postedAt: "2026-11-29T15:00:00Z", createdAt: "2026-11-29T15:00:00Z" },
  { id: V(3), number: "EXP-MAIN-000010", type: "expense", status: "cancelled", voucherDate: "2026-11-28", branchId: B1, cashAccountId: sampleCashAccounts[0].id, toCashAccountId: null, counterAccountId: acc("5224").id, counterpartyName: null, hasParty: false, currency: "SDG", amount: "30000", notes: "جازولين المولد", postedAt: "2026-11-28T10:00:00Z", createdAt: "2026-11-28T10:00:00Z" },
  { id: V(4), number: "EXP-MAIN-000009", type: "expense", status: "posted", voucherDate: "2026-11-27", branchId: B1, cashAccountId: sampleCashAccounts[0].id, toCashAccountId: null, counterAccountId: acc("5221").id, counterpartyName: null, hasParty: false, currency: "SDG", amount: "600000", notes: null, postedAt: "2026-11-27T10:00:00Z", createdAt: "2026-11-27T10:00:00Z" },
];

const draftLines = (credit: string) => [
  { accountId: acc("5221").id, branchId: null, debit: "600000", credit: "", currency: null, memo: "إيجار ديسمبر" },
  { accountId: acc("5222").id, branchId: null, debit: "45000", credit: "", currency: null, memo: "كهرباء" },
  { accountId: acc("1121").id, branchId: null, debit: "", credit, currency: null, memo: "تحويل بنكك" },
];
export const sampleDraftUnbalanced: JournalDetail = {
  id: "e0000000-0000-4000-8000-000000000001", number: null, entryDate: "2026-11-30", status: "draft", sourceType: "manual",
  description: "إيجار وكهرباء نوفمبر", branchId: B1, reversalOf: null, lines: draftLines("640000"),
};
export const sampleDraftBalanced: JournalDetail = { ...sampleDraftUnbalanced, lines: draftLines("645000") };

const [BOX, BANK, BOX_KH] = sampleCashAccounts;
const W = (n: number) => `d1000000-0000-4000-8000-00000000000${n}`;
export const sampleVouchers: VoucherRow[] = [
  { id: W(1), number: "RCV-MAIN-000031", type: "receipt", status: "posted", voucherDate: "2026-11-30", branchId: B1, cashAccountId: BOX.id, toCashAccountId: null, counterAccountId: acc("4213").id, counterpartyName: "بدر الدين صالح", hasParty: false, currency: "SDG", amount: "250000", notes: "إيجار مخزن من الباطن", postedAt: "2026-11-30T08:00:00Z", createdAt: "2026-11-30T08:00:00Z" },
  { id: W(2), number: "TRF-MAIN-000008", type: "transfer", status: "posted", voucherDate: "2026-11-30", branchId: B1, cashAccountId: BOX.id, toCashAccountId: BANK.id, counterAccountId: null, counterpartyName: null, hasParty: false, currency: "SDG", amount: "1500000", notes: "توريد للبنك", postedAt: "2026-11-30T07:00:00Z", createdAt: "2026-11-30T07:00:00Z" },
  ...sampleRecentExpenses.slice(0, 2),
  { id: W(3), number: "PAY-KH-000004", type: "payment", status: "posted", voucherDate: "2026-11-29", branchId: B2, cashAccountId: BOX_KH.id, toCashAccountId: null, counterAccountId: acc("2122").id, counterpartyName: null, hasParty: false, currency: "SDG", amount: "80000", notes: null, postedAt: "2026-11-29T12:00:00Z", createdAt: "2026-11-29T12:00:00Z" },
  { id: W(4), number: "PAY-MAIN-000017", type: "payment", status: "cancelled", voucherDate: "2026-11-28", branchId: B1, cashAccountId: BOX.id, toCashAccountId: null, counterAccountId: acc("3311").id, counterpartyName: null, hasParty: false, currency: "SDG", amount: "300000", notes: null, postedAt: "2026-11-28T12:00:00Z", createdAt: "2026-11-28T12:00:00Z" },
];

const month = (y: number, m: number) => {
  const start = `${y}-${String(m).padStart(2, "0")}-01`;
  const end = new Date(Date.UTC(y, m, 0)).toISOString().slice(0, 10);
  return { start, end };
};
export const sampleYears: FiscalYearRow[] = [2026].map((y) => ({
  id: `f0000000-0000-4000-8000-00000000${y}`,
  startDate: `${y}-01-01`,
  endDate: `${y}-12-31`,
  status: "open" as const,
  periods: Array.from({ length: 12 }, (_, i) => {
    const { start, end } = month(y, i + 1);
    const closed = i < 10;
    return {
      id: `f1000000-0000-4000-8000-0000000000${String(i + 10)}`,
      yearId: `f0000000-0000-4000-8000-00000000${y}`,
      startDate: start,
      endDate: end,
      status: closed ? ("closed" as const) : ("open" as const),
      closedAt: closed ? `${end}T20:00:00Z` : null,
    };
  }),
}));

// ------------------------------------------------------------------ report samples (two branches, Jan-Nov 2026)
type Mv = [code: string, debit: number, credit: number];
const MAIN: Mv[][] = [
  [["1111", 1_500_000, 0], ["1141", 3_750_000, 0], ["3111", 0, 5_000_000], ["3214", 0, 250_000]],
  [["1111", 4_200_000, 0], ["4111", 0, 4_200_000]],
  [["5111", 2_900_000, 0], ["1141", 0, 2_900_000]],
  [["1141", 2_450_000, 0], ["2111", 0, 2_450_000]],
  [["2111", 1_800_000, 0], ["1121", 0, 1_800_000]],
  [["1121", 2_500_000, 0], ["1111", 0, 2_500_000]],
  [["5221", 600_000, 0], ["1121", 0, 600_000]],
  [["5222", 45_000, 0], ["1111", 0, 45_000]],
  [["5313", 12_500, 0], ["1111", 0, 12_500]],
];
const KH: Mv[][] = [
  [["1111", 1_350_000, 0], ["4111", 0, 1_350_000]],
  [["5111", 940_000, 0], ["1141", 0, 940_000]],
  [["1141", 940_000, 0], ["2111", 0, 940_000]],
  [["5211", 300_000, 0], ["1111", 0, 300_000]],
];

const sectionSign = (type: string) => (type === "asset" || type === "expense" ? 1 : -1);

function statementRows(entries: Mv[][], keep: (a: AccountRow) => boolean, extra: Record<string, number> = {}, exclude: string[] = []): StatementRow[] {
  const mv = new Map<string, { d: number; c: number }>();
  for (const e of entries) for (const [code, d, c] of e) {
    if (exclude.includes(code)) continue;
    const m = mv.get(code) ?? { d: 0, c: 0 };
    mv.set(code, { d: m.d + d, c: m.c + c });
  }
  for (const [code, v] of Object.entries(extra)) mv.set(code, { d: v < 0 ? -v : 0, c: v > 0 ? v : 0 });
  const rows: StatementRow[] = [];
  for (const a of sampleAccounts) {
    if (!keep(a)) continue;
    const leaves = [...mv.entries()].filter(([code]) => code === a.code || (a.isGroup && code.startsWith(a.code)));
    if (!leaves.length) continue;
    const d = leaves.reduce((s, [, v]) => s + v.d, 0);
    const c = leaves.reduce((s, [, v]) => s + v.c, 0);
    rows.push({
      account_id: a.id, parent_id: a.parentId, code: a.code, name_ar: a.nameAr, name_en: a.nameEn, type: a.type,
      is_group: a.isGroup, level: a.code.length, system_key: a.systemKey, opening: 0, debit: d, credit: c,
      balance: sectionSign(a.type) * (d - c), closing_debit: Math.max(d - c, 0), closing_credit: Math.max(c - d, 0),
      ...(extra[a.code] !== undefined ? { computed: extra[a.code] } : {}),
    });
  }
  return rows;
}

function tb(entries: Mv[][]) {
  const rows = statementRows(entries, () => true);
  const leaves = rows.filter((r) => !r.is_group);
  const sum = (k: "debit" | "credit" | "closing_debit" | "closing_credit") => leaves.reduce((s, r) => s + (r[k] ?? 0), 0);
  return { rows, totals: { debit: sum("debit"), credit: sum("credit"), closing_debit: sum("closing_debit"), closing_credit: sum("closing_credit"), balanced: true } };
}

function bs(entries: Mv[][], exclude: string[] = []) {
  const pl = statementRows(entries, (a) => a.type === "revenue" || a.type === "expense").filter((r) => !r.is_group);
  const net = pl.reduce((s, r) => s + (r.type === "revenue" ? r.balance : -r.balance), 0);
  const rows = statementRows(entries, (a) => ["asset", "liability", "equity"].includes(a.type), { "3213": net }, exclude);
  const leaf = (t: string) => rows.filter((r) => !r.is_group && r.type === t).reduce((s, r) => s + r.balance, 0);
  const assets = leaf("asset");
  const liabilities = leaf("liability");
  const equity = leaf("equity");
  return {
    rows,
    totals: { assets, liabilities, equity, current_year_earnings: net, liabilities_and_equity: liabilities + equity,
      difference: assets - liabilities - equity, balanced: assets === liabilities + equity },
  };
}

const openingWarning = [{ code: "OPENING_NOT_ZERO" as const, balance: -250_000, side: "credit" as const }];

export const sampleTrialBalance: StatementReport = {
  from: "2026-01-01", to: "2026-11-30", ...tb([...MAIN, ...KH]), warnings: openingWarning,
  branches: [
    { branch_id: B1, branch_name: "الفرع الرئيسي", ...tb(MAIN) },
    { branch_id: B2, branch_name: "فرع الخرطوم", ...tb(KH) },
  ],
};

export const sampleBalanceSheet: StatementReport = { as_of: "2026-11-30", ...bs([...MAIN, ...KH]), warnings: openingWarning };

// ------------------------------------------------------------------ inter-branch samples (Task 8b)
// MAIN sent KH 1,000,000 of cash (the engine's 1155 pair), and a hand-made 50,000 on MAIN's 1155 that KH never matched:
// the company's 1155 is 50,000 debit (INTERBRANCH_NOT_ZERO), the consolidated sheet leaves 1155 out.
const MAIN_IB: Mv[][] = [...MAIN, [["1155", 1_000_000, 0], ["1111", 0, 1_000_000]], [["1155", 50_000, 0], ["3111", 0, 50_000]]];
const KH_IB: Mv[][] = [...KH, [["1111", 1_000_000, 0], ["1155", 0, 1_000_000]]];
const interbranchWarning = [{ code: "INTERBRANCH_NOT_ZERO" as const, balance: 50_000, side: "debit" as const }];

/** A branch sheet as report_statement presents it: a credit 1155 leaves assets for a liability row under 21. */
function branchSheet(entries: Mv[][]) {
  const sheet = bs(entries);
  const ib = sheet.rows.find((r) => r.code === "1155");
  if (!ib || ib.balance >= 0) return sheet;
  const x = -ib.balance;
  const g21 = acc("21");
  const rows = sheet.rows
    .filter((r) => r !== ib)
    .map((r) => (r.is_group && "1155".startsWith(r.code) ? { ...r, balance: r.balance + x }
      : r.is_group && (r.code === "2" || r.code === "21") ? { ...r, balance: r.balance + x } : r))
    // a group left with no leaf (115 when 1155 was its only line) disappears, as in the report
    .filter((r, _, all) => !r.is_group || all.some((l) => !l.is_group && l.code.startsWith(r.code)));
  const at = rows.reduce((last, r, i) => (r.code.startsWith("21") ? i : last), -1);
  rows.splice(at + 1, 0, { ...ib, parent_id: g21.id, type: "liability", balance: x, reclassified: true, level: 4 });
  const totals = { ...sheet.totals, assets: sheet.totals.assets + x, liabilities: sheet.totals.liabilities + x,
    liabilities_and_equity: sheet.totals.liabilities_and_equity + x };
  return { rows, totals };
}

const consolidatedIb = bs([...MAIN_IB, ...KH_IB], ["1155"]);
export const sampleBranchBalanceSheet: StatementReport = {
  as_of: "2026-11-30",
  ...consolidatedIb,
  warnings: interbranchWarning,
  branches: [
    { branch_id: B1, branch_name: "الفرع الرئيسي", ...branchSheet(MAIN_IB) },
    { branch_id: B2, branch_name: "فرع الخرطوم", ...branchSheet(KH_IB) },
  ],
};

const OM = "33333333-3333-4333-8333-333333333334";
export const sampleInterbranch: InterbranchReport = {
  as_of: "2026-11-30",
  rows: [
    { branch_id: B1, branch_name: "الفرع الرئيسي", counterparty_branch_id: B2, counterparty_name: "فرع الخرطوم", balance: 1_050_000, side: "debit" },
    { branch_id: B1, branch_name: "الفرع الرئيسي", counterparty_branch_id: OM, counterparty_name: "فرع أم درمان", balance: -200_000, side: "credit" },
    { branch_id: B2, branch_name: "فرع الخرطوم", counterparty_branch_id: B1, counterparty_name: "الفرع الرئيسي", balance: -1_000_000, side: "credit" },
    { branch_id: OM, branch_name: "فرع أم درمان", counterparty_branch_id: B1, counterparty_name: "الفرع الرئيسي", balance: 200_000, side: "debit" },
  ],
  pairs: [
    { branch_a: B1, branch_b: B2, a_toward_b: 1_050_000, b_toward_a: -1_000_000, matched: false },
    { branch_a: B1, branch_b: OM, a_toward_b: -200_000, b_toward_a: 200_000, matched: true },
  ],
  totals: { company_balance: 50_000 },
  warnings: interbranchWarning,
};
