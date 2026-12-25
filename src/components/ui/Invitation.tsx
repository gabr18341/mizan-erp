import { useId } from "react";
import type { InputHTMLAttributes, ReactNode, Ref } from "react";
import { Icon } from "./Icon";
import type { IconName } from "./Icon";

export type InvitationFact = { label: string; value: ReactNode; /** Shown with a lock: it is given and cannot be changed here. */ locked?: string };

/**
 * The invitation itself, as a sheet handed over: who invites to what, and its terms, ruled like a ledger's lines. It stands above every step of the
 * page, so the person always sees what he is answering. The page's one h1, unless several stand on a page that has its own (`level` 2).
 */
export function InvitationSheet({ title, by, facts, level = 1 }: { title: ReactNode; by?: ReactNode; facts: InvitationFact[]; level?: 1 | 2 }) {
  const Title = level === 1 ? "h1" : "h2";
  return (
    <header className="mz-invitation">
      <Title className="mz-invitation__title">{title}</Title>
      {by ? <p className="mz-invitation__by">{by}</p> : null}
      <dl className="mz-invitation__facts">
        {facts.map((f) => (
          <div key={f.label} className="mz-invitation__fact">
            <dt>{f.label}</dt>
            <dd>
              <span className="mz-invitation__value">{f.value}</span>
              {f.locked ? <span className="mz-invitation__lock" title={f.locked}><Icon name="lock" size="sm" /><span className="mz-sr">{f.locked}</span></span> : null}
            </dd>
          </div>
        ))}
      </dl>
    </header>
  );
}

/** An e-mail address inside a sentence: left to right, and it breaks anywhere instead of pushing a phone's page wider. */
export function InvitationEmail({ children }: { children: string }) {
  return <bdi dir="ltr" className="mz-invitation__email">{children}</bdi>;
}

/** A link that leads nowhere any more: what happened (the page's h1), whose it was, and what to do now. */
export function InvitationEnd({ icon, title, about, next, action }: { icon: IconName; title: string; about?: ReactNode; next?: ReactNode; action?: ReactNode }) {
  return (
    <div className="mz-invitation mz-invitation--end">
      <span className="mz-invitation__mark"><Icon name={icon} /></span>
      <h1 className="mz-invitation__title">{title}</h1>
      {about ? <p className="mz-invitation__by">{about}</p> : null}
      {next ? <p className="mz-invitation__next">{next}</p> : null}
      {action}
    </div>
  );
}

/**
 * The account the password on this form belongs to, for a password manager: it saves and fills by the pair. Not shown (the page says the address in words)
 * and never sent.
 */
export function AccountForPassword({ email }: { email: string }) {
  return <input type="email" name="username" autoComplete="username" value={email} readOnly tabIndex={-1} aria-hidden="true" className="mz-sr" />;
}

/**
 * The digits of an e-mailed code: one field (a phone offers the code from the message, and it can be pasted), wide figures, left to right. `read` finds the code
 * in a pasted text: only the code is then put in the field.
 */
export function CodeField({ label, hint, error, ref, read, ...rest }: { label: string; hint?: ReactNode; error?: string; ref?: Ref<HTMLInputElement>; read?: (text: string) => string | null }
  & Omit<InputHTMLAttributes<HTMLInputElement>, "id" | "type" | "className" | "style">) {
  const id = useId();
  const noteId = `${id}-note`;
  const note = error ?? hint;
  return (
    <div className={`mz-field${error ? " mz-field--error" : ""}`}>
      <label htmlFor={id} className="mz-field__label">{label}</label>
      <input {...rest} ref={ref} id={id} type="text" inputMode="numeric" autoComplete="one-time-code" dir="ltr" className="mz-field__input mz-code-input"
        onPaste={(e) => {
          const code = read?.(e.clipboardData.getData("text"));
          if (!code) return;
          e.preventDefault();
          e.currentTarget.value = code;
        }}
        aria-invalid={error ? true : undefined} aria-describedby={note ? noteId : undefined} />
      {note ? <span id={noteId} className="mz-field__hint" role={error ? "alert" : undefined}>{note}</span> : null}
    </div>
  );
}
