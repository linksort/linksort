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

// A page of paragraphs next to an article element that is not its content.
// The article holds a long list, so on its own it yields more text than the
// paragraphs do.
func sidePage(around string) string {
	open, shut := "<"+around+">", "</"+around+">"

	return `<html><head><title>A note</title></head><body><div id="content">` +
		strings.Repeat("<p>The note itself is a few plain paragraphs, each long enough to be scored as text.</p>", 12) +
		`</div>` + open + `<article><h2>Elsewhere</h2><ul>` +
		strings.Repeat("<li>Another story from elsewhere on the site, which nobody saved this page to read.</li>", 60) +
		`</ul></article>` + shut + `</body></html>`
}

func TestApplyReadabilityLeavesArticleInSidebarAlone(t *testing.T) {
	for _, around := range []string{"aside", "nav", "footer"} {
		t.Run(around, func(t *testing.T) {
			text := PlainText(applyReadability(sidePage(around)))

			if !strings.Contains(text, "The note itself") {
				t.Errorf("content lacks the note: %.80q", text)
			}

			if strings.Contains(text, "Another story") {
				t.Errorf("content includes the %s: %.80q", around, text)
			}
		})
	}
}

// Outside a sidebar, the only article element wins when it yields more text.
// The long list is taken for the content here, which is the limit of the
// rule: nothing in the markup says the list is not what the page is about.
func TestApplyReadabilityTakesLongerSoleArticle(t *testing.T) {
	text := PlainText(applyReadability(sidePage("div")))

	if !strings.Contains(text, "Another story") {
		t.Errorf("content lacks the article: %.80q", text)
	}
}

func TestApplyReadabilityKeepsBodyOverShortArticle(t *testing.T) {
	page := `<html><head><title>A note</title></head><body><div id="content">` +
		strings.Repeat("<p>The note itself is a few plain paragraphs, each long enough to be scored as text.</p>", 60) +
		`</div><div><article><h3>Read next</h3><p>A two-line teaser for another post, cut off after a sentence or so…</p></article></div></body></html>`

	text := PlainText(applyReadability(page))

	if !strings.Contains(text, "The note itself") {
		t.Errorf("content lacks the note: %.80q", text)
	}

	if strings.Contains(text, "teaser for another post") {
		t.Errorf("content includes the teaser: %.80q", text)
	}
}

func TestApplyReadabilityIgnoresArticlesWhenThereAreSeveral(t *testing.T) {
	page := `<html><head><title>A note</title></head><body><div id="content">` +
		strings.Repeat("<p>The note itself is a few plain paragraphs, each long enough to be scored as text.</p>", 12) +
		`</div>` +
		strings.Repeat(`<article><ul>`+
			strings.Repeat("<li>Another story from elsewhere on the site, which nobody saved this page to read.</li>", 30)+
			`</ul></article>`, 2) +
		`</body></html>`

	text := PlainText(applyReadability(page))

	if !strings.Contains(text, "The note itself") {
		t.Errorf("content lacks the note: %.80q", text)
	}

	if strings.Contains(text, "Another story") {
		t.Errorf("content includes an article: %.80q", text)
	}
}
