import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { DesignGate } from "@/components/DesignGate";
import { Amount } from "@/components/ui/Amount";
import { Banner } from "@/components/ui/Banner";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { Eyebrow } from "@/components/ui/Eyebrow";
import { StatusBadge } from "@/components/ui/StatusBadge";

// Component gallery and RTL reference line. Off unless MIZAN_DESIGN_PREVIEW=1 (the E2E server sets it).
export default function DesignPage() {
  return (
    <Suspense fallback={null}>
      <Design />
    </Suspense>
  );
}

async function Design() {
  const t = await getTranslations("design");
  return (
    <DesignGate>
    <main className="mz-main" style={{ marginInline: "auto" }}>
      <div className="mz-stack mz-stack--lg">
        <h1 className="mz-h-page">{t("title")}</h1>
        <Card>
          <Eyebrow>{t("docLine")}</Eyebrow>
          {/* Review Focus 5: Latin code and amount keep their order inside an Arabic line. */}
          <p className="mz-doc" data-testid="doc-line">
            <Eyebrow code>INV-KH-000123</Eyebrow>
            <span>·</span>
            <Amount value="85,000" />
          </p>
          <p data-testid="amounts">
            <Amount value="85,000" tone="in" /> <Amount value="12,500" tone="out" />
          </p>
        </Card>
        <Banner tone="warn">{t("warn")}</Banner>
        <div className="mz-row">
          <Button variant="primary">{t("post")}</Button>
          <Button>{t("draft")}</Button>
          <StatusBadge tone="posted">{t("sold")}</StatusBadge>
        </div>
      </div>
    </main>
    </DesignGate>
  );
}
