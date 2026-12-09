package main

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"os"
	"strings"
	"time"

	"github.com/PuerkitoBio/goquery"

	"github.com/linksort/linksort/analyze"
)

type candidate struct {
	name        string
	unavailable string        // why it cannot run, if it cannot
	gap         time.Duration // pause between two requests
	extract     func(ctx context.Context, url string) (*analyze.Page, error)
	// extractWithSource, when set, is used instead of extract and also
	// says where the corpus came from.
	extractWithSource func(ctx context.Context, url string) (*analyze.Page, string, error)
}

// candidates lists every extractor the harness knows. The ones below
// "current" and "jina" exist only here, to compare vendors; the server
// uses only what analyze provides.
func candidates() []candidate {
	jinaKey := os.Getenv("JINA_API_KEY")
	// Without a key Jina allows 20 requests per minute per IP, shared by
	// both Jina candidates.
	jinaGap := 7 * time.Second
	if jinaKey != "" {
		jinaGap = 200 * time.Millisecond
	}

	// Keyless Context.dev allows 10 requests a minute, shared by both
	// Context.dev candidates, which run at the same time.
	contextDevGap := 13 * time.Second
	if os.Getenv("CONTEXT_DEV_API_KEY") != "" {
		contextDevGap = time.Second
	}
	contextDev, err := analyze.NewContextDev(analyze.ContextDevConfig{
		APIKey:  os.Getenv("CONTEXT_DEV_API_KEY"),
		ZDR:     os.Getenv("CONTEXTDEV_ZDR") == "1",
		Timeout: 45 * time.Second,
	})
	if err != nil {
		panic(err)
	}

	cs := []candidate{
		currentCandidate(),
		{
			name:    "jina",
			gap:     jinaGap,
			extract: analyze.NewJina(analyze.JinaConfig{APIKey: jinaKey, Timeout: 45 * time.Second}).Extract,
		},
		{
			name:    "jina-html",
			gap:     jinaGap,
			extract: analyze.NewJina(analyze.JinaConfig{APIKey: jinaKey, Timeout: 45 * time.Second, Format: "html"}).Extract,
		},
		{
			name:    "tavily",
			gap:     4 * time.Second,
			extract: tavily(os.Getenv("TAVILY_API_KEY")),
		},
		{
			// The production adapter (analyze/usestring.go). Keyless,
			// String allows 50 requests a day per address, so this one
			// is opt-in: EVAL_STRING=1.
			name:    "string",
			gap:     2 * time.Second,
			extract: analyze.NewString(analyze.StringConfig{APIKey: os.Getenv("STRING_API_KEY"), Timeout: 45 * time.Second}).Extract,
		},
		{
			// The production adapter (analyze/contextdev.go). Keyless,
			// Context.dev allows 10 requests a minute and 200 a day.
			name:    "contextdev",
			gap:     contextDevGap,
			extract: contextDev.Extract,
		},
		localFirstCandidate("local-first-contextdev", "contextdev", contextDevGap),
		localFirstCandidate("local-first-string", "string", 2*time.Second),
		{
			name:    "firecrawl",
			gap:     time.Second,
			extract: firecrawl(os.Getenv("FIRECRAWL_API_KEY")),
		},
	}

	for i := range cs {
		switch cs[i].name {
		case "string", "local-first-string":
			if os.Getenv("EVAL_STRING") == "" && os.Getenv("STRING_API_KEY") == "" {
				cs[i].unavailable = "keyless quota is 50/day; set EVAL_STRING=1 or STRING_API_KEY"
			}
		case "firecrawl":
			if os.Getenv("FIRECRAWL_API_KEY") == "" {
				cs[i].unavailable = "FIRECRAWL_API_KEY not set"
			}
		}
	}

	return cs
}

