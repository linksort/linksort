package analyze

import (
	"context"
	"encoding/json"
	"fmt"
	"mime"
	"net/http"
	"time"
)

// String (https://usestring.ai) fetches a page for us: it decides from the
// URL whether to render it in a browser, which proxies to use and whether to
// solve a CAPTCHA, and gets past most bot protection. It returns the page as
// it is, without normalized metadata, so we parse the HTML ourselves
// (PageFromHTML) exactly as we do for pages we fetch. PDFs are asked for
// again as Markdown, in which String returns their text.
//
// Request and response shapes:
//   - https://docs.usestring.ai/api-reference/fetch (request body; the JSON
//     envelope {statusCode, headers, data, finalUrl}; status codes)
//   - https://docs.usestring.ai/fetch/response-formats (json and markdown
//     formats; the x-pdf-extraction and x-status-code headers)
//   - https://docs.usestring.ai/api-reference/errors (ErrorResponse)
//   - https://docs.usestring.ai/get-started/authentication (Bearer key;
//     without a key only url, format and executeJS may be sent, at 50
//     requests a day per address)

const stringEndpoint = "https://request.usestring.ai/v1/fetch"

type StringConfig struct {
	// APIKey is optional: without one String allows 50 requests a day
	// per address.
	APIKey string
	// Timeout bounds each call.
	Timeout time.Duration
	// Endpoint overrides stringEndpoint, for tests.
	Endpoint string
	// HTTPClient overrides the client built from Timeout, for tests.
	HTTPClient *http.Client
}

type stringFetcher struct {
	cfg    StringConfig
	client *http.Client
}

func NewString(cfg StringConfig) Extractor {
	if cfg.Timeout <= 0 {
		cfg.Timeout = defaultExtractorTimeout
	}
	if cfg.Endpoint == "" {
		cfg.Endpoint = stringEndpoint
	}

	client := cfg.HTTPClient
	if client == nil {
		client = newBoundedClient(cfg.Timeout)
	}

	return &stringFetcher{cfg: cfg, client: client}
}

func (s *stringFetcher) Name() string { return "string" }

type stringEnvelope struct {
	StatusCode int `json:"statusCode"`
	// Headers are documented as lists of values but arrive as single
	// strings (seen live); metaMap reads either.
	Headers  metaMap         `json:"headers"`
	Data     json.RawMessage `json:"data"`
	FinalURL string          `json:"finalUrl"`
}

func (s *stringFetcher) Extract(ctx context.Context, pageURL string) (*Page, error) {
	// One deadline for the whole call, PDF refetch included.
	ctx, cancel := context.WithTimeout(ctx, s.cfg.Timeout)
	defer cancel()

	raw, _, err := s.fetch(ctx, pageURL, "json")
	if err != nil {
		return nil, err
	}

	var env stringEnvelope
	if err := json.Unmarshal(raw, &env); err != nil {
		return nil, fmt.Errorf("string: undecodable response: %w", err)
	}

	// String answers 200 for whatever the destination said; its own
	// status is in the envelope.
	if env.StatusCode >= 400 {
		return nil, fmt.Errorf("string: the page answered with status %d", env.StatusCode)
	}

	finalURL := getNonZeroString(env.FinalURL, pageURL)
	contentType := ""
	for k := range env.Headers {
		if http.CanonicalHeaderKey(k) == "Content-Type" {
			contentType = env.Headers.str(k)
		}
	}

	if mt, _, _ := mime.ParseMediaType(contentType); mt == "application/pdf" {
		return s.extractPDF(ctx, pageURL, finalURL)
	}
	if !isHTMLContentType(contentType) {
		return nil, fmt.Errorf("string: %w: content type %q", errNoContent, contentType)
	}

	var html string
	if err := json.Unmarshal(env.Data, &html); err != nil {
		return nil, fmt.Errorf("string: %w: page body is not text", errNoContent)
	}

	page, err := PageFromHTML(finalURL, html)
	if err != nil {
		return nil, fmt.Errorf("string: %w", err)
	}
	if page.Content == "" {
		return nil, fmt.Errorf("string: %w", errNoContent)
	}

	page.URL = getNonZeroString(page.URL, finalURL)
	page.Image = httpsOnly(page.Image)
	page.Favicon = httpsOnly(page.Favicon)

	return page, nil
}

// extractPDF asks for the PDF again as Markdown, which String fills with the
// PDF's text layer. That costs a second request, but only for PDFs.
func (s *stringFetcher) extractPDF(ctx context.Context, pageURL, finalURL string) (*Page, error) {
	raw, header, err := s.fetch(ctx, pageURL, "markdown")
	if err != nil {
		return nil, err
	}

	// A scanned PDF, or one whose text String cannot read, comes back
	// verbatim; that is binary, not a corpus.
	if got := header.Get("X-Pdf-Extraction"); got != "extracted" {
		return nil, fmt.Errorf("string: %w: PDF text extraction %q", errNoContent, got)
	}

	content := CorpusFromMarkdown(string(raw))
	if content == "" {
		return nil, fmt.Errorf("string: %w", errNoContent)
	}

	return &Page{URL: finalURL, Content: content}, nil
}

func (s *stringFetcher) fetch(ctx context.Context, pageURL, format string) ([]byte, http.Header, error) {
	headers := map[string]string{}
	if s.cfg.APIKey != "" {
		// Without a key the header must be left out entirely: String
		// checks any value in it, even an empty one, as a key.
		headers["Authorization"] = "Bearer " + s.cfg.APIKey
	}

	// Only url and format: String rejects unknown fields, and without a
	// key accepts nothing else.
	body := map[string]string{"url": pageURL, "format": format}

	raw, header, status, err := postJSON(ctx, s.client, s.cfg.Endpoint, headers, body)
	if err != nil {
		return nil, nil, fmt.Errorf("string: %w", err)
	}

	if status != http.StatusOK {
		var er struct {
			Error     string `json:"error"`
			Message   string `json:"message"`
			Code      string `json:"code"`
			ErrorType string `json:"errorType"`
		}
		_ = json.Unmarshal(raw, &er)
		// String's errors describe the request, the page or the
		// allowance; they never echo the key.
		return nil, nil, fmt.Errorf("string: status %d: %s: %s", status,
			getNonZeroString(er.Code, er.ErrorType, er.Error), truncate(er.Message, 200))
	}

	return raw, header, nil
}
