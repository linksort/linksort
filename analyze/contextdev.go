package analyze

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"strings"
	"time"
)

// Context.dev (https://www.context.dev) fetches a page, renders it when it
// needs JavaScript, gets past most bot protection, reads PDFs and other
// documents, and returns the main content as Markdown together with the
// page's metadata, in one call that costs one credit.
//
// Request and response shapes:
//   - https://docs.context.dev/api-reference/web-scraping/scrape.md (the
//     ScrapeRequest, ScrapeResponse, ScrapeMetadata, CacheMetadata,
//     ScrapeTimeout and ErrorResponse schemas)
//   - https://docs.context.dev/scrape/page-metadata (the metadata object)
//   - https://docs.context.dev/keyless.md (what works without a key)
//   - https://www.context.dev/zero-data-retention ("Successful responses
//     include the X-Context-ZDR: true header. Scrape also returns
//     cache_metadata.status set to \"zdr\".")
//
// Context.dev's privacy policy (https://www.context.dev/privacy) allows it
// to use the content of API requests made without zero data retention to
// improve its services, including to train models. Zero data retention is
// turned on per organization by Context.dev support; a request asking for it
// from an organization without it is refused with 403 ZDR_NOT_ENABLED.

const contextDevEndpoint = "https://api.context.dev/v1/web/scrape"

type ContextDevConfig struct {
	// APIKey is optional: basic Markdown scrapes work without one, at a
	// low rate limit that is meant for trying the API.
	APIKey string
	// ZDR asks for zero data retention on every request and rejects any
	// response that does not confirm it. It needs an APIKey.
	ZDR bool
	// Timeout bounds the whole call.
	Timeout time.Duration
	// Endpoint overrides contextDevEndpoint, for tests.
	Endpoint string
	// HTTPClient overrides the client built from Timeout, for tests.
	HTTPClient *http.Client
}

type contextDev struct {
	cfg    ContextDevConfig
	client *http.Client
}

var errZDRNotConfirmed = errors.New("zero data retention was requested but the response does not confirm it")

func NewContextDev(cfg ContextDevConfig) (Extractor, error) {
	if cfg.ZDR && cfg.APIKey == "" {
		return nil, errors.New("contextdev: zero data retention needs an API key")
	}
	if cfg.Timeout <= 0 {
		cfg.Timeout = defaultExtractorTimeout
	}
	if cfg.Endpoint == "" {
		cfg.Endpoint = contextDevEndpoint
	}

	client := cfg.HTTPClient
	if client == nil {
		client = newBoundedClient(cfg.Timeout)
	}

	return &contextDev{cfg: cfg, client: client}, nil
}

func (c *contextDev) Name() string { return "contextdev" }

type contextDevRequest struct {
	URL          string                 `json:"url"`
	Formats      map[string]bool        `json:"formats"`
	SharedParams map[string]bool        `json:"sharedParams"`
	TimeoutOpts  *contextDevTimeoutOpts `json:"timeoutOpts,omitempty"`
	ZDR          string                 `json:"zdr,omitempty"`
}

type contextDevTimeoutOpts struct {
	Milliseconds int64  `json:"milliseconds"`
	Behavior     string `json:"behavior"`
}

