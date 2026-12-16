package analyze

import (
	"strings"
	"testing"
	"unicode/utf8"
)

// para is a paragraph of exactly n characters of text.
func para(r string, n int) string {
	return "<p>" + strings.Repeat(r, n) + "</p>"
}

func link(n int) string {
	return `<p><a href="https://example.com/">` + strings.Repeat("l", n) + "</a></p>"
}

func TestSummaryEligible(t *testing.T) {
	story := func(n int, extra string) string {
		return "<p>" + extra + "</p>" + para("a", n-utf8.RuneCountInString(extra))
	}

	for _, tc := range []struct {
		name   string
		corpus string
		want   bool
	}{
		{"empty", "", false},
		{"one short of the minimum", para("a", 1999), false},
		{"exactly the minimum", para("a", 2000), true},
		// Characters, not bytes: 1999 three-byte runes are 5997 bytes.
		{"multibyte one short", para("日", 1999), false},
		{"multibyte exactly", para("日", 2000), true},
		{"mixed scripts", para("é", 1000) + para("𐐀", 1000), true},
		{"entities count once", para("a", 1999) + "<p>&amp;</p>", true},
		// Whitespace runs collapse to one character; markup counts for nothing.
		{"whitespace collapses", "<p>" + strings.Repeat("ab \n\t  ", 499) + "ab</p>", false},
		{"whitespace counts once", "<p>" + strings.Repeat("ab \n\t  ", 666) + "ab</p>", true},
		{"markup does not count", "<p><strong></strong><em>" + strings.Repeat("a", 1999) + "</em></p><ul><li></li></ul>", false},
		// Link share: under 25% of the text.
		{"links just under a quarter", para("a", 2251) + link(749), true},
		{"links exactly a quarter", para("a", 2250) + link(750), false},
		{"mostly links", para("a", 1000) + link(3000), false},
		// Walls on short pages, matched without regard to case.
		{"paywall on a short page", story(2500, "Subscribe to unlock this article"), false},
		{"legal notice", story(2500, "Use of any device designed to data mine or scrape the content is prohibited."), false},
		{"login prompt", story(2500, "Log in to continue reading."), false},
		{"paywall phrase on a long page", story(3000, "Subscribe to unlock more stories"), true},
		{"paywall just under the long length", story(2999, "subscribe to unlock"), false},
		{"subscribe now on a real story", story(2500, "Subscribe now for more coverage."), true},
		{"wall phrase in a link", para("a", 2400) + `<p><a href="https://example.com/">Sign in to continue</a></p>`, false},
	} {
		t.Run(tc.name, func(t *testing.T) {
			if got := SummaryEligible(tc.corpus); got != tc.want {
				s := StatsOf(tc.corpus)
				t.Errorf("SummaryEligible = %v, want %v (text %d, links %d, wall %q)",
					got, tc.want, s.TextChars, s.LinkChars, WallPhrase(s.Text))
			}
		})
	}
}

func TestStatsOfMatchesTextLength(t *testing.T) {
	for _, corpus := range []string{
		"",
		"<p>  Hello,\n\n  world  </p>",
		"<p>Grüße aus Köln</p><ul><li>日本語</li><li>Ελληνικά</li></ul>",
		`<p>See <a href="https://example.com/">the  docs</a>.</p>`,
		"<pre>a\tb\n  c</pre><p>&lt;tag&gt; &amp; more</p>",
		para("é", 2000),
	} {
		s := StatsOf(corpus)
		if s.TextChars != TextLength(corpus) {
			t.Errorf("StatsOf(%q).TextChars = %d, TextLength = %d", corpus, s.TextChars, TextLength(corpus))
		}
		if s.TextChars != utf8.RuneCountInString(s.Text) {
			t.Errorf("StatsOf(%q): TextChars %d does not match Text %q", corpus, s.TextChars, s.Text)
		}
	}

	if s := StatsOf(`<p>See <a href="https://example.com/">the  docs</a>.</p>`); s.LinkChars != 8 || s.TextChars != 13 {
		t.Errorf("link counts = %d of %d, want 8 of 13", s.LinkChars, s.TextChars)
	}
	if s := StatsOf(""); s.LinkShare() != 0 {
		t.Errorf("LinkShare of empty corpus = %v, want 0", s.LinkShare())
	}
}

func TestWallPhrase(t *testing.T) {
	for text, want := range map[string]string{
		"SUBSCRIBE TO UNLOCK this article":                      "subscribe to unlock",
		"Continue reading your article with a WSJ subscription": "continue reading your article",
		"See what's happening. Log in with username or email":   "log in with username or email",
		"Subscribe now for our newsletter":                      "",
		"An ordinary story about subscriptions":                 "",
	} {
		if got := WallPhrase(text); got != want {
			t.Errorf("WallPhrase(%q) = %q, want %q", text, got, want)
		}
	}
}
