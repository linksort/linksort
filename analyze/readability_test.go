package analyze

import (
	"os"
	"strings"
	"testing"
)

// testdata/list-post.html is https://linksort.com/blog/public-api-etc/ with
// its scripts, styles and data attributes removed. The post is one sentence,
// a three-item list and a sign-off, followed by two teasers for other posts
// and the site footer.
func TestApplyReadabilityKeepsPostMadeOfList(t *testing.T) {
	fixture, err := os.ReadFile("testdata/list-post.html")
	if err != nil {
		t.Fatal(err)
	}

	page := string(fixture)
	content := applyReadability(page)
	text := PlainText(content)

	for _, want := range []string{
		"A few things have been updated lately.",
		"Public API:",
		"Download Your Data:",
		"Visual Tweaks:",
		"Thanks for using Linksort!",
	} {
		if !strings.Contains(text, want) {
			t.Errorf("content lacks %q", want)
		}
	}

	for _, other := range []string{
		"beautiful new reader view",
		"Safai extension",
		"Copyright",
	} {
		if strings.Contains(text, other) {
			t.Errorf("content includes %q from outside the post", other)
		}
	}

	// The same page must give the same content every time.
	for i := 0; i < 50; i++ {
		if again := applyReadability(page); again != content {
			t.Fatalf("run %d gave different content:\n%q\nfirst run:\n%q", i+2, PlainText(again), text)
		}
	}
}

const (
	noteParagraph = "<p>The note itself is a plain paragraph, long enough to be scored as text by the library.</p>"
	otherItem     = "<li>Another story from elsewhere on the site, which nobody saved this page to read.</li>"
)

// sidePage is a page with a note and, next to it, an article
// holding a long list. The list yields more text than the note. The format
// says where the article sits, with %s standing for the article.
func sidePage(format string) string {
	article := `<article><h2>Elsewhere</h2><ul>` + strings.Repeat(otherItem, 60) + `</ul></article>`

	return `<html><head><title>A note</title></head><body>` +
		strings.Replace(format, "%s", article, 1) +
		`</body></html>`
}

func note(paragraphs int) string {
	return `<div id="content">` + strings.Repeat(noteParagraph, paragraphs) + `</div>`
}

func assertNoteOnly(t *testing.T, page string) {
	t.Helper()

	text := PlainText(applyReadability(page))

	if !strings.Contains(text, "The note itself") {
		t.Errorf("content lacks the note: %.80q", text)
	}

	if strings.Contains(text, "Another story") {
		t.Errorf("content includes the article: %.80q", text)
	}
}

// One paragraph is too little text to keep, so these pages reach the second
// pass. Each places its only article where a page does not put its content.
func TestApplyReadabilityLeavesArticleThatIsNotContent(t *testing.T) {
	for name, format := range map[string]string{
		"aside":               note(1) + `<aside>%s</aside>`,
		"nav":                 note(1) + `<nav>%s</nav>`,
		"footer":              note(1) + `<footer>%s</footer>`,
		"complementary role":  note(1) + `<div role="complementary">%s</div>`,
		"navigation role":     note(1) + `<div role="navigation">%s</div>`,
		"contentinfo role":    note(1) + `<div role="contentinfo">%s</div>`,
		"template":            note(1) + `<template>%s</template>`,
		"hidden":              note(1) + `<div hidden>%s</div>`,
		"aria-hidden":         note(1) + `<div aria-hidden="true">%s</div>`,
		"display none":        note(1) + `<div style="display:none">%s</div>`,
		"display none spaced": note(1) + `<div style="color: red; display: none">%s</div>`,
		"display none loose":  note(1) + `<div style="display : none ;">%s</div>`,
		"display none tabbed": note(1) + "<div style=\"display\t:\n none\">%s</div>",
		"display none upper":  note(1) + `<div style="DISPLAY:NONE">%s</div>`,
		"display none marked": note(1) + `<div style="display:none !important">%s</div>`,
		"display none last":   note(1) + `<div style="display:block;display:none">%s</div>`,
		"display none above":  note(1) + `<div style="display:none"><section><div>%s</div></section></div>`,
		"outside main":        `<main>` + note(1) + `</main>%s`,
		"outside main role":   `<div role="main">` + note(1) + `</div><div>%s</div>`,
	} {
		t.Run(name, func(t *testing.T) {
			assertNoteOnly(t, sidePage(format))
		})
	}
}

// Text long enough to keep is never replaced, whatever sits beside it.
func TestApplyReadabilityKeepsSubstantialBody(t *testing.T) {
	assertNoteOnly(t, sidePage(note(8)+`<div>%s</div>`))
	assertNoteOnly(t, sidePage(`<main>`+note(8)+`<div>%s</div></main>`))
}

// With too little text elsewhere and nothing in the markup against it, the
// page's only article is read. This is the list post in miniature. It is also
// the limit of the rule: an unmarked article that is not the content wins
// over a body shorter than minLocalTextLength.
func TestApplyReadabilityTakesSoleArticleOverShortText(t *testing.T) {
	for name, format := range map[string]string{
		"no main region":   note(1) + `<div>%s</div>`,
		"inside main":      `<main>` + note(1) + `<div>%s</div></main>`,
		"display block":    note(1) + `<div style="display : block">%s</div>`,
		"display restored": note(1) + `<div style="display:none;display:block">%s</div>`,
		"other property":   note(1) + `<div style="--display:none; color: red">%s</div>`,
	} {
		t.Run(name, func(t *testing.T) {
			text := PlainText(applyReadability(sidePage(format)))

			if !strings.Contains(text, "Another story") {
				t.Errorf("content lacks the article: %.80q", text)
			}
		})
	}
}

func TestApplyReadabilityLeavesArticleHiddenByItsOwnStyle(t *testing.T) {
	page := sidePage(note(1) + `<div>%s</div>`)
	hidden := strings.Replace(page, "<article>", `<article style="Display : None">`, 1)

	if hidden == page {
		t.Fatal("the page has no article to hide")
	}

	assertNoteOnly(t, hidden)
}

func TestApplyReadabilityIgnoresArticlesWhenThereAreSeveral(t *testing.T) {
	list := `<article><ul>` + strings.Repeat(otherItem, 30) + `</ul></article>`
	page := `<html><head><title>A note</title></head><body>` + note(1) + list + list + `</body></html>`

	assertNoteOnly(t, page)
}
