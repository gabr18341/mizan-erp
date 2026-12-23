"use client";

import { useTranslations } from "next-intl";
import { Card } from "@/components/ui/Card";
import { Stack } from "@/components/ui/layout";
import { lazyRetry } from "@/components/ui/lazy-retry";
import { Heading } from "@/components/ui/text";
import { ItemThumb } from "./ItemThumb";

const ItemImageEditor = lazyRetry(() => import("./ItemImageEditor").then((m) => m.ItemImageEditor));

/** The picture of a saved item, with its editor for who manages items; nothing at all for a reader of an item that has none. */
export function ItemImageCard({ companyId, itemId, name, path, canManage }: { companyId: string; itemId: string; name: string; path: string | null; canManage: boolean }) {
  const t = useTranslations("inventory.item.image");
  if (!path && !canManage) return null;
  return (
    <Card>
      <Stack>
        <Heading>{t("title")}</Heading>
        {path ? <ItemThumb companyId={companyId} path={path} alt={t("alt", { name })} size="lg" testId="item-image" /> : null}
        {canManage ? <ItemImageEditor companyId={companyId} itemId={itemId} has={path !== null} /> : null}
      </Stack>
    </Card>
  );
}
