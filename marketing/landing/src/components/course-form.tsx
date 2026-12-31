"use client";

import { useEffect, useLayoutEffect, useRef, useState, type FormEvent, type ReactNode } from "react";
import gsap from "gsap";
import { ScrollTrigger } from "gsap/ScrollTrigger";
import type { CourseKey, CourseStrings } from "@/i18n/course";
import { choices, clean, empty, maxLength, problems, sections, type Answers, type Field, type Problem } from "@/lib/course";
import { useTurnstile } from "./turnstile";

type Props = { c: CourseStrings; lang: "ar" | "en"; siteKey: string; whatsapp: string };
type Failure = "fields" | "network" | "human" | "limited" | "busy" | "failed";
type WrittenField = keyof typeof maxLength;

const DRAFT = "mz-course";

const calm = () => matchMedia("(prefers-reduced-motion: reduce)").matches;

const uuid = () => {
  const b = crypto.getRandomValues(new Uint8Array(16));
  b[6] = (b[6] & 0x0f) | 0x40; b[8] = (b[8] & 0x3f) | 0x80;
  const h = [...b].map((x) => x.toString(16).padStart(2, "0")).join("");
  return `${h.slice(0, 8)}-${h.slice(8, 12)}-${h.slice(12, 16)}-${h.slice(16, 20)}-${h.slice(20)}`;
};

/**
 * The course sign-up. What is typed is kept in this tab (sessionStorage) until it is sent, so a reload or a lost connection loses nothing,
 * and a second press sends the same request id, which the database stores once.
 */
