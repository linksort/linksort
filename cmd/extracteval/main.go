// Command extracteval runs a fixed list of real URLs through each available
// page extractor and records what each one produced, so that extractors can
// be compared on the same pages. It is a development tool; nothing in the
// server depends on it.
//
//	go run ./cmd/extracteval -out /tmp/extract-eval
//	go run ./cmd/extracteval -extractors current,jina -only news-bbc,pdf-arxiv
//
// Extractors that need a key are skipped unless their key is set (see
// -list). "current" is the save path as it runs in the server (analyze.Do,
// with whatever analyzer keys are in the environment); run it with no keys
// set to see what a local install does.
//
// For each extractor it writes <out>/<extractor>.jsonl (one result per URL),
// the corpus of every page to <out>/corpus/<extractor>/<id>.html, and a
// Markdown summary of all extractors to <out>/summary.md.
package main

import (
	"bufio"
	"context"
	_ "embed"
	"encoding/json"
	"flag"
	"fmt"
	"log"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"sync"
	"time"
	"unicode/utf8"

	"github.com/linksort/linksort/analyze"
)

//go:embed urls.txt
var defaultURLs string

type target struct {
	ID       string `json:"id"`
	Category string `json:"category"`
	URL      string `json:"url"`
}

type result struct {
	Extractor   string  `json:"extractor"`
	ID          string  `json:"id"`
	Category    string  `json:"category"`
	URL         string  `json:"url"`
	OK          bool    `json:"ok"`
	Error       string  `json:"error,omitempty"`
	RateLimited bool    `json:"rateLimited,omitempty"`
	Source      string  `json:"source,omitempty"`
	LatencyMS   int64   `json:"latencyMs"`
	Title       string  `json:"title"`
	Description string  `json:"description"`
	Image       string  `json:"image"`
	Favicon     string  `json:"favicon"`
	Site        string  `json:"site"`
	IsArticle   bool    `json:"isArticle"`
	CorpusBytes int     `json:"corpusBytes"`
	TextChars   int     `json:"textChars"`
	LinkDensity float64 `json:"linkDensity"`
	Blocked     string  `json:"blocked,omitempty"`
	LooksMain   bool    `json:"looksMain"`
	Sample      string  `json:"sample"`
}

func main() {
	var (
		out      = flag.String("out", "extract-eval", "directory for results")
		names    = flag.String("extractors", "", "comma-separated extractors to run (default: all available)")
		only     = flag.String("only", "", "comma-separated URL ids to run (default: all)")
		urlsFile = flag.String("urls", "", "file of 'id<TAB>category<TAB>url' lines (default: the built-in list)")
		list     = flag.Bool("list", false, "list extractors and whether they can run, then exit")
		reassess = flag.Bool("reassess", false, "recompute the corpus checks from the saved results in -out, without fetching anything")
	)
	flag.Parse()

	if *reassess {
		if err := reassessDir(*out); err != nil {
			log.Fatal(err)
		}
		if err := writeSummary(*out); err != nil {
			log.Fatal(err)
		}
		return
	}

	all := candidates()
	if *list {
		for _, c := range all {
			status := "available"
			if c.unavailable != "" {
				status = "skipped: " + c.unavailable
			}
			fmt.Printf("%-14s %s\n", c.name, status)
		}
		return
	}

	targets, err := readTargets(*urlsFile, *only)
	if err != nil {
		log.Fatal(err)
	}

	selected := map[string]bool{}
	for _, n := range splitList(*names) {
		selected[n] = true
	}

	var run []candidate
	for _, c := range all {
		if len(selected) > 0 && !selected[c.name] {
			continue
		}
		if c.unavailable != "" {
			log.Printf("skipping %s: %s", c.name, c.unavailable)
			continue
		}
		run = append(run, c)
	}
	if len(run) == 0 {
		log.Fatal("no extractor to run")
	}

	if err := os.MkdirAll(*out, 0o755); err != nil {
		log.Fatal(err)
	}

	// Extractors run in parallel with each other; each one goes through
	// the URLs one at a time, at its own pace, to stay within anonymous
	// rate limits.
	var wg sync.WaitGroup
	for _, c := range run {
		wg.Add(1)
		go func(c candidate) {
			defer wg.Done()
			if err := runCandidate(c, targets, *out); err != nil {
				log.Printf("%s: %v", c.name, err)
			}
		}(c)
	}
	wg.Wait()

	if err := writeSummary(*out); err != nil {
		log.Fatal(err)
	}
	log.Printf("wrote %s", filepath.Join(*out, "summary.md"))
}