func (c *contextDev) Extract(ctx context.Context, pageURL string) (*Page, error) {
	ctx, cancel := context.WithTimeout(ctx, c.cfg.Timeout)
	defer cancel()

	creq := contextDevRequest{
		URL:     pageURL,
		Formats: map[string]bool{"markdown": true},
		// Navigation, headers, footers and sidebars are not content.
		SharedParams: map[string]bool{"mainContentOnly": true},
	}
	headers := map[string]string{}
	if c.cfg.APIKey != "" {
		headers["Authorization"] = "Bearer " + c.cfg.APIKey
		// Ask Context.dev to stop a little before our own deadline so
		// that it answers with an error rather than being cut off.
		// Keyless requests may only use basic options, so this is only
		// sent with a key.
		// The API accepts at most 300000 ms.
		if ms := min((c.cfg.Timeout - 2*time.Second).Milliseconds(), 300000); ms >= 5000 {
			creq.TimeoutOpts = &contextDevTimeoutOpts{Milliseconds: ms, Behavior: "fail"}
		}
	}
	if c.cfg.ZDR {
		creq.ZDR = "enabled"
	}

	raw, respHeader, status, err := postJSON(ctx, c.client, c.cfg.Endpoint, headers, creq)
	if err != nil {
		return nil, fmt.Errorf("contextdev: %w", err)
	}

	if status != http.StatusOK {
		var er contextDevError
		_ = json.Unmarshal(raw, &er)
		// error_code and message describe the request or the page;
		// they never echo the key.
		return nil, fmt.Errorf("contextdev: status %d: %s: %s", status, er.ErrorCode, truncate(er.message(), 200))
	}

	var cr contextDevResponse
	if err := json.Unmarshal(raw, &cr); err != nil {
		return nil, fmt.Errorf("contextdev: undecodable response: %w", err)
	}

	if c.cfg.ZDR && (respHeader.Get("X-Context-ZDR") != "true" || cr.CacheMetadata.Status != "zdr") {
		// The page was fetched without zero data retention, or we
		// cannot tell. Do not use it, and do not quietly carry on as if
		// that were acceptable.
		return nil, fmt.Errorf("contextdev: %w (X-Context-ZDR %q, cache status %q)",
			errZDRNotConfirmed, respHeader.Get("X-Context-ZDR"), cr.CacheMetadata.Status)
	}

	md := cr.Markdown
	if md.Success == nil || !*md.Success {
		return nil, fmt.Errorf("contextdev: markdown failed: %s: %s", md.ErrorCode, truncate(md.Message, 200))
	}

	content := CorpusFromMarkdown(md.Data)
	if content == "" {
		return nil, fmt.Errorf("contextdev: %w", errNoContent)
	}

	meta := cr.Metadata

	return &Page{
		URL:         getNonZeroString(meta.CanonicalURL, cr.URL, pageURL),
		Title:       strings.TrimSpace(meta.Title),
		Description: strings.TrimSpace(meta.Description),
		Site:        strings.TrimSpace(meta.SiteName),
		Image:       httpsOnly(meta.Image),
		Favicon:     httpsOnly(meta.Favicon),
		Content:     content,
		IsArticle:   meta.isArticle(),
	}, nil
}

type contextDevResponse struct {
	URL           string             `json:"url"`
	Markdown      contextDevOutput   `json:"markdown"`
	Metadata      contextDevMetadata `json:"metadata"`
	CacheMetadata struct {
		Status string `json:"status"`
	} `json:"cache_metadata"`
}

type contextDevOutput struct {
	Requested bool   `json:"requested"`
	Success   *bool  `json:"success"`
	Data      string `json:"data"`
	ErrorCode string `json:"error_code"`
	Message   string `json:"message"`
}

type contextDevMetadata struct {
	Title        string                     `json:"title"`
	Description  string                     `json:"description"`
	CanonicalURL string                     `json:"canonicalUrl"`
	SiteName     string                     `json:"siteName"`
	Image        string                     `json:"image"`
	Favicon      string                     `json:"favicon"`
	OpenGraph    map[string]json.RawMessage `json:"openGraph"`
	JSONLD       []map[string]any           `json:"jsonLd"`
}

// articleTypes are the schema.org types that mark a page as an article.
var articleTypes = map[string]bool{
	"Article": true, "NewsArticle": true, "BlogPosting": true, "TechArticle": true,
	"ScholarlyArticle": true, "Report": true, "ReportageNewsArticle": true,
	"AnalysisNewsArticle": true, "OpinionNewsArticle": true,
}

// isArticle reports whether the page says it is an article, through Open
// Graph or JSON-LD.
func (m contextDevMetadata) isArticle() bool {
	if metaMap(m.OpenGraph).str("type") == "article" {
		return true
	}

	for _, block := range m.JSONLD {
		if jsonLDIsArticle(block) {
			return true
		}
	}

	return false
}

// jsonLDIsArticle reports whether a JSON-LD block, or any node in its
// @graph, has an article type.
func jsonLDIsArticle(block map[string]any) bool {
	var types []any
	switch t := block["@type"].(type) {
	case string:
		types = []any{t}
	case []any:
		types = t
	}
	for _, t := range types {
		if s, ok := t.(string); ok && articleTypes[s] {
			return true
		}
	}

	graph, _ := block["@graph"].([]any)
	for _, node := range graph {
		if n, ok := node.(map[string]any); ok && jsonLDIsArticle(n) {
			return true
		}
	}

	return false
}

type contextDevError struct {
	ErrorCode string          `json:"error_code"`
	Message   json.RawMessage `json:"message"`
}

// message returns the error's message, which is a string or, for an invalid
// request, a list of validation issues.
func (e contextDevError) message() string {
	var s string
	if err := json.Unmarshal(e.Message, &s); err == nil {
		return s
	}

	return string(e.Message)
}
