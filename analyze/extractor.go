package analyze

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"os"
	"strings"
	"time"
)

// Page is what an Extractor learned about a web page. Content is the page's
// main content as a corpus (see CorpusFromHTML); every other field is plain
// text or a URL.
type Page struct {
	URL         string
	Title       string
	Description string
	Site        string
	Image       string
	Favicon     string
	Content     string
	IsArticle   bool
}

// An Extractor fetches a page through some service and extracts its metadata
// and main content. Implementations must bound their own response sizes,
// must not put secrets in the errors they return, and return an error rather
// than an empty Page when they found nothing.
type Extractor interface {
	Name() string
	Extract(ctx context.Context, pageURL string) (*Page, error)
}

const (
	// defaultExtractorTimeout bounds one call to an extraction API,
	// including the API's own time to fetch and render the page. It runs
	// after the link is saved (GatherCorpus), so it can afford to be
	// generous for pages that need JavaScript.
	defaultExtractorTimeout = 30 * time.Second

	// maxExtractorResponseBytes bounds an extraction API's response. A
	// corpus is at most MaxCorpusLength bytes; the rest is room for JSON
	// escaping, metadata and markup that sanitizing removes.
	maxExtractorResponseBytes = 8 << 20

	// maxPageBytes bounds the page body that the local fetch reads.
	maxPageBytes = 10 << 20
)

var (
	errResponseTooLarge = errors.New("response too large")
	errNoContent        = errors.New("no content")
	errUnknownExtractor = errors.New("unknown extractor")
)

// ProvidersFromEnv returns the extraction APIs that EXTRACTION_PROVIDER
// names, in order, and whether it is set at all.
//
// EXTRACTION_PROVIDER is a comma-separated list of contextdev, string,
// jina and diffbot, or "none". When it is set, GatherCorpus extracts each
// saved page locally first and only asks these providers, in order, when the
// local result is blocked, empty or short (a JavaScript shell), or not a web
// page (a PDF). When it is not set, GatherCorpus behaves as before this
// option existed: Diffbot for every link if DIFFBOT_TOKEN is set, otherwise
// nothing.
//
// Keys are read from CONTEXT_DEV_API_KEY, STRING_API_KEY, JINA_API_KEY and
// DIFFBOT_TOKEN. Context.dev, String and Jina answer without a key at low,
// trial-only rate limits; Diffbot needs its token. CONTEXTDEV_ZDR=1 asks
// Context.dev for zero data retention and rejects responses that do not
// confirm it. EXTRACTION_TIMEOUT (a Go duration such as "20s") bounds each
// call to a provider.
//
// diffbot is the Diffbot provider, which needs the analyze Client.
func ProvidersFromEnv(diffbot Extractor) ([]Extractor, bool, error) {
	spec := strings.TrimSpace(os.Getenv("EXTRACTION_PROVIDER"))
	if spec == "" {
		return nil, false, nil
	}

	timeout := defaultExtractorTimeout
	if v := os.Getenv("EXTRACTION_TIMEOUT"); v != "" {
		d, err := time.ParseDuration(v)
		if err != nil || d <= 0 {
			return nil, false, fmt.Errorf("invalid EXTRACTION_TIMEOUT %q", v)
		}
		timeout = d
	}

	names := strings.Split(strings.ToLower(spec), ",")
	if len(names) == 1 && strings.TrimSpace(names[0]) == "none" {
		return []Extractor{}, true, nil
	}

	seen := map[string]bool{}
	providers := make([]Extractor, 0, len(names))
	for _, name := range names {
		name = strings.TrimSpace(name)
		if seen[name] {
			return nil, false, fmt.Errorf("EXTRACTION_PROVIDER names %q twice", name)
		}
		seen[name] = true

		var p Extractor
		switch name {
		case "contextdev":
			zdr, err := envBool("CONTEXTDEV_ZDR")
			if err != nil {
				return nil, false, err
			}
			p, err = NewContextDev(ContextDevConfig{
				APIKey:  os.Getenv("CONTEXT_DEV_API_KEY"),
				ZDR:     zdr,
				Timeout: timeout,
			})
			if err != nil {
				return nil, false, err
			}
		case "string":
			p = NewString(StringConfig{APIKey: os.Getenv("STRING_API_KEY"), Timeout: timeout})
		case "jina":
			p = NewJina(JinaConfig{APIKey: os.Getenv("JINA_API_KEY"), Timeout: timeout})
		case "diffbot":
			if os.Getenv("DIFFBOT_TOKEN") == "" || diffbot == nil {
				return nil, false, errors.New("EXTRACTION_PROVIDER names diffbot but DIFFBOT_TOKEN is not set")
			}
			p = diffbot
		default:
			return nil, false, fmt.Errorf("%w: %q in EXTRACTION_PROVIDER", errUnknownExtractor, name)
		}
		providers = append(providers, p)
	}

	return providers, true, nil
}

func envBool(key string) (bool, error) {
	switch strings.ToLower(strings.TrimSpace(os.Getenv(key))) {
	case "", "0", "false", "no":
		return false, nil
	case "1", "true", "yes":
		return true, nil
	default:
		return false, fmt.Errorf("invalid %s %q: use 1 or 0", key, os.Getenv(key))
	}
}

// postJSON posts body as JSON to endpoint with the given headers and returns
// at most maxExtractorResponseBytes of the response. Errors never contain
// the headers, which is where keys go.
func postJSON(ctx context.Context, client *http.Client, endpoint string, headers map[string]string, body any) ([]byte, http.Header, int, error) {
	b, err := json.Marshal(body)
	if err != nil {
		return nil, nil, 0, fmt.Errorf("failed to encode request: %w", err)
	}

	req, err := http.NewRequestWithContext(ctx, http.MethodPost, endpoint, bytes.NewReader(b))
	if err != nil {
		return nil, nil, 0, fmt.Errorf("failed to create request: %w", err)
	}

	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("Accept", "application/json")
	for k, v := range headers {
		req.Header.Set(k, v)
	}

	resp, err := client.Do(req)
	if err != nil {
		return nil, nil, 0, fmt.Errorf("request failed: %w", redactURLError(err))
	}
	defer resp.Body.Close()

	raw, err := readLimited(resp.Body, maxExtractorResponseBytes)
	if err != nil {
		return nil, nil, 0, fmt.Errorf("failed to read response (status %d): %w", resp.StatusCode, err)
	}

	return raw, resp.Header, resp.StatusCode, nil
}

// readLimited reads all of r, failing once more than limit bytes arrive.
func readLimited(r io.Reader, limit int64) ([]byte, error) {
	b, err := io.ReadAll(io.LimitReader(r, limit+1))
	if err != nil {
		return nil, err
	}
	if int64(len(b)) > limit {
		return nil, fmt.Errorf("%w: more than %d bytes", errResponseTooLarge, limit)
	}

	return b, nil
}

// redactURLError strips the query string from the URL that net/http puts in
// its errors, because some APIs (Diffbot, iFramely) take their key there and
// these errors end up in the logs.
func redactURLError(err error) error {
	var uerr *url.Error
	if errors.As(err, &uerr) {
		if u, perr := url.Parse(uerr.URL); perr == nil && u.RawQuery != "" {
			u.RawQuery = "REDACTED"
			return &url.Error{Op: uerr.Op, URL: u.String(), Err: uerr.Err}
		}
	}

	return err
}

// newBoundedClient returns an HTTP client that gives up after timeout.
func newBoundedClient(timeout time.Duration) *http.Client {
	return &http.Client{Timeout: timeout}
}
