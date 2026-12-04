import type { FormEvent, ReactNode } from "react";

/** A form that is validated by the server (noValidate) and lays its children out as a stack. */
export function Form({ onSubmit, action, gap = "md", children }: {
  onSubmit?: (e: FormEvent<HTMLFormElement>) => void;
  /** A URL or a server action (the form then works before the page is interactive). */
  action?: string | ((formData: FormData) => void | Promise<void>);
  gap?: "md" | "lg"; children: ReactNode;
}) {
  return <form onSubmit={onSubmit} action={action} className={`mz-stack${gap === "lg" ? " mz-stack--lg" : ""}`} noValidate>{children}</form>;
}
