package analyze

import (
	"strings"
	"unicode/utf8"

	"github.com/PuerkitoBio/goquery"
)

// A corpus is worth summarizing when it reads like a page's main content:
// enough text, mostly not links, and, when short, not a paywall or login
// prompt standing in for the page.
const (
	minSummaryTextLength = 2000
	maxSummaryLinkShare  = 0.25
	wallCheckTextLength  = 3000
)

// wallPhrases are what paywalls, legal notices and login prompts say in
// place of the page. They are specific on purpose: a real story may end
// with "Subscribe now", so that alone does not make it a wall.
var wallPhrases = []string{
	"subscribe to unlock",
	"subscribe to continue",
	"continue reading your article",
	"try unlimited access",
	"data mine or scrape",
	"log in to continue",
	"sign in to continue",
	"log in with username or email",
}

// CorpusStats is what one parse of a corpus says about it. Text is the
// corpus's plain text with runs of whitespace collapsed, so its length in
// runes is TextLength; LinkChars counts the same way within links.
type CorpusStats struct {
	Text      string
	TextChars int
	LinkChars int
}

// StatsOf parses corpus, an HTML fragment, once.
func StatsOf(corpus string) CorpusStats {
	d, err := goquery.NewDocumentFromReader(strings.NewReader(corpus))
	if err != nil {
		return CorpusStats{}
	}

	s := CorpusStats{Text: normalizeSpace(d.Text())}
	s.TextChars = utf8.RuneCountInString(s.Text)
	d.Find("a").Each(func(_ int, a *goquery.Selection) {
		s.LinkChars += utf8.RuneCountInString(normalizeSpace(a.Text()))
	})

	return s
}

// LinkShare is the fraction of the text that is link text.
func (s CorpusStats) LinkShare() float64 {
	if s.TextChars == 0 {
		return 0
	}

	return float64(s.LinkChars) / float64(s.TextChars)
}

// SummaryEligible reports whether the corpus is worth summarizing. Only
// short corpora are checked for walls; longer ones carry real content even
// when they mention one.
func (s CorpusStats) SummaryEligible() bool {
	return s.TextChars >= minSummaryTextLength &&
		s.LinkShare() < maxSummaryLinkShare &&
		(s.TextChars >= wallCheckTextLength || WallPhrase(s.Text) == "")
}

// SummaryEligible reports whether corpus, an HTML fragment, is worth
// summarizing (see CorpusStats.SummaryEligible).
func SummaryEligible(corpus string) bool {
	// A rune is at least a byte, so a corpus this short cannot qualify.
	if len(corpus) < minSummaryTextLength {
		return false
	}

	return StatsOf(corpus).SummaryEligible()
}

// WallPhrase returns the first wall phrase in text, matched without regard
// to case, or "".
func WallPhrase(text string) string {
	lower := strings.ToLower(text)
	for _, p := range wallPhrases {
		if strings.Contains(lower, p) {
			return p
		}
	}

	return ""
}

func normalizeSpace(s string) string {
	return strings.Join(strings.Fields(s), " ")
}
