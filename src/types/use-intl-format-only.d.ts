// next-intl's own dependency, reached through the alias in next.config.ts (and vitest.config.ts): it is not a dependency of the app.
declare module "use-intl/format-message/format-only" {
  const formatOnly: {
    (key: string, message: unknown, values: Record<string, unknown> | undefined, options: unknown): unknown;
    raw: boolean;
  };
  export default formatOnly;
}
