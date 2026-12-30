// The folders, tags and links opened lately in this browser, newest first.
// They belong to one account and are forgotten when it signs out.
const STORAGE_KEY = "recents";
const MAX_RECENTS = 10;

export const RECENT_FOLDER = "folder";
export const RECENT_TAG = "tag";
export const RECENT_USER_TAG = "usertag";
export const RECENT_LINK = "link";

export function getRecents(userId) {
  try {
    const stored = JSON.parse(window.localStorage.getItem(STORAGE_KEY));
    return stored?.userId === userId && Array.isArray(stored.items)
      ? stored.items
      : [];
  } catch (e) {
    return [];
  }
}

function setRecents(userId, items) {
  try {
    window.localStorage.setItem(STORAGE_KEY, JSON.stringify({ userId, items }));
  } catch (e) {
    // Storage is full or blocked. Recents are a convenience, so go without.
  }
}

const isSame = (a) => (b) => a.type === b.type && a.id === b.id;

// `recent` is { type, id }, plus title, site and favicon for a link: folders
// and tags are looked up by ID, but links aren't all loaded.
export function addRecent(userId, recent) {
  const others = getRecents(userId).filter((r) => !isSame(recent)(r));
  setRecents(userId, [recent, ...others].slice(0, MAX_RECENTS));
}

export function removeRecent(userId, recent) {
  const items = getRecents(userId);
  if (items.some(isSame(recent))) {
    setRecents(userId, items.filter((r) => !isSame(recent)(r)));
  }
}

export function clearRecents() {
  try {
    window.localStorage.removeItem(STORAGE_KEY);
  } catch (e) {
    // Blocked storage has nothing in it to clear.
  }
}
