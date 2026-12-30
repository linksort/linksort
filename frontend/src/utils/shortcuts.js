import { MOD } from "./keyboard";

// The keyboard shortcuts, for the key handler, the switcher's hints and the
// help sheet alike. `id` is the quick switcher item that a shortcut runs; the
// two without `run: true` have listeners of their own.
export const SHORTCUT_GROUPS = [
  {
    title: "Anywhere",
    shortcuts: [
      { id: "switcher", label: "Open the quick switcher", keys: [MOD, "K"] },
      { id: "search-field", label: "Search your links", keys: ["/"] },
      { id: "new-link", label: "Add a new link", keys: ["N"], run: true },
      { id: "help", label: "Show keyboard shortcuts", keys: ["?"], run: true },
    ],
  },
  {
    title: "Go to",
    shortcuts: [
      { id: "all", label: "All links", keys: ["G", "A"], run: true },
      { id: "favorites", label: "Favorites", keys: ["G", "F"], run: true },
      {
        id: "annotated",
        label: "Notes & highlights",
        keys: ["G", "N"],
        run: true,
      },
      { id: "graph", label: "Graph", keys: ["G", "G"], run: true },
    ],
  },
  {
    title: "On an open link",
    shortcuts: [
      {
        id: "original",
        label: "Open the original page",
        keys: ["O"],
        run: true,
      },
      {
        id: "favorite",
        label: "Add to or remove from favorites",
        keys: ["F"],
        run: true,
      },
      { id: "move", label: "Move to a folder", keys: ["M"], run: true },
      { id: "edit", label: "Edit", keys: ["E"], run: true },
      {
        id: "notebook",
        label: "Show or hide the Notebook",
        keys: ["B"],
        run: true,
      },
    ],
  },
];

const RUNNABLE = SHORTCUT_GROUPS.flatMap((group) => group.shortcuts).filter(
  (shortcut) => shortcut.run,
);

// The keys that run the switcher item `id`, if it has any.
export function keysFor(id) {
  return RUNNABLE.find((shortcut) => shortcut.id === id)?.keys;
}

// The first key of the shortcuts that take two.
export const PREFIX_KEY = "G";

// The item that `key` runs, or undefined. `hasPrefix` says that G came first.
export function shortcutFor(key, hasPrefix) {
  const pressed = hasPrefix
    ? [PREFIX_KEY, key.toUpperCase()]
    : [key.toUpperCase()];
  return RUNNABLE.find(({ keys }) => keys.join() === pressed.join())?.id;
}
