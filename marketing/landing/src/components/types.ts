import type { Dictionary } from "@/i18n/dictionaries";
import type { Links } from "@/lib/site";

/** Which page a shared part (the nav, the footer) sits on: anchors to the home page's sections need its path on the tour. */
export type Page = "home" | "tour" | "about" | "contact" | "course";

export type SectionProps = Dictionary & { links: Links; page?: Page };