export function CourseForm({ c, lang, siteKey, whatsapp }: Props) {
  const [a, setA] = useState<Answers>(empty);
  const [shown, setShown] = useState<Partial<Record<Field, Problem>>>({});
  const [busy, setBusy] = useState(false);
  const [failure, setFailure] = useState<Failure | null>(null);
  const [done, setDone] = useState<{ phone: string; mailedTo: string | null } | null>(null);
  const formRef = useRef<HTMLFormElement>(null);
  const composeRef = useRef<HTMLDivElement>(null);
  const doneRef = useRef<HTMLDivElement>(null);
  const sent = useRef({ body: "", id: "" });
  const { box, getToken, reset } = useTurnstile(siteKey, lang);

  useEffect(() => {
    // Read after the first render: the server has no draft, and the two must draw the same form.
    const id = requestAnimationFrame(() => {
      try {
        const kept = JSON.parse(sessionStorage.getItem(DRAFT) ?? "null");
        if (kept && typeof kept === "object") setA((now) => (now === empty ? { ...clean(kept), consent: false } : now));
      } catch { /* no storage here: the form works without a draft */ }
    });
    return () => cancelAnimationFrame(id);
  }, []);
  /* The answer arrives: the form has faded, the page moves to the card while nothing shows, then the card opens from its middle, the mark is drawn (its frame, its
     ground, the tick) and the words follow. The card is complete without any of it. */
  useLayoutEffect(() => {
    const card = doneRef.current;
    if (!done || !card) return;
    const r = card.getBoundingClientRect();
    scrollTo({ top: Math.max(0, scrollY + r.top - Math.max(100, (innerHeight - r.height) / 2)), behavior: "instant" });
    card.focus({ preventScroll: true });
    gsap.registerPlugin(ScrollTrigger);
    ScrollTrigger.refresh(); // the page is shorter by the whole form
    if (calm()) return;
    const ctx = gsap.context(() => {
      gsap.timeline({ defaults: { ease: "power3.out" } })
        .fromTo(card, { clipPath: "inset(16% 12% 16% 12%)", y: 44 }, { clipPath: "inset(0% 0% 0% 0%)", y: 0, duration: 1, ease: "expo.out", clearProps: "clipPath,transform" })
        .fromTo(card, { opacity: 0 }, { opacity: 1, duration: 0.3, ease: "none", clearProps: "opacity" }, 0)
        .fromTo(".co-mark-frame", { strokeDashoffset: 100 }, { strokeDashoffset: 0, duration: 0.65, ease: "power2.inOut" }, 0.25)
        .fromTo(".co-mark-ground", { scale: 0, transformOrigin: "50% 50%" }, { scale: 1, duration: 0.5, ease: "back.out(1.7)" }, 0.8)
        .fromTo(".co-mark-tick", { strokeDashoffset: 100 }, { strokeDashoffset: 0, duration: 0.45, ease: "power2.out" }, 1.1)
        .fromTo(".co-mark-wave", { scale: 1, opacity: 0.8, transformOrigin: "50% 50%" }, { scale: 1.7, opacity: 0, duration: 0.9 }, 1.4)
        .from(".co-done-rise", { yPercent: 130, duration: 0.9, ease: "expo.out" }, 1.05)
        .from(".co-done-in", { opacity: 0, y: 20, duration: 0.65, stagger: 0.09 }, 1.3);
    }, card);
    return () => ctx.revert();
  }, [done]);

  const change = (patch: Partial<Answers>) => {
    const next = { ...a, ...patch };
    setA(next);
    try { sessionStorage.setItem(DRAFT, JSON.stringify(next)); } catch { /* as above */ }
    // A field that was marked is judged again as it is corrected; a new one is not marked while it is being typed.
    const now = problems(clean(next));
    setShown((s) => Object.fromEntries(Object.keys(s).filter((k) => now[k as Field]).map((k) => [k, now[k as Field]])));
  };
  const left = problems(clean(a));
  const check = (f: Field) => setShown((s) => (left[f] && left[f] !== "required" ? { ...s, [f]: left[f] } : s));

  const showProblems = (p: Partial<Record<Field, Problem>>) => {
    setShown(p);
    setFailure("fields");
    const first = sections.flat().find((f) => p[f]);
    if (first) requestAnimationFrame(() => formRef.current?.querySelector<HTMLElement>(`[name="${first}"]`)?.focus());
  };

  async function submit(e: FormEvent) {
    e.preventDefault();
    if (busy) return;
    const answers = clean(a);
    const p = problems(answers);
    if (Object.keys(p).length) return showProblems(p);
    setShown({});
    setFailure(null);
    setBusy(true);
    try {
      const token = await getToken();
      if (token === null) return setFailure("human");
      const body = JSON.stringify(answers);
      if (sent.current.body !== body) sent.current = { body, id: uuid() };
      const res = await fetch("/api/course", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ requestId: sent.current.id, lang, token, answers }),
        signal: AbortSignal.timeout(30_000),
      });
      if (res.ok) {
        try { sessionStorage.removeItem(DRAFT); } catch { /* as above */ }
        const ok = (await res.json().catch(() => ({}))) as { mailed?: boolean };
        if (composeRef.current && !calm()) await gsap.to(composeRef.current, { opacity: 0, y: -24, duration: 0.4, ease: "power2.in" });
        return setDone({ phone: answers.whatsapp, mailedTo: ok.mailed ? answers.email : null });
      }
      const out = (await res.json().catch(() => ({}))) as { error?: string; fields?: Partial<Record<Field, Problem>> };
      if (out.error === "fields" && out.fields) showProblems(out.fields);
      else setFailure(out.error === "human" || out.error === "limited" || out.error === "busy" ? out.error : "failed");
      reset();
    } catch {
      setFailure("network");
      reset();
    } finally {
      setBusy(false);
    }
  }

  if (done) {
    return (
      <div className="co-done" ref={doneRef} tabIndex={-1} role="status">
        <svg className="co-mark" viewBox="0 0 96 96" aria-hidden="true">
          <rect className="co-mark-wave" x="8" y="8" width="80" height="80" />
          <rect className="co-mark-ground" x="8" y="8" width="80" height="80" />
          <path className="co-mark-frame" pathLength={100} d="M8 8H88V88H8Z" />
          <path className="co-mark-tick" pathLength={100} d="M29 50l13 13 26-30" />
        </svg>
        <h3><span className="co-done-rise">{c.doneH}</span></h3>
        <p className="co-done-in">{c.doneP}</p>
        <p className="co-done-n co-done-in" dir="ltr">+{done.phone}</p>
        {done.mailedTo && <p className="co-done-in">{c.doneMail} <bdi className="co-done-m">{done.mailedTo}</bdi>. {c.doneSpam}</p>}
        <p className="co-done-in">{c.doneEdit}</p>
        <div className="ctas co-done-in">
          <a className="btn lg gold" href={lang === "ar" ? "/tour" : "/en/tour"}><svg aria-hidden="true" className="flip"><use href="#i-arrow" /></svg><span className="lbl">{c.doneTour}</span></a>
          <a className="btn lg ghost" href={whatsapp} target="_blank" rel="noopener"><svg aria-hidden="true"><use href="#i-wa" /></svg><span className="lbl">{c.waHelp}</span></a>
        </div>
      </div>
    );
  }

  const problemOf = (f: Field) => (shown[f] ? c[`p_${shown[f]}` as CourseKey] : null);
  const describe = (f: Field, hint?: boolean) => [hint && `co-${f}-h`, shown[f] && `co-${f}-p`].filter(Boolean).join(" ") || undefined;
  const needed = (f: Field) => sections.flat().includes(f);
  const star = <span className="co-star" aria-hidden="true"> *</span>;

  const written = (f: WrittenField, o: { hint?: string; type?: string; autoComplete?: string; ltr?: boolean; inputMode?: "tel" | "email" } = {}) => (
    <div className="co-field">
      <label htmlFor={`co-${f}`}>{c[f as CourseKey]}{needed(f) && star}</label>
      <input
        id={`co-${f}`} name={f} type={o.type ?? "text"} inputMode={o.inputMode} autoComplete={o.autoComplete ?? "off"} maxLength={maxLength[f]}
        dir={o.ltr ? "ltr" : undefined} value={a[f]} onChange={(e) => change({ [f]: e.target.value })} onBlur={() => check(f)}
        aria-required={needed(f) || undefined} aria-invalid={shown[f] ? true : undefined} aria-describedby={describe(f, Boolean(o.hint))}
      />
      {o.hint && <p className="co-hint" id={`co-${f}-h`}>{o.hint}</p>}
      {shown[f] && <p className="co-problem" id={`co-${f}-p`}>{problemOf(f)}</p>}
    </div>
  );

  /** The box beside a chosen «other». */
  const otherText = (f: WrittenField, label: string) => (
    <input className="co-other" name={f} aria-label={`${label}: ${c.other}`} placeholder={c.otherPh} maxLength={maxLength[f]} value={a[f]} onChange={(e) => change({ [f]: e.target.value })} />
  );

  const group = (f: Field, body: ReactNode, o: { hint?: string; radio?: boolean } = {}) => (
    <fieldset className="co-field co-group" role={o.radio ? "radiogroup" : undefined} aria-required={(o.radio && needed(f)) || undefined} aria-invalid={shown[f] ? true : undefined} aria-describedby={describe(f, Boolean(o.hint))}>
      <legend>{f === "consent" ? c.consentLegend : c[f as CourseKey]}{needed(f) && star}</legend>
      {o.hint && <p className="co-hint" id={`co-${f}-h`}>{o.hint}</p>}
      {body}
      {shown[f] && <p className="co-problem" id={`co-${f}-p`}>{problemOf(f)}</p>}
    </fieldset>
  );
  const word = (f: Field, code: string) => (code === "other" ? c.other : c[`${f}_${code}` as CourseKey]);
  const radios = (f: "status" | "major" | "certificate" | "source") => (
    <div className="co-chips">
      {choices[f].map((code) => (
        <label key={code} className="c-chip">
          <input type="radio" name={f} value={code} checked={a[f] === code} onChange={() => change({ [f]: code })} />
          <span>{word(f, code)}</span>
        </label>
      ))}
    </div>
  );
  const pickSoftware = (code: string, on: boolean) =>
    change({ software: !on ? a.software.filter((x) => x !== code) : code === "none" ? ["none"] : [...a.software.filter((x) => x !== "none"), code] });

  const names = [c.sec1, c.sec2, c.sec3];
  const complete = sections.map((fields) => fields.every((f) => !left[f]));
  const head = (i: number) => <h3 className="co-sec-h" id={`co-sec${i + 1}`} tabIndex={-1}><span aria-hidden="true">{String(i + 1).padStart(2, "0")}</span>{names[i]}</h3>;

  return (
    <div className="co-compose" ref={composeRef}>
      <nav className="co-progress" aria-label={c.secNav}>
        <ol>
          {names.map((n, i) => (
            <li key={n} className={complete[i] ? "ok" : undefined}>
              <a href={`#co-sec${i + 1}`}>
                <span className="co-tick" aria-hidden="true">{complete[i] ? <svg><use href="#i-check" /></svg> : i + 1}</span>
                <span>{n}</span>
                {complete[i] && <span className="sr">({c.secDone})</span>}
              </a>
            </li>
          ))}
        </ol>
        <p>{c.required}</p>
      </nav>

      <form ref={formRef} className="co-form" noValidate onSubmit={submit}>
        <section aria-labelledby="co-sec1">
          {head(0)}
          <div className="co-grid">
            {written("full_name", { autoComplete: "name" })}
            {written("whatsapp", { hint: c.whatsappHint, type: "tel", inputMode: "tel", autoComplete: "tel", ltr: true })}
            {written("email", { type: "email", inputMode: "email", autoComplete: "email", ltr: true })}
            {written("city", { autoComplete: "address-level2" })}
          </div>
        </section>

        <section aria-labelledby="co-sec2">
          {head(1)}
          {group("status", <>{radios("status")}{a.status === "other" && otherText("status_other", c.status)}</>, { radio: true })}
          <div className="co-grid">
            {written("university", { autoComplete: "organization" })}
            {written("study_year")}
          </div>
          {group("major", <>{radios("major")}{a.major === "other" && otherText("major_other", c.major)}</>, { radio: true })}
          {group("software", (
            <>
              <div className="co-chips">
                {choices.software.map((code) => (
                  <label key={code} className="c-chip">
                    <input type="checkbox" name="software" value={code} checked={a.software.includes(code)} onChange={(e) => pickSoftware(code, e.target.checked)} />
                    <span>{word("software", code)}</span>
                  </label>
                ))}
              </div>
              {a.software.includes("other") && otherText("software_other", c.software)}
            </>
          ), { hint: c.many })}
          {group("level", (
            <div className="co-level">
              <span id="co-low">{c.levelLow}</span>
              <div>
                {choices.level.map((n) => (
                  <label key={n} className="c-chip">
                    <input type="radio" name="level" value={n} checked={a.level === n} onChange={() => change({ level: n })} aria-describedby={n === "1" ? "co-low" : n === "5" ? "co-high" : undefined} />
                    <span>{n}</span>
                  </label>
                ))}
              </div>
              <span id="co-high">{c.levelHigh}</span>
            </div>
          ), { radio: true })}
        </section>

        <section aria-labelledby="co-sec3">
          {head(2)}
          {group("topics", (
            <div className="co-checks">
              {choices.topics.map((code) => (
                <label key={code} className="co-check">
                  <input type="checkbox" name="topics" value={code} checked={a.topics.includes(code)} onChange={(e) => change({ topics: e.target.checked ? [...a.topics, code] : a.topics.filter((x) => x !== code) })} />
                  <span className="co-boxmark" aria-hidden="true"><svg><use href="#i-check" /></svg></span>
                  <span>{word("topics", code)}</span>
                </label>
              ))}
            </div>
          ), { hint: c.many })}
          <div className="co-cert-note"><b>{c.certNoteT}</b><p>{c.certNoteP}</p></div>
          {group("certificate", radios("certificate"), { radio: true })}
          {group("source", <>{radios("source")}{a.source === "other" && otherText("source_other", c.source)}</>, { radio: true })}
          <div className="co-field">
            <label htmlFor="co-notes">{c.notes}</label>
            <textarea id="co-notes" name="notes" rows={4} maxLength={maxLength.notes} value={a.notes} onChange={(e) => change({ notes: e.target.value })} />
          </div>
          {group("consent", (
            <label className="co-check">
              <input type="checkbox" name="consent" checked={a.consent} onChange={(e) => change({ consent: e.target.checked })} aria-required="true" aria-describedby="co-privacy" />
              <span className="co-boxmark" aria-hidden="true"><svg><use href="#i-check" /></svg></span>
              <span>{c.consent}</span>
            </label>
          ))}
          <p className="co-hint" id="co-privacy">{c.privacy}</p>
        </section>

        <div ref={box} className="co-turnstile" />
        <div className="co-send">
          <button className="btn lg gold" type="submit" aria-disabled={busy || undefined}>
            {busy ? <span className="co-spin" aria-hidden="true" /> : <svg aria-hidden="true" className="flip"><use href="#i-arrow" /></svg>}
            <span className="lbl">{busy ? c.sending : c.submit}</span>
          </button>
          <div role="alert" className="co-alert">
            {failure && (
              <p>
                {c[`e_${failure}`]}
                {failure !== "fields" && <> <a href={whatsapp} target="_blank" rel="noopener">{c.waHelp}</a></>}
              </p>
            )}
          </div>
        </div>
      </form>
    </div>
  );
}
