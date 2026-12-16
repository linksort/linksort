package analyze

import (
	"strings"
	"unicode/utf8"

	"github.com/PuerkitoBio/goquery"
	"github.com/microcosm-cc/bluemonday"
	"github.com/russross/blackfriday/v2"
)

// A link's corpus is an HTML fragment. The reader view (web and iOS) renders
// it as HTML, Summarize formats it as HTML before it goes to the model, GCP
// classifies it as an HTML document, and MCP's get_link describes it as
// "simplified HTML". Whatever an extractor returns is therefore turned into
// the same small set of elements that applyReadability has always produced,
// so that old and new links look and behave the same everywhere.

// MaxCorpusLength is the longest corpus, in bytes, that an extractor may
// produce. It matches the limit on the corpus that clients may send with a
// new link (handler/link.CreateLinkRequest).
const MaxCorpusLength = 500000

// corpusPolicy allows exactly the elements and attributes that
// applyReadability whitelists. Everything else is dropped; the text inside
// dropped elements is kept, except for script, style and the like, which
// bluemonday always removes together with their content.
var corpusPolicy = func() *bluemonday.Policy {
	p := bluemonday.NewPolicy()
	p.AllowElements("h2", "h3", "h4", "h5", "h6", "p", "a", "strong", "em",
		"i", "code", "pre", "ol", "ul", "li", "blockquote")
	p.AllowAttrs("href").OnElements("a")
	p.AllowURLSchemes("http", "https", "mailto")
	p.RequireParseableURLs(true)
	p.AllowRelativeURLs(false)
	p.RequireNoFollowOnLinks(false)
	return p
}()

// CorpusFromHTML turns an HTML fragment of a page's main content into a
// corpus: headings are demoted (the reader view supplies the title as the
// only h1), anything outside the whitelist is stripped, and the result is
// cut to MaxCorpusLength on a block boundary.
func CorpusFromHTML(fragment string) string {
	if strings.TrimSpace(fragment) == "" {
		return ""
	}

	// Remove what applyReadability removes: figures (captions read as
	// stray sentences without their image) and h1s (the page title,
	// which the reader view shows already).
	if d, err := goquery.NewDocumentFromReader(strings.NewReader(fragment)); err == nil {
		d.Find("figure, figcaption, h1, nav, footer, aside, form, button").Remove()
		if body := d.Find("body"); body.Length() > 0 {
			if h, err := body.Html(); err == nil {
				fragment = h
			}
		}
	}

	out := strings.TrimSpace(corpusPolicy.Sanitize(fragment))
	if TextLength(out) == 0 {
		return ""
	}

	return truncateCorpus(out, MaxCorpusLength)
}

// CorpusFromMarkdown converts Markdown, as most extraction APIs return it,
// into a corpus.
func CorpusFromMarkdown(md string) string {
	if strings.TrimSpace(md) == "" {
		return ""
	}

	// Leave headroom for the markup that conversion adds; CorpusFromHTML
	// cuts the result to size anyway.
	if len(md) > 2*MaxCorpusLength {
		md = md[:2*MaxCorpusLength]
	}

	html := blackfriday.Run([]byte(md),
		blackfriday.WithExtensions(blackfriday.CommonExtensions&^blackfriday.HeadingIDs))

	return CorpusFromHTML(string(html))
}

// truncateCorpus cuts s to at most limit bytes, at the end of the last
// closing block tag before the limit when there is one, so that the
// fragment stays well formed.
func truncateCorpus(s string, limit int) string {
	if len(s) <= limit {
		return s
	}

	cut := s[:limit]
	best := -1
	for _, tag := range []string{"</p>", "</li>", "</pre>", "</blockquote>", "</ul>", "</ol>",
		"</h2>", "</h3>", "</h4>", "</h5>", "</h6>"} {
		if i := strings.LastIndex(cut, tag); i >= 0 && i+len(tag) > best {
			best = i + len(tag)
		}
	}
	if best > 0 {
		return cut[:best]
	}

	// No block boundary at all: cut on a rune boundary. Any tag left open
	// is closed by the browser, and the sanitizer runs before this.
	for !utf8.ValidString(cut) {
		cut = cut[:len(cut)-1]
	}

	return cut
}

// TextLength is the number of characters of text in an HTML fragment,
// ignoring markup and runs of whitespace.
func TextLength(fragment string) int {
	return utf8.RuneCountInString(strings.Join(strings.Fields(PlainText(fragment)), " "))
}

// PlainText returns the text of an HTML fragment.
func PlainText(fragment string) string {
	d, err := goquery.NewDocumentFromReader(strings.NewReader(fragment))
	if err != nil {
		return ""
	}

	return d.Text()
}
