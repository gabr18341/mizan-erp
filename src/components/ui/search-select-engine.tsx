"use client";

// The part of SearchSelect fetched on first use (bundle budget): the matching and keyboard model and the open list. A closed field
// needs none of it, so a page full of pickers loads only the field itself; the first focus or touch fetches this once for all.
import { Icon } from "./Icon";
import type { SelectOption } from "./search-select-model";
import type { SelectMessages } from "./SearchSelect";

export { selectKey, typedActive, typedChoice, visibleOptions } from "./search-select-model";

type Group = { group: string | undefined; items: SelectOption[] };

/** The open list: groups with headings, the highlighted and the chosen option, and the notes under it (no match, more to type). */
export function SearchSelectList({ id, label, groups, total, active, selected, messages, onChoose, onActive }: {
  id: string; label: string; groups: Group[]; total: number; active: number; selected: string; messages: SelectMessages;
  onChoose: (o: SelectOption) => void; onActive: (i: number) => void;
}) {
  let i = -1;
  const drawn = groups.reduce((n, g) => n + g.items.length, 0);
  return (
    <>
      <ul className="mz-select__list" role="listbox" id={`${id}-list`} aria-label={label}>
        {groups.map((g, gi) => {
          const items = g.items.map((o) => {
            const at = ++i;
            const cls = ["mz-select__option", at === active ? "is-active" : "", o.value === selected ? "is-selected" : ""].filter(Boolean).join(" ");
            return (
              <li key={o.value} id={`${id}-o${at}`} role="option" className={cls} aria-selected={o.value === selected} aria-disabled={o.disabled || undefined}
                onMouseDown={(e) => { e.preventDefault(); onChoose(o); }} onMouseMove={() => { if (at !== active && !o.disabled) onActive(at); }}>
                <span className="mz-select__label">{o.label}</span>
                {o.hint ? <span className="mz-code" dir="ltr">{o.hint}</span> : null}
                {o.value === selected ? <Icon name="check" size="sm" /> : null}
              </li>
            );
          });
          if (g.group === undefined) return items;
          // the group's index, not its text: a label may hold spaces or anything else an id must not (review)
          const gid = `${id}-g${gi}`;
          return (
            <li key={`g:${g.group}`} role="presentation">
              <span id={gid} className="mz-select__group" aria-hidden="true">{g.group}</span>
              <ul role="group" aria-labelledby={gid}>{items}</ul>
            </li>
          );
        })}
      </ul>
      {total === 0 ? <p className="mz-select__note mz-meta" aria-hidden="true">{messages.empty}</p> : null}
      {total > drawn ? <p className="mz-select__note mz-meta" aria-hidden="true">{messages.more(total - drawn)}</p> : null}
    </>
  );
}
