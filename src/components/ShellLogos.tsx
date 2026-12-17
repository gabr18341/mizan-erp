import { getTranslations } from "next-intl/server";
import { BrandLogo } from "./brand/BrandLogo";

/** The logo, drawn on the server (its paths are ~8 KB of text): see shellLogos. */
async function ShellLogo({ place }: { place: "top" | "side" }) {
  const t = await getTranslations("brand");
  return <BrandLogo label={t("name")} place={place} />;
}

/**
 * The two logos of the app shell (the phone bar's and the side menu's), rendered on the server and handed to AppShell (a client
 * component) as ready markup. AppShell used to import BrandLogo itself, which put the logo's SVG paths in the first-load JavaScript of
 * every company page (~3 KB gzipped; review C1, bundle budget). Same markup and classes as before.
 */
export const shellLogos = {
  top: <ShellLogo place="top" />,
  side: <ShellLogo place="side" />,
};
