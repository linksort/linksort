package analyze

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"sort"
	"strconv"
	"strings"
	"time"
)

// Jina Reader (https://jina.ai/reader/) fetches a page in a headless browser,
// extracts its main content and returns it as Markdown together with the
// page's metadata. It works without a key at 20 requests per minute per IP;
// a key raises that to 500 and is billed per output token.
//
// Request and response shapes: https://jina.ai/reader/ (the "JSON Response",
// "DNT", "X-Retain-Images", "X-Max-Tokens" and "X-Return-Format" options)
// and https://github.com/jina-ai/reader (README "Using r.jina.ai" headers and
// "JSON mode"; src/dto/crawler-options.ts for the DNT header). The error shape ({"data":null,"code":403,
// "name":"...","message":"..."}) was observed from the live API; see
// jina_test.go.

const (
	jinaEndpoint = "https://r.jina.ai/"
	// About MaxCorpusLength bytes of Markdown at roughly four bytes per token.
	jinaMaxTokens = 125000
)

type JinaConfig struct {
	// APIKey is optional. Without one, Jina applies its anonymous rate
	// limit and may refuse domains it has seen abused anonymously.
	APIKey string
	// Timeout bounds the whole call. Jina is told to give up loading the
	// page a little earlier so that it can still answer.
	Timeout time.Duration
	// Format is "markdown" (the default: Jina extracts the main content)
	// or "html" (Jina returns the rendered page and applyReadability
	// extracts the main content, as for pages fetched locally).
	Format string
	// Endpoint overrides jinaEndpoint, for tests.
	Endpoint string
	// HTTPClient overrides the client built from Timeout, for tests.
	HTTPClient *http.Client
}

type jina struct {
	cfg    JinaConfig
	client *http.Client
}

func NewJina(cfg JinaConfig) Extractor {
	if cfg.Timeout <= 0 {
		cfg.Timeout = defaultExtractorTimeout
	}
	if cfg.Endpoint == "" {
		cfg.Endpoint = jinaEndpoint
	}

	client := cfg.HTTPClient
	if client == nil {
		client = newBoundedClient(cfg.Timeout)
	}

	return &jina{cfg: cfg, client: client}
}

func (j *jina) Name() string {
	if j.cfg.Format == "html" {
		return "jina-html"
	}

	return "jina"
}

func (j *jina) Extract(ctx context.Context, pageURL string) (*Page, error) {
	ctx, cancel := context.WithTimeout(ctx, j.cfg.Timeout)
	defer cancel()

	body, err := json.Marshal(map[string]string{"url": pageURL})
	if err != nil {
		return nil, fmt.Errorf("jina: failed to encode request: %w", err)
	}

	req, err := http.NewRequestWithContext(ctx, http.MethodPost, j.cfg.Endpoint, bytes.NewReader(body))
	if err != nil {
		return nil, fmt.Errorf("jina: failed to create request: %w", err)
	}

	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("Accept", "application/json")
	// Neither cache nor log the request: links can be private.
	req.Header.Set("DNT", "1")
	// Images are not part of a corpus, so do not pay for them.
	req.Header.Set("X-Retain-Images", "none")
	// Cap the output (and so the cost) near MaxCorpusLength. Jina
	// truncates rather than fails. X-Timeout is deliberately not sent: it
	// makes Jina wait for network idle on every page.
	req.Header.Set("X-Max-Tokens", strconv.Itoa(jinaMaxTokens))
	if j.cfg.Format == "html" {
		req.Header.Set("X-Return-Format", "html")
	}
	if j.cfg.APIKey != "" {
		req.Header.Set("Authorization", "Bearer "+j.cfg.APIKey)
	}

	resp, err := j.client.Do(req)
	if err != nil {
		return nil, fmt.Errorf("jina: request failed: %w", redactURLError(err))
	}
	defer resp.Body.Close()

	raw, err := readLimited(resp.Body, maxExtractorResponseBytes)
	if err != nil {
		return nil, fmt.Errorf("jina: failed to read response: %w", err)
	}

	var jr jinaResponse
	if err := json.Unmarshal(raw, &jr); err != nil {
		return nil, fmt.Errorf("jina: status %d, undecodable response: %w", resp.StatusCode, err)
	}

	if resp.StatusCode != http.StatusOK || jr.Data == nil {
		// Jina's error names and messages describe the target page or
		// the rate limit; they never echo the key.
		return nil, fmt.Errorf("jina: status %d: %s: %s", resp.StatusCode, jr.Name, truncate(jr.Message, 200))
	}

	d := jr.Data
	var content string
	if j.cfg.Format == "html" {
		content = CorpusFromHTML(applyReadability(d.HTML))
	} else {
		content = CorpusFromMarkdown(d.Content)
	}
	if content == "" {
		return nil, fmt.Errorf("jina: %w", errNoContent)
	}

	meta := d.Metadata

	return &Page{
		URL:         getNonZeroString(d.URL, pageURL),
		Title:       strings.TrimSpace(getNonZeroString(d.Title, meta.str("og:title"))),
		Description: strings.TrimSpace(getNonZeroString(d.Description, meta.str("og:description"), meta.str("description"))),
		Site:        meta.str("og:site_name"),
		Image:       httpsOnly(getNonZeroString(meta.str("og:image"), meta.str("twitter:image"))),
		Favicon:     httpsOnly(d.External.bestIcon()),
		Content:     content,
		IsArticle:   meta.str("og:type") == "article",
	}, nil
}

