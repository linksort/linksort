package analyze

import (
	"strings"
	"testing"
	"unicode/utf8"
)

func TestCorpusFromMarkdown(t *testing.T) {
	md := "# Title\n\nIntro with **bold**, _em_ and `code`.\n\n## Section\n\n" +
		"> quoted\n\n```go\nfmt.Println(1)\n```\n\n1. one\n2. two\n\n" +
		"![an image](https://e.com/i.png)\n\n[ok](https://e.com/) [bad](javascript:alert(1)) [rel](/x)\n\n" +
		"<iframe src=\"https://evil\"></iframe><img src=x onerror=alert(1)>\n\n| a | b |\n|---|---|\n| 1 | 2 |\n"

	got := CorpusFromMarkdown(md)

	for _, want := range []string{
		"<p>Intro with <strong>bold</strong>, <em>em</em> and <code>code</code>.</p>",
		"<h2>Section</h2>",
		"<blockquote>",
		"<pre><code>fmt.Println(1)",
		"<ol>",
		`<a href="https://e.com/">ok</a>`,
	} {
		if !strings.Contains(got, want) {
			t.Errorf("missing %q in\n%s", want, got)
		}
	}
	for _, bad := range []string{"<h1", "Title</h1>", "<img", "<iframe", "javascript:", "onerror", `href="/x"`, "<table", "id="} {
		if strings.Contains(got, bad) {
			t.Errorf("contains %q:\n%s", bad, got)
		}
	}
	// The text of dropped elements stays.
	if !strings.Contains(got, "rel") {
		t.Errorf("dropped the text of a relative link:\n%s", got)
	}
}

func TestCorpusFromHTMLStripsDocumentWrapper(t *testing.T) {
	got := CorpusFromHTML("<html><head><title>x</title></head><body><h1>T</h1><p>Body.</p><nav>menu</nav><figure>cap</figure></body></html>")
	if got != "<p>Body.</p>" {
		t.Errorf("got %q", got)
	}
}

func TestCorpusFromHTMLEmpty(t *testing.T) {
	for _, in := range []string{"", "   ", "<div></div>", "<script>alert(1)</script>"} {
		if got := CorpusFromHTML(in); got != "" {
			t.Errorf("CorpusFromHTML(%q) = %q, want empty", in, got)
		}
	}
}

func TestCorpusIsCutOnBlockBoundary(t *testing.T) {
	para := "<p>" + strings.Repeat("word ", 199) + "word</p>"
	got := CorpusFromHTML(strings.Repeat(para, MaxCorpusLength/len(para)+10))

	if len(got) > MaxCorpusLength {
		t.Fatalf("len = %d, want at most %d", len(got), MaxCorpusLength)
	}
	if !strings.HasSuffix(got, "</p>") {
		t.Errorf("does not end on a block boundary: %q", got[len(got)-20:])
	}
}

func TestTruncateCorpusWithoutBoundaryKeepsUTF8(t *testing.T) {
	got := truncateCorpus(strings.Repeat("é", 100), 51)
	if !utf8.ValidString(got) || len(got) > 51 {
		t.Errorf("got %q (%d bytes)", got, len(got))
	}
}

func TestTextLength(t *testing.T) {
	if n := TextLength("<p>Hello  <a href=\"https://e.com\">world</a></p>\n<p>!</p>"); n != len("Hello world!") && n != len("Hello world !") {
		t.Errorf("TextLength = %d", n)
	}
}
