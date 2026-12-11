import type { MetadataRoute } from "next";

// The app is behind a login: nothing here should be indexed. The public landing page is a separate project.
export default function robots(): MetadataRoute.Robots {
  return { rules: { userAgent: "*", disallow: "/" } };
}