// localFirstCandidate is a save followed by GatherCorpus, as the server
// runs them with EXTRACTION_PROVIDER=provider: the page is extracted
// locally, and the provider is asked only when that falls short. Metadata
// always comes from the save; the corpus is the provider's when it was
// asked and succeeded.
func localFirstCandidate(name, provider string, gap time.Duration) candidate {
	os.Setenv("EXTRACTION_PROVIDER", provider)
	os.Setenv("EXTRACTION_TIMEOUT", "45s")
	c, err := analyze.New(context.Background(), nil)
	os.Unsetenv("EXTRACTION_PROVIDER")
	os.Unsetenv("EXTRACTION_TIMEOUT")
	if err != nil {
		return candidate{name: name, unavailable: err.Error()}
	}

	return candidate{
		name: name,
		gap:  gap,
		extractWithSource: func(ctx context.Context, u string) (*analyze.Page, string, error) {
			res, err := c.Do(ctx, &analyze.Request{URL: u})
			if err != nil {
				return nil, "", err
			}
			page := &analyze.Page{
				URL: res.URL, Title: res.Title, Description: res.Description, Site: res.Site,
				Image: res.Image, Favicon: res.Favicon, Content: res.Corpus, IsArticle: res.IsArticle,
			}
			source := "local"

			g, err := c.GatherCorpus(ctx, u)
			switch {
			case err != nil:
				// The link keeps what the save stored.
				source = "local; escalation failed: " + err.Error()
			case g.Corpus != "" && g.Corpus != res.Corpus:
				page.Content, page.IsArticle, source = g.Corpus, g.IsArticle, provider
				if g.FromProvider {
					// As controller.CreateLink does: provider details
					// replace the saved ones (nobody has edited them here).
					for _, f := range []struct {
						dst *string
						v   string
					}{
						{&page.Title, g.Title}, {&page.Description, g.Description},
						{&page.Image, g.Image}, {&page.Favicon, g.Favicon}, {&page.Site, g.Site},
					} {
						if f.v != "" {
							*f.dst = f.v
						}
					}
				}
			case g.Corpus != "":
				page.IsArticle = g.IsArticle
			}

			return page, source, nil
		},
	}
}

// currentCandidate is the save path as the server runs it.
func currentCandidate() candidate {
	c, err := analyze.New(context.Background(), nil)
	if err != nil {
		return candidate{name: "current", unavailable: err.Error()}
	}

	return candidate{
		name: "current",
		extract: func(ctx context.Context, u string) (*analyze.Page, error) {
			res, err := c.Do(ctx, &analyze.Request{URL: u})
			if err != nil {
				return nil, err
			}
			return &analyze.Page{
				URL: res.URL, Title: res.Title, Description: res.Description, Site: res.Site,
				Image: res.Image, Favicon: res.Favicon, Content: res.Corpus, IsArticle: res.IsArticle,
			}, nil
		},
	}
}

// tavily calls Tavily Extract (https://docs.tavily.com/documentation/api-reference/endpoint/extract).
// Without a key it uses Tavily's keyless access mode.
func tavily(key string) func(context.Context, string) (*analyze.Page, error) {
	return func(ctx context.Context, u string) (*analyze.Page, error) {
		body, _ := json.Marshal(map[string]any{
			"urls": []string{u}, "format": "markdown", "include_images": true, "include_favicon": true,
		})
		h := http.Header{"Content-Type": {"application/json"}}
		if key != "" {
			h.Set("Authorization", "Bearer "+key)
		} else {
			h.Set("X-Tavily-Access-Mode", "keyless")
		}

		raw, status, _, err := post(ctx, "https://api.tavily.com/extract", h, body)
		if err != nil {
			return nil, err
		}

		var tr struct {
			Results []struct {
				URL        string   `json:"url"`
				Title      string   `json:"title"`
				RawContent string   `json:"raw_content"`
				Images     []string `json:"images"`
				Favicon    string   `json:"favicon"`
			} `json:"results"`
			FailedResults []struct {
				Error string `json:"error"`
			} `json:"failed_results"`
		}
		if err := json.Unmarshal(raw, &tr); err != nil {
			return nil, fmt.Errorf("status %d: %s", status, snippet(raw))
		}
		if len(tr.Results) == 0 {
			if len(tr.FailedResults) > 0 {
				return nil, fmt.Errorf("status %d: failed: %s", status, tr.FailedResults[0].Error)
			}
			return nil, fmt.Errorf("status %d: no result: %s", status, snippet(raw))
		}

		r := tr.Results[0]
		p := &analyze.Page{URL: r.URL, Title: r.Title, Favicon: r.Favicon, Content: analyze.CorpusFromMarkdown(r.RawContent)}
		if len(r.Images) > 0 {
			p.Image = r.Images[0]
		}
		return p, nil
	}
}

