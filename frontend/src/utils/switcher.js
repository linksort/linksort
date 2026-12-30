// Pure helpers behind the quick switcher.

// Everything below a folder or tag node, depth first, with the names of the
// nodes above it.
export function flattenTree(node, parents = []) {
  return (node?.children || []).flatMap((child) => [
    { ...child, parents },
    ...flattenTree(child, [...parents, child.name]),
  ]);
}

const DOMAIN = /^[\w-]+(\.[\w-]+)*\.[a-z]{2,}(:\d+)?([/?#]\S*)?$/i;

// The address in `text`, or null. A missing scheme becomes https.
export function parseAddress(text) {
  const trimmed = text.trim();
  if (/\s/.test(trimmed)) return null;
  if (hasScheme(trimmed)) {
    try {
      return new URL(trimmed).hostname ? trimmed : null;
    } catch (e) {
      return null;
    }
  }
  return DOMAIN.test(trimmed) ? `https://${trimmed}` : null;
}

export function hasScheme(text) {
  return /^https?:\/\//i.test(text.trim());
}

// How well `text` answers `query`: 3 when it starts with it, 2 when every
// word of the query starts a word, 1 when every word is somewhere in it.
export function score(text, query) {
  const haystack = text.toLowerCase();
  const needle = query.trim().toLowerCase();
  if (needle === "") return 0;
  if (haystack.startsWith(needle)) return 3;
  const queryWords = needle.split(/\s+/);
  const textWords = haystack.split(/[\s/&-]+/);
  if (queryWords.every((q) => textWords.some((t) => t.startsWith(q)))) return 2;
  return queryWords.every((q) => haystack.includes(q)) ? 1 : 0;
}

// A match on the item's own name counts double one on its parents or keywords.
function scoreItem({ label, parents = [], keywords = "" }, query) {
  return Math.max(
    score(label, query) * 2,
    score([...parents, label].join(" "), query),
    score(keywords, query)
  );
}

// The best `limit` items, best first, keeping the given order among equals.
export function rankItems(items, query, limit = Infinity) {
  return items
    .map((item) => ({ item, score: scoreItem(item, query) }))
    .filter((match) => match.score > 0)
    .sort((a, b) => b.score - a.score)
    .slice(0, limit);
}
