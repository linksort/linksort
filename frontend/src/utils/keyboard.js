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

// Whether single-key shortcuts may run: not while typing, and not with a menu
// or dialog open, which have keys of their own. A dialog can let the one
// shortcut that closes it through by naming its `id` in `data-shortcut`.
export function areShortcutsAllowed(id) {
  const active = document.activeElement;
  if (isTypingTarget(active)) return false;
  const popup = active?.closest("[role=menu], [role=dialog]");
  if (popup) return Boolean(id) && popup.dataset.shortcut === id;
  return !document.querySelector("[aria-modal=true]");
}

// Command or Control, whichever the platform uses.
export const MOD = "mod";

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
