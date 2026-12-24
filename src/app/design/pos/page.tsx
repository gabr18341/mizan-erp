import { Suspense } from "react";
import { DesignGate } from "@/components/DesignGate";
import { PosPreview } from "./PosPreview";

/**
 * The till with sample data (a Sudanese grocery), no server and no company database. ?empty=1: an empty cart; ?offline=1: the bar as
 * when the device is offline with three invoices waiting; ?big=1: 600 more items (a large catalogue: «عرض المزيد»);
 * ?fields=1: the items' optional fields (T009: pictures, a lowest price, a default sale unit, an item not for sale).
 */
export default function PosDesignPreview({ searchParams }: PageProps<"/design/pos">) {
  return (
    <Suspense fallback={null}>
      <DesignGate>
        <Body searchParams={searchParams} />
      </DesignGate>
    </Suspense>
  );
}

async function Body({ searchParams }: { searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const sp = await searchParams;
  return <PosPreview empty={sp.empty === "1"} offline={sp.offline === "1"} big={sp.big === "1"} fields={sp.fields === "1"} />;
}
