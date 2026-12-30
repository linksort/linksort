import { isQuickSwitcherShortcut, isTypingTarget } from "../keyboard";

function onPlatform(platform) {
  jest.spyOn(window.navigator, "platform", "get").mockReturnValue(platform);
}

afterEach(() => jest.restoreAllMocks());

describe("isQuickSwitcherShortcut", () => {
  it("is Command+K on a Mac, where Control+K edits text", () => {
    onPlatform("MacIntel");
    expect(isQuickSwitcherShortcut({ key: "k", metaKey: true })).toBe(true);
    expect(isQuickSwitcherShortcut({ key: "k", ctrlKey: true })).toBeFalsy();
  });

  it("is Control+K elsewhere", () => {
    onPlatform("Win32");
    expect(isQuickSwitcherShortcut({ key: "K", ctrlKey: true })).toBe(true);
    expect(isQuickSwitcherShortcut({ key: "k", metaKey: true })).toBeFalsy();
  });

  it("leaves combinations with more modifiers to the browser", () => {
    onPlatform("Win32");
    const event = { key: "k", ctrlKey: true };
    expect(isQuickSwitcherShortcut({ ...event, shiftKey: true })).toBeFalsy();
    expect(isQuickSwitcherShortcut({ ...event, altKey: true })).toBeFalsy();
    expect(isQuickSwitcherShortcut({ key: "k" })).toBeFalsy();
  });
});

describe("isTypingTarget", () => {
  it("recognizes fields", () => {
    expect(isTypingTarget(document.createElement("textarea"))).toBe(true);
    expect(isTypingTarget(document.createElement("button"))).toBeFalsy();
    expect(isTypingTarget(null)).toBeFalsy();
  });
});