// firecrawl calls Firecrawl's scrape endpoint (https://docs.firecrawl.dev/api-reference/endpoint/scrape).
func firecrawl(key string) func(context.Context, string) (*analyze.Page, error) {
	return func(ctx context.Context, u string) (*analyze.Page, error) {
		body, _ := json.Marshal(map[string]any{"url": u, "formats": []string{"markdown"}, "onlyMainContent": true})
		h := http.Header{"Content-Type": {"application/json"}, "Authorization": {"Bearer " + key}}

		raw, status, _, err := post(ctx, "https://api.firecrawl.dev/v2/scrape", h, body)
		if err != nil {
			return nil, err
		}

		var fr struct {
			Success bool   `json:"success"`
			Error   string `json:"error"`
			Data    struct {
				Markdown string `json:"markdown"`
				Metadata struct {
					Title       any    `json:"title"`
					Description any    `json:"description"`
					OGImage     any    `json:"ogImage"`
					OGSiteName  any    `json:"ogSiteName"`
					Favicon     any    `json:"favicon"`
					SourceURL   string `json:"sourceURL"`
					OGType      any    `json:"ogType"`
				} `json:"metadata"`
			} `json:"data"`
		}
		if err := json.Unmarshal(raw, &fr); err != nil || !fr.Success {
			return nil, fmt.Errorf("status %d: %s %s", status, fr.Error, snippet(raw))
		}
		m := fr.Data.Metadata
		return &analyze.Page{
			URL: m.SourceURL, Title: anyStr(m.Title), Description: anyStr(m.Description),
			Image: anyStr(m.OGImage), Site: anyStr(m.OGSiteName), Favicon: anyStr(m.Favicon),
			Content: analyze.CorpusFromMarkdown(fr.Data.Markdown), IsArticle: anyStr(m.OGType) == "article",
		}, nil
	}
}

func post(ctx context.Context, endpoint string, h http.Header, body []byte) ([]byte, int, http.Header, error) {
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, endpoint, bytes.NewReader(body))
	if err != nil {
		return nil, 0, nil, err
	}
	req.Header = h

	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		return nil, 0, nil, err
	}
	defer resp.Body.Close()

	raw, err := io.ReadAll(io.LimitReader(resp.Body, 16<<20))
	return raw, resp.StatusCode, resp.Header, err
}

// linkTextChars counts the characters of text inside links.
func linkTextChars(fragment string) int {
	d, err := goquery.NewDocumentFromReader(strings.NewReader(fragment))
	if err != nil {
		return 0
	}
	n := 0
	d.Find("a").Each(func(_ int, s *goquery.Selection) {
		n += len([]rune(strings.Join(strings.Fields(s.Text()), " ")))
	})
	return n
}

func anyStr(v any) string {
	switch t := v.(type) {
	case string:
		return t
	case []any:
		if len(t) > 0 {
			s, _ := t[0].(string)
			return s
		}
	}
	return ""
}

func snippet(b []byte) string {
	s := strings.Join(strings.Fields(string(b)), " ")
	if len(s) > 200 {
		s = s[:200]
	}
	return s
}

func getNonEmpty(v ...string) string {
	for _, s := range v {
		if s != "" {
			return s
		}
	}
	return ""
}
