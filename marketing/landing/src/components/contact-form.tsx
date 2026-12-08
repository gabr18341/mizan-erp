"use client";

import { useId, useState } from "react";
import type { getContact } from "@/i18n/contact";

type C = ReturnType<typeof getContact>;

/**
 * Writes a message for the visitor to send from their own WhatsApp or mail app, with a live preview of it.
 * Nothing is stored or sent from here. Without JavaScript the form still opens WhatsApp with the default text.
 */
export function ContactForm({ c, number, email, fallback }: { c: C; number: string; email: string; fallback: string }) {
  const id = useId();
  const topics = [c.topic1, c.topic2, c.topic3, c.topic4, c.topic5];
  const [name, setName] = useState("");
  const [shop, setShop] = useState("");
  const [topic, setTopic] = useState(topics[0]);
  const [msg, setMsg] = useState("");

  const details = [
    name.trim() && `${c.lineName}: ${name.trim()}`,
    shop.trim() && `${c.lineShop}: ${shop.trim()}`,
    `${c.lineTopic}: ${topic}`,
  ].filter(Boolean) as string[];
  const body = [c.hello, msg.trim() || fallback, "", ...details].join("\n");
  const typed = Boolean(name.trim() || shop.trim() || msg.trim());
  const mail = `mailto:${email}?subject=${encodeURIComponent(`${c.mailSubject} – ${topic}`)}&body=${encodeURIComponent(body)}`;

  return (
    <div className="c-compose">
      <form
        className="c-form"
        action={`https://wa.me/${number}`}
        method="get"
        target="_blank"
        rel="noopener"
        onSubmit={(e) => {
          // Send only the message text (the radio group's own value is not a WhatsApp parameter).
          e.preventDefault();
          window.open(`https://wa.me/${number}?text=${encodeURIComponent(body)}`, "_blank", "noopener");
        }}
      >
        <input type="hidden" name="text" value={body} />
        <div className="c-field">
          <label htmlFor={`${id}n`}>{c.fName}</label>
          <input id={`${id}n`} autoComplete="name" placeholder={c.fNamePh} value={name} onChange={(e) => setName(e.target.value)} />
        </div>
        <div className="c-field">
          <label htmlFor={`${id}s`}>{c.fShop}</label>
          <input id={`${id}s`} autoComplete="organization" placeholder={c.fShopPh} value={shop} onChange={(e) => setShop(e.target.value)} />
        </div>
        <fieldset className="c-field c-topics">
          <legend>{c.fTopic}</legend>
          <div>
            {topics.map((tp) => (
              <label key={tp} className="c-chip">
                <input type="radio" name={`${id}t`} value={tp} checked={topic === tp} onChange={() => setTopic(tp)} />
                <span>{tp}</span>
              </label>
            ))}
          </div>
        </fieldset>
        <div className="c-field">
          <label htmlFor={`${id}m`}>{c.fMsg}</label>
          <textarea id={`${id}m`} rows={4} placeholder={c.fMsgPh} value={msg} onChange={(e) => setMsg(e.target.value)} />
        </div>
        <div className="c-send">
          <button className="btn lg gold magnetic" type="submit"><svg aria-hidden="true"><use href="#i-wa" /></svg><span className="lbl">{c.sendWa}</span></button>
          <a className="c-mail-link" href={mail}>{c.sendMail}</a>
        </div>
      </form>

      <figure className="c-preview" aria-label={c.previewLbl}>
        <figcaption>{c.previewLbl}</figcaption>
        <div className="c-preview-chat">
          <div className={`c-out${typed ? " typed" : ""}`} aria-live="polite">
            <p className="c-out-hello">{c.hello}</p>
            <p className="c-out-msg">{msg.trim() || (typed ? fallback : c.previewEmpty)}</p>
            <ul>{details.map((d) => <li key={d}>{d}</li>)}</ul>
            <span className="c-out-meta" aria-hidden="true">✓✓</span>
          </div>
        </div>
      </figure>
    </div>
  );
}
