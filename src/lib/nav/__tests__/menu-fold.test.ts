import { describe, expect, it } from "vitest";
import { FOLD_PLACEHOLDER_SCRIPT, isKeyB, isMenuFolded } from "../menu-fold";

describe("the folded menu", () => {
  it("only its own word folds it", () => expect([isMenuFolded("folded"), isMenuFolded("open"), isMenuFolded(undefined)]).toEqual([true, false, false]));
  it("Ctrl+B is the letter, or the same key on an Arabic keyboard; never the key's place on another Latin one", () => {
    expect(isKeyB({ key: "b", code: "KeyB" })).toBe(true);
    expect(isKeyB({ key: "B", code: "KeyB" })).toBe(true);
    expect(isKeyB({ key: "لا", code: "KeyB" })).toBe(true);
    expect(isKeyB({ key: "b", code: "KeyN" })).toBe(true); // Dvorak
    expect(isKeyB({ key: "x", code: "KeyB" })).toBe(false); // Dvorak: Ctrl+X
    expect(isKeyB({ key: "ل", code: "KeyG" })).toBe(false);
  });
  it("the placeholder reads the same cookie the server reads", () => {
    const run = (cookie: string) => {
      const classes: string[] = [];
      new Function("document", FOLD_PLACEHOLDER_SCRIPT)({ cookie, currentScript: { parentElement: { classList: { add: (c: string) => classes.push(c) } } } });
      return classes;
    };
    expect(run("a=1; mz-menu=folded; b=2")).toEqual(["is-folded"]);
    expect(run("mz-menu=folded")).toEqual(["is-folded"]);
    expect(run("mz-menu=open")).toEqual([]);
    expect(run("xmz-menu=folded; mz-menu=foldedx")).toEqual([]);
    expect(run("")).toEqual([]);
  });
});
