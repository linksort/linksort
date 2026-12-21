import Foundation

/// The in-page half of highlights: a plain-script port of
/// `frontend/src/utils/highlights.js` (text-quote anchoring, `<mark>` wrapping)
/// plus a small bridge (`window.__ls`) the native article view drives through
/// `evaluateJavaScript`, and `webkit.messageHandlers.ls` messages back:
///
/// - `{type:"applied", ordered:[id…], orphaned:[id…]}` after `apply()`
/// - `{type:"selection", quote:{exact,prefix,suffix,start,end}|null, rect}` while
///   the user selects text (debounced 150 ms)
/// - `{type:"mark", id, rect}` when a mark is tapped (links inside marks still
///   navigate)
///
/// All rects are in the page's CSS pixels; since the article web view never
/// scrolls internally they map 1:1 onto the view's coordinate space.
public enum HighlightScript {
    public static let messageHandlerName = "ls"
    public static let pendingID = "pending"

    /// CSS for the marks (`prose.css`): `highlight.100` at rest, `highlight.200`
    /// when active or flashing.
    public static let css = """
    mark.ls-highlight {
      background-color: #FFF3B0;
      color: inherit;
      border-radius: 2px;
      padding: 0;
      cursor: pointer;
      transition: background-color 0.2s ease;
      -webkit-box-decoration-break: clone;
      box-decoration-break: clone;
    }
    mark.ls-highlight.ls-highlight--active,
    mark.ls-highlight.ls-highlight--flash {
      background-color: #FFE98A;
    }
    mark.ls-highlight:focus { outline: none; }
    """