func runCandidate(c candidate, targets []target, out string) error {
	corpusDir := filepath.Join(out, "corpus", c.name)
	if err := os.MkdirAll(corpusDir, 0o755); err != nil {
		return err
	}

	f, err := os.Create(filepath.Join(out, c.name+".jsonl"))
	if err != nil {
		return err
	}
	defer f.Close()
	enc := json.NewEncoder(f)

	for i, t := range targets {
		if i > 0 && c.gap > 0 {
			time.Sleep(c.gap)
		}

		ctx, cancel := context.WithTimeout(context.Background(), 90*time.Second)
		start := time.Now()
		var page *analyze.Page
		var source string
		if c.extractWithSource != nil {
			page, source, err = c.extractWithSource(ctx, t.URL)
		} else {
			page, err = c.extract(ctx, t.URL)
		}
		latency := time.Since(start)
		cancel()

		r := result{Extractor: c.name, ID: t.ID, Category: t.Category, URL: t.URL, LatencyMS: latency.Milliseconds(), Source: source}
		if err != nil {
			r.Error = err.Error()
			r.RateLimited = isRateLimited(r.Error)
		} else {
			r.OK = true
			r.Title, r.Description, r.Image = page.Title, page.Description, page.Image
			r.Favicon, r.Site, r.IsArticle = page.Favicon, page.Site, page.IsArticle
			assess(&r, page.Content)
			if page.Content != "" {
				_ = os.WriteFile(filepath.Join(corpusDir, t.ID+".html"), []byte(page.Content), 0o644)
			}
		}

		log.Printf("%-12s %-18s ok=%-5v %6dms text=%-6d main=%-5v %s", c.name, t.ID, r.OK, r.LatencyMS, r.TextChars, r.LooksMain, firstLine(r.Error))
		if err := enc.Encode(r); err != nil {
			return err
		}
	}

	return nil
}

// blockedPhrases are what bot walls, consent walls and paywalls say instead
// of the page. A corpus that consists mostly of one of these is not content.
var blockedPhrases = []string{
	"just a moment", "enable javascript", "enable js", "access denied", "are you a robot",
	"verify you are human", "captcha", "attention required", "subscribe to continue",
	"please disable your ad blocker", "unusual traffic", "you have been blocked",
	"checking your browser", "javascript is not available", "something went wrong",
	// Paywalls and legal notices that stand in for the article.
	"subscribe to unlock", "continue reading your article", "try unlimited access",
	"only $1 for", "subscribe now", "data mine or scrape",
}

// assess records simple signs of whether a corpus is a page's main content:
// enough text, mostly not link text, and not a bot wall. Spot checks by a
// person are still needed; this only flags the obvious failures.
func assess(r *result, corpus string) {
	r.CorpusBytes = len(corpus)
	text := strings.Join(strings.Fields(analyze.PlainText(corpus)), " ")
	r.TextChars = len([]rune(text))

	if r.TextChars > 0 {
		r.LinkDensity = float64(linkTextChars(corpus)) / float64(r.TextChars)
	}

	lower := strings.ToLower(text)
	if r.TextChars < 3000 {
		for _, p := range blockedPhrases {
			if strings.Contains(lower, p) {
				r.Blocked = p
				break
			}
		}
	}
	if r.Blocked == "" {
		lt := strings.ToLower(r.Title)
		for _, p := range blockedPhrases {
			if strings.Contains(lt, p) {
				r.Blocked = "title: " + p
				break
			}
		}
	}

	// A binary body (a PDF fetched as if it were HTML) parses into text
	// that is long but is not prose.
	if r.Blocked == "" && looksBinary(text) {
		r.Blocked = "binary"
	}

	r.LooksMain = r.TextChars >= 500 && r.LinkDensity < 0.5 && r.Blocked == ""

	sample := text
	if len([]rune(sample)) > 300 {
		sample = string([]rune(sample)[:300])
	}
	r.Sample = sample
}

