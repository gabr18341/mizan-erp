import { expect } from "@playwright/test";
import type { Locator, Page } from "@playwright/test";

// The searchable select (src/components/ui/SearchSelect.tsx) is a text box with role combobox and a separate listbox, not a native
// <select>: `selectOption` does not work on it, its options are not inside it, and its list carries the same name as the field, so
// `getByLabel(name)` finds two elements. Reach the field by its role, then type and pick the option by its role.

/** The SearchSelect field named `name` (its combobox). */
export function selectField(scope: Page | Locator, name: string | RegExp, exact = true): Locator {
  return scope.getByRole("combobox", { name, exact });
}

/** The field's list (found through aria-controls). Hidden while closed: role locators see its options only after `openOptions`. */
export async function optionsOf(field: Locator): Promise<Locator> {
  const id = await field.getAttribute("aria-controls");
  expect(id, "a SearchSelect field controls its list").toBeTruthy();
  return field.page().locator(`[id="${id}"]`);
}

/** Opens the field's list (as a click does) and returns it, to read its options. Close it again with Escape. */
export async function openOptions(field: Locator): Promise<Locator> {
  await field.click();
  await expect(field).toHaveAttribute("aria-expanded", "true");
  return optionsOf(field);
}

/**
 * Types `search` into the field and clicks the option named `option` (default: `search`) in its list. The name of an option is
 * its label followed by its code, so a substring of the label (the default, not exact) finds it; type something that leaves one match.
 */
export async function pickOption(field: Locator, search: string, option: string | RegExp = search): Promise<void> {
  await field.click();
  await field.fill(search);
  const list = await optionsOf(field);
  await list.getByRole("option", { name: option }).click();
  await expect(field).toHaveAttribute("aria-expanded", "false");
}
