import type { Dictionary } from "@/i18n/dictionaries";
import type { getTour } from "@/i18n/tour";
import type { Links } from "@/lib/site";
import { AppFrame, Shot, demoVideo, shot } from "./screens";

type TourProps = Dictionary & { links: Links; tt: ReturnType<typeof getTour> };

const WIDE = "(max-width: 900px) 94vw, 1180px";
const HALF = "(max-width: 900px) 94vw, 600px";

/** First screen: what the page is, the two actions, and the owner dashboard entering in its window. */
export function TourHero({ t, tt, links }: TourProps) {
  const s1 = shot("s1");
  return (
    <section className="t-hero" aria-labelledby="h1">
      <div className="wrap">
        <p className="kicker" data-enter>{tt.kicker}</p>
        <h1 id="h1" className="split">{tt.h1}</h1>
        <p className="lead" data-enter>{tt.lead}</p>
        <div className="ctas" data-enter>
          <a className="btn lg gold magnetic" href={links.signup}><svg aria-hidden="true" className="flip"><use href="#i-arrow" /></svg><span className="lbl">{t.cta1}</span></a>
          <a className="btn lg ghost magnetic" href="#video"><span className="lbl">{tt.watch}</span></a>
        </div>
        <div className="t-hero-shot">
          <AppFrame className="lift">
            <Shot src={s1.src} w={s1.w} h={s1.h} alt={t.s1a} sizes={WIDE} priority />
          </AppFrame>
        </div>
      </div>
    </section>
  );
}

/** The moment: a day at the till in three steps beside one window; pinned on wide screens, stacked on phones. */
export function TourPos({ t, tt }: TourProps) {
  const steps = [
    { title: tt.c1h, p: tt.c1p, ...shot("s2"), alt: t.s2a },
    { title: tt.c2h, p: tt.c2p, ...shot("s3"), alt: t.s3a },
    { title: tt.c3h, p: tt.c3p, src: "/screens/pos-synced.webp", w: 1600, h: 1000, alt: tt.c3a },
  ];
  return (
    <section className="t-pos" id="pos" tabIndex={-1} aria-labelledby="posh">
      <div className="t-pos-pin">
        <div className="wrap">
          <h2 id="posh" className="split">{tt.posH}</h2>
          <div className="t-pos-grid">
            <ol className="t-steps" aria-label={tt.stepsLabel}>
              {steps.map((s, i) => (
                <li key={s.src} className={`t-step${i === 0 ? " on" : ""}`} data-step={i}>
                  <span className="t-step-n" aria-hidden="true">{String(i + 1).padStart(2, "0")}</span>
                  <div>
                    <h3>{s.title}</h3>
                    <p>{s.p}</p>
                  </div>
                  <AppFrame className="t-step-shot">
                    <Shot src={s.src} w={s.w} h={s.h} alt={s.alt} sizes={WIDE} />
                  </AppFrame>
                </li>
              ))}
              <span className="t-progress" aria-hidden="true"><span></span></span>
            </ol>
            <AppFrame className="t-pos-frame">
              {steps.map((s, i) => (
                <div key={s.src} className={`t-layer${i === 0 ? " on" : ""}`} data-layer={i} aria-hidden={i === 0 ? undefined : true}>
                  <Shot src={s.src} w={s.w} h={s.h} alt={i === 0 ? s.alt : ""} sizes={HALF} />
                </div>
              ))}
            </AppFrame>
          </div>
        </div>
      </div>
    </section>
  );
}

/** The recorded demo of offline selling. */
export function TourVideo({ t, tt }: TourProps) {
  return (
    <section className="t-video" id="video" tabIndex={-1} aria-labelledby="vidh">
      <div className="wrap">
        <h2 id="vidh" className="split">{tt.vidH}</h2>
        <p className="lead">{t.vidP}</p>
        <AppFrame className="t-video-frame reveal">
          <video controls preload="none" playsInline poster={demoVideo.poster} width={demoVideo.w} height={demoVideo.h} aria-label={t.vidT}>
            <source src={demoVideo.src} type="video/mp4" />
            <a href={demoVideo.src}>{t.vidNo}</a>
          </video>
        </AppFrame>
      </div>
    </section>
  );
}

/** The owner's phone. */
export function TourOwner({ t, tt }: TourProps) {
  const s7 = shot("s7");
  return (
    <section className="t-owner" id="owner" tabIndex={-1} aria-labelledby="ownh">
      <div className="wrap">
        <div className="t-copy">
          <h2 id="ownh" className="split">{tt.ownH}</h2>
          <p className="lead">{tt.ownP}</p>
          <ul className="t-points">
            {[tt.own1, tt.own2, tt.own3].map((p) => (
              <li key={p}><svg aria-hidden="true"><use href="#i-check" /></svg><span>{p}</span></li>
            ))}
          </ul>
        </div>
        <div className="t-phone reveal">
          <Shot src={s7.src} w={s7.w} h={s7.h} alt={t.s7a} sizes="(max-width: 900px) 72vw, 340px" />
        </div>
      </div>
    </section>
  );
}

/** Invoices and debts, side by side. */
export function TourSales({ t, tt }: TourProps) {
  const s4 = shot("s4"), s5 = shot("s5");
  return (
    <section className="t-sales" id="sales" tabIndex={-1} aria-labelledby="salh">
      <div className="wrap">
        <h2 id="salh" className="split">{tt.salesH}</h2>
        <p className="lead">{tt.salesP}</p>
        <div className="t-pair">
          <div>
            <h3>{t.s4t}</h3>
            <AppFrame className="reveal"><Shot src={s4.src} w={s4.w} h={s4.h} alt={t.s4a} sizes={HALF} /></AppFrame>
          </div>
          <div>
            <h3>{t.s5t}</h3>
            <AppFrame className="reveal"><Shot src={s5.src} w={s5.w} h={s5.h} alt={t.s5a} sizes={HALF} /></AppFrame>
          </div>
        </div>
      </div>
    </section>
  );
}

/** Items and stock. */
export function TourStock({ t, tt }: TourProps) {
  const s6 = shot("s6");
  return (
    <section className="t-stock" id="stock" tabIndex={-1} aria-labelledby="stkh">
      <div className="wrap">
        <div className="t-copy">
          <h2 id="stkh" className="split">{tt.stockH}</h2>
          <p className="lead">{tt.stockP}</p>
          <ul className="t-points">
            {[tt.stock1, tt.stock2, tt.stock3].map((p) => (
              <li key={p}><svg aria-hidden="true"><use href="#i-check" /></svg><span>{p}</span></li>
            ))}
          </ul>
        </div>
        <AppFrame className="reveal"><Shot src={s6.src} w={s6.w} h={s6.h} alt={t.s6a} sizes={HALF} /></AppFrame>
      </div>
    </section>
  );
}
