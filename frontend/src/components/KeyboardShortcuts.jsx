import { useEffect, useRef } from "react";

import { useQuickSwitcher } from "../hooks/quickSwitcher";
import { useSwitcherItems } from "../hooks/switcherItems";
import { areShortcutsAllowed } from "../utils/keyboard";
import { PREFIX_KEY, shortcutFor } from "../utils/shortcuts";

// How long G waits for the key that says where to go.
const PREFIX_TIMEOUT_MS = 1200;

/**
 * Runs the quick switcher's items from single keys. "/" is handled by the
 * search field, and Command+K or Control+K by the switcher's provider.
 */
export default function KeyboardShortcuts() {
  const { openSwitcher } = useQuickSwitcher();
  const { linkActions, actions, typedActions } = useSwitcherItems({
    // There is nothing to close, so what comes after can go ahead.
    close: (then) => then?.(),
    pushStep: openSwitcher,
  });
  const prefixedAt = useRef(-Infinity);

  useEffect(() => {
    function handleKeyDown(e) {
      if (
        e.defaultPrevented ||
        e.isComposing ||
        e.repeat ||
        e.metaKey ||
        e.ctrlKey ||
        e.altKey ||
        // Shift is how "?" is typed. With a letter it means something else.
        (e.shiftKey && e.key !== "?")
      ) {
        return;
      }

      const hasPrefix = e.timeStamp - prefixedAt.current < PREFIX_TIMEOUT_MS;
      prefixedAt.current = -Infinity;
      if (!hasPrefix && e.key.toUpperCase() === PREFIX_KEY) {
        if (areShortcutsAllowed()) prefixedAt.current = e.timeStamp;
        return;
      }

      const id = shortcutFor(e.key, hasPrefix);
      // Items for an open link are missing on other pages.
      const item =
        id &&
        areShortcutsAllowed(id) &&
        [...linkActions, ...actions, ...typedActions].find((i) => i.id === id);
      if (item) {
        e.preventDefault();
        item.run();
      }
    }

    document.addEventListener("keydown", handleKeyDown);
    return () => document.removeEventListener("keydown", handleKeyDown);
  });

  return null;
}