// looksBinary reports whether text is mostly not letters, digits, spaces
// and punctuation, or starts like a PDF.
func looksBinary(text string) bool {
	if strings.Contains(text, "%PDF-") || strings.Contains(text, "endobj") {
		return true
	}
	if text == "" {
		return false
	}
	odd, n := 0, 0
	for _, r := range text {
		n++
		if r == utf8.RuneError || (r < 32 && r != '\n' && r != '\t') || (r >= 0x7f && r < 0xa0) {
			odd++
		}
	}
	return odd*20 > n
}

func readTargets(file, only string) ([]target, error) {
	src := defaultURLs
	if file != "" {
		b, err := os.ReadFile(file)
		if err != nil {
			return nil, err
		}
		src = string(b)
	}

	want := map[string]bool{}
	for _, id := range splitList(only) {
		want[id] = true
	}

	var ts []target
	sc := bufio.NewScanner(strings.NewReader(src))
	for sc.Scan() {
		line := strings.TrimSpace(sc.Text())
		if line == "" || strings.HasPrefix(line, "#") {
			continue
		}
		parts := strings.Split(line, "\t")
		if len(parts) != 3 {
			return nil, fmt.Errorf("bad line %q", line)
		}
		if len(want) > 0 && !want[parts[0]] {
			continue
		}
		ts = append(ts, target{ID: parts[0], Category: parts[1], URL: parts[2]})
	}

	return ts, sc.Err()
}

// reassessDir reruns assess on every saved corpus in out.
func reassessDir(out string) error {
	files, err := filepath.Glob(filepath.Join(out, "*.jsonl"))
	if err != nil {
		return err
	}
	for _, fn := range files {
		b, err := os.ReadFile(fn)
		if err != nil {
			return err
		}
		var lines []string
		for _, line := range strings.Split(strings.TrimSpace(string(b)), "\n") {
			if line == "" {
				continue
			}
			var r result
			if err := json.Unmarshal([]byte(line), &r); err != nil {
				return err
			}
			if r.OK {
				corpus, _ := os.ReadFile(filepath.Join(out, "corpus", r.Extractor, r.ID+".html"))
				r.Blocked, r.LooksMain = "", false
				assess(&r, string(corpus))
			}
			nb, _ := json.Marshal(r)
			lines = append(lines, string(nb))
		}
		if err := os.WriteFile(fn, []byte(strings.Join(lines, "\n")+"\n"), 0o644); err != nil {
			return err
		}
	}
	return nil
}

