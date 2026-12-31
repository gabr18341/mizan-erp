import "server-only";
import { Pool } from "pg";
import type { Answers } from "./course";

/**
 * The one door from the marketing site to a database: adds a course registration as `marketing_writer`, a role that can insert into
 * marketing.course_registrations and do nothing else (it cannot even read its rows back; it may ask yes or no whether an e-mail may leave). See docs/ops/marketing-course.md.
 */
let pool: Pool | undefined;

export const dbReady = () => Boolean(process.env.COURSE_DB_URL && (process.env.COURSE_DB_CA || process.env.NODE_ENV !== "production"));

function connect() {
  // Outside development the server's certificate is always checked against Supabase's own authority.
  const ca = process.env.COURSE_DB_CA?.replace(/\\n/g, "\n");
  pool ??= new Pool({
    connectionString: process.env.COURSE_DB_URL,
    ssl: ca ? { ca, rejectUnauthorized: true } : undefined,
    max: 2, idleTimeoutMillis: 5_000, connectionTimeoutMillis: 8_000, query_timeout: 8_000,
  });
  // An idle connection the pooler closes must not take the function down.
  if (pool.listenerCount("error") === 0) pool.on("error", (e) => console.error("course db idle connection", e.message));
  return pool;
}

export type SaveResult = "saved" | "limited" | "failed";

/** Is there room today for one more confirmation e-mail? A doubt is a no: the sign-up itself is already kept. */
export async function mailAllowed(): Promise<boolean> {
  try {
    const res = await connect().query("select marketing.course_mail_allowed() as yes");
    return res.rows[0]?.yes === true;
  } catch {
    return false;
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
    await connect().query(
      `insert into marketing.course_registrations (${cols.join(", ")}) values (${cols.map((_, i) => `$${i + 1}`).join(", ")}) on conflict do nothing`,
      Object.values(row),
    );
    return "saved";
  } catch (e) {
    const err = e as { code?: string; message?: string };
    if (err.code === "P0001" && err.message === "RATE_LIMITED") return "limited";
    // The code only: a database message can quote the row, and the row is somebody's personal data.
    console.error("course registration not saved", err.code ?? "no code");
    return "failed";
  }
}
