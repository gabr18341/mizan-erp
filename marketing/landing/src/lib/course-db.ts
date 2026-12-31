import "server-only";
import { createHmac } from "node:crypto";
import { isIPv6 } from "node:net";
import { Pool } from "pg";
import type { Answers } from "./course";

/**
 * The one door from the marketing site to a database: adds a course registration as `marketing_writer`, a role that can insert into
 * marketing.course_registrations and do nothing else (it cannot even read its rows back; it may ask two questions: may this visitor send more, may this sign-up's e-mail leave). See docs/ops/marketing-course.md.
 */
let pool: Pool | undefined;

export const dbReady = () => Boolean(process.env.COURSE_DB_URL && (process.env.COURSE_DB_CA || process.env.NODE_ENV !== "production"));

function connect() {
  // Outside development the server's certificate is always checked against Supabase's own authority.
  const ca = process.env.COURSE_DB_CA?.replace(/\\n/g, "\n");
  if (!pool) {
    // A «?sslmode=» or «?ssl=» in the address would win over the certificate check below, so nothing after the «?» is used.
    const url = new URL(process.env.COURSE_DB_URL!);
    url.search = "";
    pool = new Pool({
      connectionString: url.toString(),
      ssl: ca ? { ca, rejectUnauthorized: true } : undefined,
      max: 2, idleTimeoutMillis: 5_000, connectionTimeoutMillis: 8_000, query_timeout: 8_000,
    });
    // An idle connection the pooler closes must not take the function down.
    pool.on("error", (e) => console.error("course db idle connection", e.message));
  }
  return pool;
}

/** «duplicate»: this very form is already in. Nothing was added, so nothing may follow from it (no e-mail). */
export type SaveResult = "saved" | "duplicate" | "limited" | "busy" | "failed";

/** The first groups of an IPv6 address: a home or a phone has everything after the fourth to choose from, and a rented network everything after the third. */
function prefix(ip: string, groups: 3 | 4) {
  if (!isIPv6(ip)) return ip;
  if (ip.toLowerCase().startsWith("::ffff:") && ip.includes(".")) return ip.slice(7);
  const [head, tail] = ip.split("%")[0].split("::");
  const left = head ? head.split(":") : [];
  const right = tail ? tail.split(":") : [];
  const all = tail === undefined ? left : [...left, ...Array(Math.max(0, 8 - left.length - right.length)).fill("0"), ...right];
  return all.slice(0, groups).map((g) => parseInt(g, 16).toString(16)).join(":");
}

export type Visitor = { visitor: string; network: string };

/**
 * Who is sending, for the limits. The address does not leave this function: the database gets keyed hashes of it with the day's date, which cannot be followed from one day
 * to the next, nor read back without the key (kept in Vercel, never beside the hashes). Without an address everybody shares one count: no address is no way round the limit.
 */
export function visitorOf(ip: string | null): Visitor {
  const key = process.env.TURNSTILE_SECRET_KEY ?? "development";
  const hash = (what: string) => createHmac("sha256", key).update(`course-visitor|${new Date().toISOString().slice(0, 10)}|${what}`).digest("hex");
  const from = ip || "unknown";
  return { visitor: hash(prefix(from, 4)), network: hash(prefix(from, 3)) };
}

/** May this visitor send another form this hour? null: the question itself failed. */
export async function visitorAllowed(v: Visitor): Promise<boolean | null> {
  try {
    const res = await connect().query("select marketing.course_visitor_allowed($1, $2) as yes", [v.visitor, v.network]);
    return res.rows[0]?.yes === true;
  } catch (e) {
    console.error("course visitor limit not checked", (e as { code?: string }).code ?? "no code");
    return null;
  }
}

/** «send»: there is room for this e-mail and it is written down. «sent»: this inbox already has its confirmation today. A doubt is a no: the sign-up itself is already kept. */
export async function mailAllowed(requestId: string, v: Visitor): Promise<"send" | "sent" | "no"> {
  try {
    const res = await connect().query("select marketing.course_mail_allowed($1, $2) as says", [requestId, v.visitor]);
    const says = res.rows[0]?.says;
    return says === "send" || says === "sent" ? says : "no";
  } catch {
    return "no";
  }
}

export async function saveRegistration(requestId: string, lang: "ar" | "en", a: Answers, consentText: string): Promise<SaveResult> {
  const row: Record<string, unknown> = {
    request_id: requestId, lang, full_name: a.full_name, whatsapp: a.whatsapp, email: a.email, city: a.city,
    status: a.status, status_other: a.status_other || null, university: a.university || null, study_year: a.study_year || null,
    major: a.major || null, major_other: a.major_other || null, software: a.software, software_other: a.software_other || null,
    level: a.level ? Number(a.level) : null, topics: a.topics, certificate: a.certificate,
    source: a.source || null, source_other: a.source_other || null, notes: a.notes || null, consent: a.consent, consent_text: consentText,
  };
  const cols = Object.keys(row);
  try {
    const res = await connect().query(
      `insert into marketing.course_registrations (${cols.join(", ")}) values (${cols.map((_, i) => `$${i + 1}`).join(", ")}) on conflict do nothing`,
      Object.values(row),
    );
    return res.rowCount === 1 ? "saved" : "duplicate";
  } catch (e) {
    const err = e as { code?: string; message?: string };
    if (err.code === "P0001" && err.message === "RATE_LIMITED") return "limited";
    if (err.code === "P0001" && err.message === "SITE_BUSY") return "busy";
    // The code only: a database message can quote the row, and the row is somebody's personal data.
    console.error("course registration not saved", err.code ?? "no code");
    return "failed";
  }
}
