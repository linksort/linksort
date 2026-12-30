// Whether keystrokes are going into a field, where shortcuts must stay quiet.
export function isTypingTarget(el) {
  if (!el) return false;
  const tag = el.tagName;
  return (
    tag === "INPUT" ||
    tag === "TEXTAREA" ||
    tag === "SELECT" ||
    el.isContentEditable
  );
}

export function isApplePlatform() {
  return /Mac|iPhone|iPad|iPod/.test(window.navigator.platform || "");
}

// Command on Apple platforms, Control elsewhere. Control+K is left alone on
// a Mac, where it deletes to the end of the line in every text field.
export function hasShortcutModifier(e) {
  return isApplePlatform()
    ? e.metaKey && !e.ctrlKey
    : e.ctrlKey && !e.metaKey;
}

export function isQuickSwitcherShortcut(e) {
  return (
    (e.key || "").toLowerCase() === "k" &&
    hasShortcutModifier(e) &&
    !e.shiftKey &&
    !e.altKey
  );
}
