import type { Dictionary } from "@/i18n/dictionaries";
import type { getContact } from "@/i18n/contact";
import { org, site, type Links } from "@/lib/site";
import { Icon, type IconName } from "./about-art";
import { ContactForm } from "./contact-form";
import { SocialLinks } from "./social-icons";

type ContactProps = Dictionary & { links: Links; c: ReturnType<typeof getContact> };

const digits = site.whatsappNumber.replace(/\D/g, "");
/** The sales number as people write it: +249 96 110 5745. */
const shownNumber = `+${digits.slice(0, 3)} ${digits.slice(3, 5)} ${digits.slice(5, 8)} ${digits.slice(8)}`;

const Mail = () => (
  <svg viewBox="0 0 24 24" aria-hidden="true"><rect x="3" y="5.5" width="18" height="13" rx="1.5" fill="none" stroke="currentColor" strokeWidth="1.6" /><path d="M3.5 7l8.5 6.5L20.5 7" fill="none" stroke="currentColor" strokeWidth="1.6" strokeLinejoin="round" /></svg>
);

/** First screen: the promise, the two direct ways, and a short example chat that plays once. */
export function ContactHero({ c, links }: ContactProps) {
  return (
    <section className="c-hero" aria-labelledby="h1">
      <div className="wrap">
        <div className="c-hero-copy">
          <p className="kicker" data-enter>{c.kicker}</p>
          <h1 id="h1" className="split">{c.h1}</h1>
          <p className="lead" data-enter>{c.lead}</p>
          <div className="ctas" data-enter>
            <a className="btn lg gold magnetic" href={links.whatsapp} target="_blank" rel="noopener"><svg aria-hidden="true"><use href="#i-wa" /></svg><span className="lbl">{c.waBtn}</span></a>
            {org.email && <a className="btn lg ghost magnetic" href={`mailto:${org.email}`}><Mail /><span className="lbl">{c.mailBtn}</span></a>}
          </div>
        </div>
        <figure className="c-hero-art" data-hero-art role="img" aria-label={c.artLabel}>
          <div className="chat c-chat" aria-hidden="true">
            <div className="chat-h">
              <span className="av"><svg viewBox="0 0 368 196"><use href="#i-mark" /></svg></span>
              <div><b>{c.chatName}</b><small>{c.chatVia}</small></div>
            </div>
            <div className="bub me c-b1">{c.chatQ}</div>
            <div className="typing c-typing"><i></i><i></i><i></i></div>
            <div className="bub c-b2">{c.chatA}</div>
            <div className="bub me c-b3">{c.chatQ2}<span className="c-ticks">✓✓</span></div>
          </div>
        </figure>
      </div>
    </section>
  );
}

/** The composer: a short form that writes the message, beside a live preview of it. */
export function ContactWrite({ c, x }: ContactProps) {
  return (
    <section className="c-write" id="write" tabIndex={-1} aria-labelledby="writeh">
      <div className="wrap">
        <div className="c-write-head">
          <h2 id="writeh" className="split">{c.writeH}</h2>
          <p className="lead">{c.writeP}</p>
        </div>
        <ContactForm c={c} number={digits} email={org.email} fallback={x.waText} />
      </div>
    </section>
  );
}

/** The direct channels, each as a card. */
export function ContactWays({ t, c, links }: ContactProps) {
  return (
    <section className="c-ways" id="ways" tabIndex={-1} aria-labelledby="waysh">
      <div className="wrap">
        <h2 id="waysh" className="split">{c.waysH}</h2>
        <ul className="c-cards">
          <li className="c-card c-card-wa">
            <svg className="c-card-ic" aria-hidden="true"><use href="#i-wa" /></svg>
            <h3>{c.wayWaT}</h3>
            <p>{c.wayWaP}</p>
            <a className="c-card-link" href={links.whatsapp} target="_blank" rel="noopener"><span dir="ltr">{shownNumber}</span><svg aria-hidden="true" className="flip"><use href="#i-arrow" /></svg></a>
          </li>
          {org.email && (
            <li className="c-card">
              <span className="c-card-ic"><Mail /></span>
              <h3>{c.wayMailT}</h3>
              <p>{c.wayMailP}</p>
              <a className="c-card-link" href={`mailto:${org.email}`}><span dir="ltr">{org.email}</span><svg aria-hidden="true" className="flip"><use href="#i-arrow" /></svg></a>
            </li>
          )}
          <li className="c-card">
            <Icon name="devices" className="c-card-ic" />
            <h3>{c.waySocT}</h3>
            <p>{c.waySocP}</p>
            <SocialLinks label={t.followLbl} className="soc c-soc" />
          </li>
        </ul>
      </div>
    </section>
  );
}

/** What happens next: four steps along a line that fills as the page scrolls. */
export function ContactNext({ c }: ContactProps) {
  const steps: { icon: IconName | "wa"; h: string; p: string }[] = [
    { icon: "wa", h: c.n1t, p: c.n1p },
    { icon: "store", h: c.n2t, p: c.n2p },
    { icon: "cloud", h: c.n3t, p: c.n3p },
    { icon: "sales", h: c.n4t, p: c.n4p },
  ];
  return (
    <section className="c-next" id="next" tabIndex={-1} aria-labelledby="nexth">
      <div className="wrap">
        <h2 id="nexth" className="split">{c.nextH}</h2>
        <p className="lead">{c.nextP}</p>
        <div className="c-track">
        <div className="c-rail" aria-hidden="true"><span /></div>
        <ol className="c-steps">
          {steps.map((s, i) => (
            <li key={s.h} className="c-step">
              <span className="c-step-dot">
                {s.icon === "wa" ? <svg aria-hidden="true"><use href="#i-wa" /></svg> : <Icon name={s.icon} />}
              </span>
              <span className="c-step-n" aria-hidden="true">{String(i + 1).padStart(2, "0")}</span>
              <h3>{s.h}</h3>
              <p>{s.p}</p>
            </li>
          ))}
        </ol>
        </div>
      </div>
    </section>
  );
}