func writeSummary(out string) error {
	files, err := filepath.Glob(filepath.Join(out, "*.jsonl"))
	if err != nil {
		return err
	}
	sort.Strings(files)

	byExtractor := map[string][]result{}
	var order []string
	for _, fn := range files {
		b, err := os.ReadFile(fn)
		if err != nil {
			return err
		}
		name := strings.TrimSuffix(filepath.Base(fn), ".jsonl")
		order = append(order, name)
		for _, line := range strings.Split(strings.TrimSpace(string(b)), "\n") {
			if line == "" {
				continue
			}
			var r result
			if err := json.Unmarshal([]byte(line), &r); err != nil {
				return err
			}
			byExtractor[name] = append(byExtractor[name], r)
		}
	}

	var sb strings.Builder
	sb.WriteString("# Extraction evaluation\n\n")
	sb.WriteString(fmt.Sprintf("Generated %s.\n\n", time.Now().UTC().Format(time.RFC3339)))
	sb.WriteString("## What each column measures\n\n")
	for _, name := range order {
		d, ok := descriptions[name]
		if !ok {
			d = "(no description)"
		}
		sb.WriteString(fmt.Sprintf("- **%s**: %s\n", name, d))
	}
	sb.WriteString("\n\"real title\" counts titles that are not empty, not a bot wall's (\"Just a moment...\") and not just the URL or a bare domain. ")
	sb.WriteString("\"failed: rate limit\" counts requests the provider refused for quota or rate (HTTP 429 or a keyless-limit message); those say nothing about extraction quality. \"failed: other\" counts real failures (the provider could not fetch or extract the page). The latency of a failed request is included in the percentiles.\n\n")
	sb.WriteString("## Totals\n\n")
	sb.WriteString("| extractor | URLs | ok | failed: rate limit | failed: other | title | real title | description | image | favicon | site | corpus looks like main content | median latency (ms) | p90 latency (ms) |\n")
	sb.WriteString("|---|---|---|---|---|---|---|---|---|---|---|---|---|---|\n")
	for _, name := range order {
		rs := byExtractor[name]
		var ok, rateLimited, failed, title, realTitle, desc, img, fav, site, main int
		var lat []int64
		for _, r := range rs {
			lat = append(lat, r.LatencyMS)
			if !r.OK {
				if r.RateLimited || isRateLimited(r.Error) {
					rateLimited++
				} else {
					failed++
				}
				continue
			}
			ok++
			title += b2i(r.Title != "")
			realTitle += b2i(isRealTitle(r))
			desc += b2i(r.Description != "")
			img += b2i(r.Image != "")
			fav += b2i(r.Favicon != "")
			site += b2i(r.Site != "")
			main += b2i(r.LooksMain)
		}
		sort.Slice(lat, func(i, j int) bool { return lat[i] < lat[j] })
		sb.WriteString(fmt.Sprintf("| %s | %d | %d | %d | %d | %d | %d | %d | %d | %d | %d | %d | %d | %d |\n",
			name, len(rs), ok, rateLimited, failed, title, realTitle, desc, img, fav, site, main, pct(lat, 50), pct(lat, 90)))
	}

	sb.WriteString("\n## Per category: corpus looks like main content / URLs (r = rate-limited requests)\n\n")
	var catOrder []string
	seenCat := map[string]bool{}
	for _, name := range order {
		for _, r := range byExtractor[name] {
			if !seenCat[r.Category] {
				seenCat[r.Category] = true
				catOrder = append(catOrder, r.Category)
			}
		}
	}
	sb.WriteString("| category |")
	for _, name := range order {
		sb.WriteString(" " + name + " |")
	}
	sb.WriteString("\n|---|" + strings.Repeat("---|", len(order)) + "\n")
	for _, cat := range catOrder {
		sb.WriteString("| " + cat + " |")
		for _, name := range order {
			var n, main, rl int
			for _, r := range byExtractor[name] {
				if r.Category != cat {
					continue
				}
				n++
				main += b2i(r.OK && r.LooksMain)
				rl += b2i(!r.OK && (r.RateLimited || isRateLimited(r.Error)))
			}
			cell := fmt.Sprintf(" %d/%d", main, n)
			if rl > 0 {
				cell += fmt.Sprintf(" (%dr)", rl)
			}
			sb.WriteString(cell + " |")
		}
		sb.WriteString("\n")
	}

	sb.WriteString("\n## Per URL: text characters in the corpus (* = looks like main content, x = failed, r = rate-limited, + = corpus from the provider after escalation)\n\n")
	sb.WriteString("| id | category |")
	for _, name := range order {
		sb.WriteString(" " + name + " |")
	}
	sb.WriteString("\n|---|---|" + strings.Repeat("---|", len(order)) + "\n")

	ids, cats := []string{}, map[string]string{}
	for _, name := range order {
		for _, r := range byExtractor[name] {
			if _, seen := cats[r.ID]; !seen {
				ids = append(ids, r.ID)
				cats[r.ID] = r.Category
			}
		}
	}
	for _, id := range ids {
		sb.WriteString(fmt.Sprintf("| %s | %s |", id, cats[id]))
		for _, name := range order {
			cell := " |"
			for _, r := range byExtractor[name] {
				if r.ID != id {
					continue
				}
				switch {
				case !r.OK && (r.RateLimited || isRateLimited(r.Error)):
					cell = " r |"
				case !r.OK:
					cell = " x |"
				case r.Source != "" && r.Source != "local" && !strings.HasPrefix(r.Source, "local;"):
					if r.LooksMain {
						cell = fmt.Sprintf(" +%d* |", r.TextChars)
					} else {
						cell = fmt.Sprintf(" +%d |", r.TextChars)
					}
				case r.LooksMain:
					cell = fmt.Sprintf(" %d* |", r.TextChars)
				default:
					cell = fmt.Sprintf(" %d |", r.TextChars)
				}
			}
			sb.WriteString(cell)
		}
		sb.WriteString("\n")
	}

	// Keep notes written by hand below the generated part.
	fn := filepath.Join(out, "summary.md")
	if old, err := os.ReadFile(fn); err == nil {
		if i := strings.Index(string(old), "\n"+notesHeading); i >= 0 {
			sb.WriteString(string(old[i:]))
		}
	}

	return os.WriteFile(fn, []byte(sb.String()), 0o644)
}

