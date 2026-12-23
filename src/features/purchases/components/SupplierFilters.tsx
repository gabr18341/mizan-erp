import { getLocale, getTranslations } from "next-intl/server";
import { Select } from "@/components/ui/inputs";
import { countryOptions } from "@/lib/text/countries";
import type { PartyCategory } from "@/types/party";
import type { SupplierFilterValues } from "../supplier-filter";

/** The three choices, inside a page's own filter form. */
export async function SupplierFilterFields({ value, categories }: { value: SupplierFilterValues; categories: PartyCategory[] }) {
  const [t, locale] = await Promise.all([getTranslations("purchases.suppliers"), getLocale()]);
  return (
    <>
      <Select label={t("kind")} name="kind" defaultValue={value.kind} options={[{ value: "", label: t("filterAll") }, { value: "local", label: t("kindLocal") }, { value: "imported", label: t("kindImported") }]} />
      <Select label={t("country")} name="country" defaultValue={value.country} options={[{ value: "", label: t("filterAll") }, ...countryOptions(locale)]} />
      <Select label={t("category")} name="category" defaultValue={value.categoryId}
        options={[{ value: "", label: t("filterAll") }, ...categories.map((g) => ({ value: g.id, label: locale === "en" && g.nameEn ? g.nameEn : g.nameAr }))]} />
    </>
  );
}