type jinaResponse struct {
	Code    int       `json:"code"`
	Name    string    `json:"name"`
	Message string    `json:"message"`
	Data    *jinaData `json:"data"`
}

type jinaData struct {
	Title       string       `json:"title"`
	Description string       `json:"description"`
	URL         string       `json:"url"`
	Content     string       `json:"content"`
	HTML        string       `json:"html"`
	Metadata    metaMap      `json:"metadata"`
	External    jinaExternal `json:"external"`
}

// metaMap holds values that are a string or a list of strings, such as a
// page's <meta> tags (a tag that appears more than once comes as a list).
type metaMap map[string]json.RawMessage

func (m metaMap) str(key string) string {
	raw, ok := m[key]
	if !ok {
		return ""
	}

	var s string
	if err := json.Unmarshal(raw, &s); err == nil {
		return s
	}

	var ss []string
	if err := json.Unmarshal(raw, &ss); err == nil && len(ss) > 0 {
		return ss[0]
	}

	return ""
}

// jinaExternal holds the page's <link> tags by rel, then by href.
type jinaExternal struct {
	Icon           map[string]struct{ Sizes string } `json:"icon"`
	AppleTouchIcon map[string]struct{ Sizes string } `json:"apple-touch-icon"`
}

// bestIcon picks the smallest icon of at least 32 pixels, falling back to
// the largest, so that the choice does not depend on map order.
func (e jinaExternal) bestIcon() string {
	type icon struct {
		href string
		size int
	}

	var icons []icon
	for _, set := range []map[string]struct{ Sizes string }{e.Icon, e.AppleTouchIcon} {
		for href, attrs := range set {
			size := 0
			if w, _, ok := strings.Cut(strings.ToLower(attrs.Sizes), "x"); ok {
				size, _ = strconv.Atoi(w)
			}
			icons = append(icons, icon{href, size})
		}
		if len(icons) > 0 {
			break
		}
	}
	if len(icons) == 0 {
		return ""
	}

	sort.Slice(icons, func(a, b int) bool {
		ia, ib := icons[a], icons[b]
		if (ia.size >= 32) != (ib.size >= 32) {
			return ia.size >= 32
		}
		if ia.size >= 32 && ia.size != ib.size {
			return ia.size < ib.size
		}
		if ia.size != ib.size {
			return ia.size > ib.size
		}
		return ia.href < ib.href
	})

	return icons[0].href
}

func httpsOnly(u string) string {
	if strings.HasPrefix(u, "https://") {
		return u
	}

	return ""
}

func truncate(s string, n int) string {
	if len(s) <= n {
		return s
	}

	return s[:n] + "..."
}