// descriptions say what each extractor's column measures.
var descriptions = map[string]string{
	"current":                "the save path (analyze.Client.Do) with no keys: Linksort fetches the page itself and runs go-readability. This is what a link stores today when no provider is configured. Built from the code in the run's branch.",
	"jina":                   "Jina Reader keyless, Markdown output (analyze/jina.go). Metadata and corpus both from Jina.",
	"jina-html":              "Jina Reader keyless, rendered HTML output, with Linksort's go-readability on it.",
	"tavily":                 "Tavily Extract keyless (harness-only adapter). Title/image/favicon from Tavily; no description.",
	"string":                 "String keyless through the production adapter (analyze/usestring.go): String fetches the page (rendering and unblocking as it sees fit) and returns the raw HTML; Linksort's own parser (PageFromHTML: go-htmlinfo + go-readability) extracts metadata and corpus from it. So where String receives the same HTML that Linksort's own fetch receives, this column equals current; it differs only where String gets a page Linksort's fetch does not (blocked, JS-only). PDFs are fetched a second time as Markdown (String extracts the text layer).",
	"contextdev":             "Context.dev keyless through the production adapter (analyze/contextdev.go): Context.dev fetches, renders and extracts; metadata from its metadata object, corpus from its main-content Markdown converted to Linksort's HTML whitelist.",
	"local-first-contextdev": "what the server does with EXTRACTION_PROVIDER=contextdev: the save (current) and then GatherCorpus, which re-fetches the page locally and asks Context.dev only if the local result is blocked, short, not HTML or failed. Corpus from Context.dev only where it was asked and succeeded (marked + per URL); metadata from the local save, replaced field by field by Context.dev's where it was asked and returned a value (as controller.CreateLink does for fields the user has not edited). Latency is the save plus GatherCorpus (which runs in the background in production).",
	"local-first-string":     "as local-first-contextdev, with EXTRACTION_PROVIDER=string.",
	"firecrawl":              "Firecrawl with FIRECRAWL_API_KEY (harness-only adapter).",
}

// isRateLimited reports whether an error is a provider refusing for quota
// or rate rather than failing to extract.
func isRateLimited(e string) bool {
	l := strings.ToLower(e)
	return strings.Contains(l, "status 429") || strings.Contains(l, "rate limit") ||
		strings.Contains(l, "rate_limited") || strings.Contains(l, "too many") || strings.Contains(l, "keyless limit")
}

func pct(sorted []int64, p int) int64 {
	if len(sorted) == 0 {
		return 0
	}
	i := (len(sorted) - 1) * p / 100
	return sorted[i]
}

func b2i(b bool) int {
	if b {
		return 1
	}
	return 0
}

func splitList(s string) []string {
	var out []string
	for _, p := range strings.Split(s, ",") {
		if p = strings.TrimSpace(p); p != "" {
			out = append(out, p)
		}
	}
	return out
}

func firstLine(s string) string {
	s, _, _ = strings.Cut(s, "\n")
	if len(s) > 160 {
		s = s[:160]
	}
	return s
}

// notesHeading starts the hand-written part of summary.md, which a rerun or
// -reassess keeps.
const notesHeading = "## Reading these results"

// isRealTitle reports whether r's title names the page: not empty, not a bot
// wall's, and not just the URL or a bare domain.
func isRealTitle(r result) bool {
	t := strings.TrimSpace(r.Title)
	if t == "" || t == r.URL || strings.HasPrefix(t, "http://") || strings.HasPrefix(t, "https://") {
		return false
	}
	if !strings.Contains(t, " ") && strings.Contains(t, ".") {
		return false
	}
	lt := strings.ToLower(t)
	for _, p := range blockedPhrases {
		if strings.Contains(lt, p) {
			return false
		}
	}

	return true
}
