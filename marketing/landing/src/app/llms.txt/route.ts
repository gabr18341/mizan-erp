import { ar, en } from "@/i18n/strings";
import { org, plans, site, social } from "@/lib/site";

export const dynamic = "force-static";

const faqKeys = [1, 2, 3, 4, 5, 6, 7, 8] as const;

/**
 * /llms.txt: a plain-text summary of Mizan for AI assistants (a community proposal; Google ignores it,
 * other assistants may read it). Built from the same strings as the page, so it cannot drift from it.
 */
export function GET() {
  const base = site.url.replace(/\/$/, "");
  const faq = (s: Record<keyof typeof ar, string>) => faqKeys.map((n) => `### ${s[`q${n}`]}\n${s[`a${n}`]}`).join("\n\n");
  const prices = plans
    .map((p) => `- ${en[p.key]} (${ar[p.key]}): $${p.monthly}/month, or $${p.yearly}/month billed yearly`)
    .join("\n");
  const accounts = social.map((s) => `- ${s.name}: ${s.url}`).join("\n");
  const body = `# Mizan ERP (ميزان)

> ${en.aboutP}

Also known as: ${org.alternateNames.join(", ")}.

## Pages
- [Mizan ERP, Arabic (main)](${base}/): ${ar.aboutP}
- [Mizan ERP, English](${base}/en): the same page in English.
- [Product tour](${base}/tour) ([English](${base}/en/tour)): real screenshots of the app and a video of the point of sale selling offline.
- [About Mizan](${base}/about) ([English](${base}/en/about)): what Mizan is, why it was built for Sudanese merchants, how the team works, and how to reach it.
- [Contact](${base}/contact) ([English](${base}/en/contact)): reach the Mizan team on WhatsApp or email; a short form writes the message for you.
- [ERP course](${base}/course) ([English](${base}/en/course)): sign up for a free practical ERP course on Mizan, for accounting students and new graduates; dates announced in February 2027.
- [Start a 14-day free trial](${site.signupUrl})

## Key facts
- Type: ${en.fTypeV}
- For: ${en.fForV}
- Modules: ${en.fModsV}
- Languages: ${en.fLangV}
- Payment: ${en.fPayV}
- Runs on: ${en.fUseV}
- Started: ${org.foundingDate}
- Facts last checked: ${org.updated}

## Plans (14-day free trial on every plan)
${prices}

## Official accounts
${accounts}

## FAQ (English)
${faq(en)}

## الأسئلة الشائعة (العربية)
${faq(ar)}
`;
  return new Response(body, { headers: { "Content-Type": "text/plain; charset=utf-8" } });
}
