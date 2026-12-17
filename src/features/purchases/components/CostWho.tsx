import { getTranslations } from "next-intl/server";
import { Restricted } from "@/components/ui/Restricted";

/**
 * What a purchase screen shows to a member who holds a purchases right but not inventory.cost.view (owner q8, carry 8): every purchase
 * figure is cost, so no number is read for him; the sentence says who can do it instead. The server enforces the same rule.
 */
export async function CostWho() {
  const t = await getTranslations("purchases");
  return <Restricted title={t("costWhoTitle")}>{t("costWho")}</Restricted>;
}