    public static let source = #"""
    (function () {
      if (window.__ls) { return; }

      var AFFIX_LENGTH = 64;
      var HIGHLIGHT_CLASS = "ls-highlight";
      var HIGHLIGHT_ATTR = "data-highlight-id";
      var PENDING_ID = "pending";
      var FLASH_MS = 600;

      var SKIPPED_PARENTS = { SCRIPT: 1, STYLE: 1, NOSCRIPT: 1, TEMPLATE: 1 };
      var BLOCK_TAGS = {};
      ["ADDRESS", "ARTICLE", "ASIDE", "BLOCKQUOTE", "BR", "CAPTION", "DD", "DETAILS",
       "DIV", "DL", "DT", "FIELDSET", "FIGCAPTION", "FIGURE", "FOOTER", "FORM", "H1",
       "H2", "H3", "H4", "H5", "H6", "HEADER", "HR", "LI", "MAIN", "NAV", "OL", "P",
       "PRE", "SECTION", "SUMMARY", "TABLE", "TBODY", "TD", "TFOOT", "TH", "THEAD",
       "TR", "UL"].forEach(function (t) { BLOCK_TAGS[t] = 1; });

      function root() { return document.getElementById("ls-article"); }

      function nearestBlock(node, r) {
        var n = node.parentNode;
        while (n && n !== r) {
          if (BLOCK_TAGS[n.nodeName]) return n;
          n = n.parentNode;
        }
        return r;
      }

      function isWhitespace(ch) {
        return ch === " " || ch === "\n" || ch === "\t" || ch === "\r" || ch === "\f" || ch === "\v" || ch === "\u00a0";
      }

      function normalizeWhitespace(s) {
        return (s || "").replace(/[\s\u00a0]+/g, " ").trim();
      }

      function textIndex(r) {
        var nodes = [];
        var offsets = [];
        var text = "";
        var pendingSpace = false;
        var pendingNode = null;
        var pendingOffset = 0;
        var lastBlock = null;
        var walker = document.createTreeWalker(r, 5);
        var node = walker.nextNode();
        while (node) {
          if (node.nodeType === 1) {
            if (text.length > 0 && !pendingSpace && BLOCK_TAGS[node.nodeName]) {
              pendingSpace = true;
              pendingNode = null;
            }
            node = walker.nextNode();
            continue;
          }
          var parent = node.parentNode;
          if (parent && SKIPPED_PARENTS[parent.nodeName]) {
            node = walker.nextNode();
            continue;
          }
          var block = nearestBlock(node, r);
          if (text.length > 0 && !pendingSpace && block !== lastBlock) {
            pendingSpace = true;
            pendingNode = null;
          }
          lastBlock = block;
          var data = node.data;
          for (var i = 0; i < data.length; i++) {
            var ch = data[i];
            if (isWhitespace(ch)) {
              if (text.length > 0 && (!pendingSpace || pendingNode === null)) {
                pendingSpace = true;
                pendingNode = node;
                pendingOffset = i;
              }
              continue;
            }
            if (pendingSpace) {
              text += " ";
              nodes.push(pendingNode || node);
              offsets.push(pendingNode ? pendingOffset : i);
              pendingSpace = false;
              pendingNode = null;
            }
            text += ch;
            nodes.push(node);
            offsets.push(i);
          }
          node = walker.nextNode();
        }
        return { text: text, nodes: nodes, offsets: offsets };
      }

      function comparePoint(node, offset, otherNode, otherOffset) {
        var r = document.createRange();
        r.setStart(node, offset);
        r.setEnd(node, offset);
        return -r.comparePoint(otherNode, otherOffset);
      }

      function offsetOfPoint(index, node, offset) {
        var nodes = index.nodes, offsets = index.offsets;
        var lo = 0, hi = nodes.length;
        while (lo < hi) {
          var mid = (lo + hi) >> 1;
          if (comparePoint(nodes[mid], offsets[mid], node, offset) < 0) lo = mid + 1; else hi = mid;
        }
        return lo;
      }

      function isInside(r, node) { return node === r || r.contains(node); }

      function describeRange(r, range) {
        var index = textIndex(r);
        var text = index.text;
        var start = offsetOfPoint(index, range.startContainer, range.startOffset);
        var end = offsetOfPoint(index, range.endContainer, range.endOffset);
        if (end <= start) return null;
        while (start < end && text[start] === " ") start++;
        while (end > start && text[end - 1] === " ") end--;
        if (end <= start) return null;
        return {
          exact: text.slice(start, end),
          prefix: text.slice(Math.max(0, start - AFFIX_LENGTH), start),
          suffix: text.slice(end, end + AFFIX_LENGTH),
          start: start,
          end: end
        };
      }

      function describeSelection(r, selection) {
        if (!r || !selection || selection.rangeCount === 0 || selection.isCollapsed) return null;
        var range = selection.getRangeAt(0);
        if (!isInside(r, range.startContainer) || !isInside(r, range.endContainer)) return null;
        return describeRange(r, range);
      }

      function commonSuffixLength(a, b) {
        var n = 0;
        while (n < a.length && n < b.length && a[a.length - 1 - n] === b[b.length - 1 - n]) n++;
        return n;
      }

      function commonPrefixLength(a, b) {
        var n = 0;
        while (n < a.length && n < b.length && a[n] === b[n]) n++;
        return n;
      }

      function findQuote(text, highlight) {
        var exact = normalizeWhitespace(highlight.exact);
        if (!exact) return -1;
        var candidates = [];
        var pos = text.indexOf(exact);
        while (pos !== -1) { candidates.push(pos); pos = text.indexOf(exact, pos + 1); }
        if (candidates.length === 0) return -1;
        if (candidates.length === 1) return candidates[0];
        var prefix = normalizeWhitespace(highlight.prefix);
        var suffix = normalizeWhitespace(highlight.suffix);
        var hint = typeof highlight.start === "number" ? highlight.start : 0;
        var best = candidates[0], bestScore = -1, bestDistance = Infinity;
        for (var i = 0; i < candidates.length; i++) {
          var c = candidates[i];
          var before = text.slice(Math.max(0, c - AFFIX_LENGTH * 2), c).replace(/\s+$/, "");
          var after = text.slice(c + exact.length, c + exact.length + AFFIX_LENGTH * 2).replace(/^\s+/, "");
          var score = commonSuffixLength(before, prefix) + commonPrefixLength(after, suffix);
          var distance = Math.abs(c - hint);
          if (score > bestScore || (score === bestScore && distance < bestDistance)) {
            best = c; bestScore = score; bestDistance = distance;
          }
        }
        return best;
      }

      function locate(r, highlight, index) {
        if (!r || !highlight) return null;
        var idx = index || textIndex(r);
        var pos = findQuote(idx.text, highlight);
        if (pos === -1) return null;
        var length = normalizeWhitespace(highlight.exact).length;
        var last = pos + length - 1;
        var range = document.createRange();
        range.setStart(idx.nodes[pos], idx.offsets[pos]);
        range.setEnd(idx.nodes[last], idx.offsets[last] + 1);
        return range;
      }

      function wrapRange(range, id) {
        var ancestor = range.commonAncestorContainer;
        var segments = [];
        var consider = function (node) {
          if (node.nodeType !== 3) return;
          var s = node === range.startContainer ? range.startOffset : 0;
          var e = node === range.endContainer ? range.endOffset : node.length;
          if (e <= s) return;
          if (node.data.slice(s, e).trim() === "") return;
          if (node !== range.startContainer && comparePoint(node, node.length, range.startContainer, range.startOffset) <= 0) return;
          if (node !== range.endContainer && comparePoint(node, 0, range.endContainer, range.endOffset) >= 0) return;
          segments.push({ node: node, s: s, e: e });
        };
        if (ancestor.nodeType === 3) {
          consider(ancestor);
        } else {
          var walker = document.createTreeWalker(ancestor, 4);
          var n = walker.nextNode();
          while (n) { consider(n); n = walker.nextNode(); }
        }
        var marks = [];
        segments.forEach(function (seg) {
          var target = seg.node;
          if (seg.e < target.length) target.splitText(seg.e);
          if (seg.s > 0) target = target.splitText(seg.s);
          var mark = document.createElement("mark");
          mark.className = HIGHLIGHT_CLASS;
          mark.setAttribute(HIGHLIGHT_ATTR, id);
          target.parentNode.insertBefore(mark, target);
          mark.appendChild(target);
          marks.push(mark);
        });
        return marks;
      }

      function unwrapAll(r) {
        if (!r) return;
        var marks = r.querySelectorAll("mark." + HIGHLIGHT_CLASS);
        Array.prototype.forEach.call(marks, function (mark) {
          var parent = mark.parentNode;
          if (!parent) return;
          while (mark.firstChild) parent.insertBefore(mark.firstChild, mark);
          parent.removeChild(mark);
        });
        r.normalize();
      }

      function marksFor(r, id) {
        if (!r) return [];
        return Array.prototype.filter.call(r.querySelectorAll("mark." + HIGHLIGHT_CLASS), function (m) {
          return m.getAttribute(HIGHLIGHT_ATTR) === id;
        });
      }

      function applyHighlights(r, highlights) {
        unwrapAll(r);
        var orphaned = [];
        if (!r || !highlights || highlights.length === 0) return { ordered: [], orphaned: orphaned };
        var index = textIndex(r);
        var located = highlights.map(function (h) { return { h: h, range: locate(r, h, index), pos: findQuote(index.text, h) }; });
        located.filter(function (x) { return x.range; })
          .sort(function (a, b) { return b.range.compareBoundaryPoints(0, a.range); })
          .forEach(function (x) { wrapRange(x.range, x.h.id); });
        var ordered = located.filter(function (x) { return x.range; })
          .sort(function (a, b) { return a.pos - b.pos; })
          .map(function (x) { return x.h.id; });
        located.forEach(function (x) { if (!x.range) orphaned.push(x.h.id); });
        return { ordered: ordered, orphaned: orphaned };
      }

      function rectOf(el) {
        var b = el.getBoundingClientRect();
        return { x: b.left + window.scrollX, y: b.top + window.scrollY, width: b.width, height: b.height };
      }

      function post(msg) {
        try { window.webkit.messageHandlers.ls.postMessage(msg); } catch (e) {}
      }

      var selectionTimer = null;
      function reportSelection() {
        var r = root();
        var sel = window.getSelection();
        var quote = r ? describeSelection(r, sel) : null;
        if (!quote) { post({ type: "selection", quote: null, rect: null }); return; }
        var b = sel.getRangeAt(0).getBoundingClientRect();
        post({ type: "selection", quote: quote, rect: { x: b.left + window.scrollX, y: b.top + window.scrollY, width: b.width, height: b.height } });
      }

      document.addEventListener("selectionchange", function () {
        clearTimeout(selectionTimer);
        selectionTimer = setTimeout(reportSelection, 150);
      });

      document.addEventListener("click", function (e) {
        var mark = e.target.closest && e.target.closest("mark." + HIGHLIGHT_CLASS);
        if (!mark) return;
        var sel = window.getSelection();
        if (sel && !sel.isCollapsed) return;
        if (e.target.closest("a")) return;
        var id = mark.getAttribute(HIGHLIGHT_ATTR);
        if (!id || id === PENDING_ID) return;
        e.preventDefault();
        var first = marksFor(root(), id)[0] || mark;
        post({ type: "mark", id: id, rect: rectOf(first) });
      }, true);

      window.__ls = {
        apply: function (highlights) {
          var result = applyHighlights(root(), highlights || []);
          post({ type: "applied", ordered: result.ordered, orphaned: result.orphaned });
          return result;
        },
        describeSelection: function () {
          var r = root();
          var q = r ? describeSelection(r, window.getSelection()) : null;
          return q ? JSON.stringify(q) : null;
        },
        clearSelection: function () {
          var sel = window.getSelection();
          if (sel) sel.removeAllRanges();
        },
        paintPending: function (quote) {
          var r = root();
          if (!r || !quote) return false;
          var range = locate(r, quote);
          if (!range) return false;
          wrapRange(range, PENDING_ID);
          return true;
        },
        setActive: function (id) {
          var r = root();
          if (!r) return;
          Array.prototype.forEach.call(r.querySelectorAll("mark.ls-highlight--active"), function (m) { m.classList.remove("ls-highlight--active"); });
          if (id) marksFor(r, id).forEach(function (m) { m.classList.add("ls-highlight--active"); });
        },
        flash: function (id) {
          var marks = marksFor(root(), id);
          marks.forEach(function (m) { m.classList.add("ls-highlight--flash"); });
          setTimeout(function () { marks.forEach(function (m) { m.classList.remove("ls-highlight--flash"); }); }, FLASH_MS);
          return marks.length > 0;
        },
        markRect: function (id) {
          var marks = marksFor(root(), id);
          if (marks.length === 0) return null;
          return JSON.stringify(rectOf(marks[0]));
        },
        textIndex: function () { var r = root(); return r ? textIndex(r).text : ""; }
      };
    })();
    """#
}
