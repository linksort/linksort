package analyze

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"strings"
	"testing"
	"time"
)

// testdata/contextdev-article.json is a live keyless response from
// POST https://api.context.dev/v1/web/scrape for an Ars Technica article
// (December 2026), with the Markdown cut short, some metadata fields
// dropped and a javascript: link added. Its shape is the ScrapeResponse of
// https://docs.context.dev/api-reference/web-scraping/scrape.md.

func contextDevServer(t *testing.T, handler func(w http.ResponseWriter, r *http.Request, body map[string]any)) *httptest.Server {
	t.Helper()
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		var body map[string]any
		if err := json.NewDecoder(r.Body).Decode(&body); err != nil {
			t.Errorf("request body: %v", err)
		}
		handler(w, r, body)
	}))
	t.Cleanup(srv.Close)
	return srv
}

func newTestContextDev(t *testing.T, srv *httptest.Server, cfg ContextDevConfig) Extractor {
	t.Helper()
	cfg.Endpoint = srv.URL
	ex, err := NewContextDev(cfg)
	if err != nil {
		t.Fatal(err)
	}
	return ex
}

func serveFile(t *testing.T, w http.ResponseWriter, name string) {
	t.Helper()
	b, err := os.ReadFile(name)
	if err != nil {
		t.Fatal(err)
	}
	w.Header().Set("Content-Type", "application/json")
	_, _ = w.Write(b)
}

func TestContextDevExtract(t *testing.T) {
	srv := contextDevServer(t, func(w http.ResponseWriter, r *http.Request, body map[string]any) {
		if r.Header.Get("Authorization") != "" {
			t.Error("sent an Authorization header without a key")
		}
		if body["url"] != "https://arstechnica.com/a" {
			t.Errorf("url = %v", body["url"])
		}
		if f, _ := body["formats"].(map[string]any); f["markdown"] != true || len(f) != 1 {
			t.Errorf("formats = %v", body["formats"])
		}
		if sp, _ := body["sharedParams"].(map[string]any); sp["mainContentOnly"] != true {
			t.Errorf("sharedParams = %v", body["sharedParams"])
		}
		// Keyless requests may only use basic options.
		for _, k := range []string{"timeoutOpts", "zdr"} {
			if _, ok := body[k]; ok {
				t.Errorf("sent %s without a key", k)
			}
		}
		serveFile(t, w, "testdata/contextdev-article.json")
	})

	page, err := newTestContextDev(t, srv, ContextDevConfig{}).Extract(context.Background(), "https://arstechnica.com/a")
	if err != nil {
		t.Fatal(err)
	}

	if page.Title != "Man lands in ICU after eating bear meat salad riddled with sinister worms" {
		t.Errorf("Title = %q", page.Title)
	}
	if page.Site != "Ars Technica" || !page.IsArticle {
		t.Errorf("Site = %q, IsArticle = %v", page.Site, page.IsArticle)
	}
	if !strings.HasPrefix(page.Image, "https://cdn.arstechnica.net/") || !strings.HasPrefix(page.Favicon, "https://cdn.arstechnica.net/") {
		t.Errorf("Image = %q, Favicon = %q", page.Image, page.Favicon)
	}
	if !strings.HasPrefix(page.URL, "https://arstechnica.com/health/2026/12/") {
		t.Errorf("URL = %q", page.URL)
	}
	if !strings.Contains(page.Content, "<p>In a bear vs. human vs. worms matchup") {
		t.Errorf("Content = %.300q", page.Content)
	}
	for _, bad := range []string{"javascript:", "<h1", "<img"} {
		if strings.Contains(page.Content, bad) {
			t.Errorf("Content contains %q", bad)
		}
	}
}

func TestContextDevSendsKeyAndDeadline(t *testing.T) {
	srv := contextDevServer(t, func(w http.ResponseWriter, r *http.Request, body map[string]any) {
		if got := r.Header.Get("Authorization"); got != "Bearer test-key" {
			t.Errorf("Authorization = %q", got)
		}
		if strings.Contains(r.URL.RawQuery, "test-key") {
			t.Error("key in the URL")
		}
		to, _ := body["timeoutOpts"].(map[string]any)
		if to["milliseconds"] != float64(18000) || to["behavior"] != "fail" {
			t.Errorf("timeoutOpts = %v", body["timeoutOpts"])
		}
		serveFile(t, w, "testdata/contextdev-article.json")
	})

	_, err := newTestContextDev(t, srv, ContextDevConfig{APIKey: "test-key", Timeout: 20 * time.Second}).
		Extract(context.Background(), "https://arstechnica.com/a")
	if err != nil {
		t.Fatal(err)
	}
}

func TestContextDevCapsDeadline(t *testing.T) {
	srv := contextDevServer(t, func(w http.ResponseWriter, r *http.Request, body map[string]any) {
		// The API's maximum.
		if to, _ := body["timeoutOpts"].(map[string]any); to["milliseconds"] != float64(300000) {
			t.Errorf("timeoutOpts = %v", body["timeoutOpts"])
		}
		serveFile(t, w, "testdata/contextdev-article.json")
	})

	_, err := newTestContextDev(t, srv, ContextDevConfig{APIKey: "test-key", Timeout: 10 * time.Minute}).
		Extract(context.Background(), "https://arstechnica.com/a")
	if err != nil {
		t.Fatal(err)
	}
}

func TestContextDevZDR(t *testing.T) {
	article, err := os.ReadFile("testdata/contextdev-article.json")
	if err != nil {
		t.Fatal(err)
	}
	// The fixture was a keyless cache hit; a ZDR response bypasses the
	// cache and says so.
	zdrArticle := strings.Replace(string(article), `"status": "hit"`, `"status": "zdr"`, 1)

	tests := []struct {
		name    string
		header  string
		body    string
		wantErr bool
	}{
		{name: "confirmed", header: "true", body: zdrArticle},
		{name: "no header", body: zdrArticle, wantErr: true},
		{name: "served from the shared cache", header: "true", body: string(article), wantErr: true},
	}

	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			srv := contextDevServer(t, func(w http.ResponseWriter, r *http.Request, body map[string]any) {
				if body["zdr"] != "enabled" {
					t.Errorf("zdr = %v", body["zdr"])
				}
				if tc.header != "" {
					w.Header().Set("X-Context-ZDR", tc.header)
				}
				_, _ = io.WriteString(w, tc.body)
			})

			page, err := newTestContextDev(t, srv, ContextDevConfig{APIKey: "k", ZDR: true}).Extract(context.Background(), "https://arstechnica.com/a")
			if tc.wantErr {
				if !errors.Is(err, errZDRNotConfirmed) || page != nil {
					t.Errorf("err = %v, page = %v", err, page)
				}
				return
			}
			if err != nil || page.Content == "" {
				t.Errorf("err = %v", err)
			}
		})
	}
}

func TestContextDevZDRNeedsKey(t *testing.T) {
	if _, err := NewContextDev(ContextDevConfig{ZDR: true}); err == nil {
		t.Error("no error")
	}
}

func TestContextDevFailures(t *testing.T) {
	tests := []struct {
		name   string
		status int
		body   string
		want   string
	}{
		{
			// From the ZDR_NOT_ENABLED 403 in the scrape reference and
			// the ErrorResponse schema.
			name:   "zdr not enabled",
			status: http.StatusForbidden,
			body:   `{"message":"Zero data retention is not enabled for your organization.","error_code":"ZDR_NOT_ENABLED","request_id":"d7aa1c3a-38d2-4fb5-92c8-0f0cac3efa37"}`,
			want:   "status 403: ZDR_NOT_ENABLED",
		},
		{
			// The keyless refusal example in https://docs.context.dev/keyless.md.
			name:   "keyless refusal",
			status: http.StatusUnauthorized,
			body:   `{"message":"Keyless requests cannot use formats.screenshot. Create a free API key at https://context.dev/dashboard and send it as Authorization: Bearer <your-api-key> to lift keyless limits.","error_code":"NOT_FOUND","request_id":"431f2147-77b6-4fd2-884e-762c7b768753"}`,
			want:   "status 401",
		},
		{
			// Seen live during the evaluation.
			name:   "keyless rate limit",
			status: http.StatusTooManyRequests,
			body:   `{"message":"Too many keyless requests. Create a free API key to lift keyless limits.","error_code":"RATE_LIMITED"}`,
			want:   "status 429: RATE_LIMITED",
		},
		{
			name:   "validation issues",
			status: http.StatusBadRequest,
			body:   `{"error_code":"INPUT_VALIDATION_ERROR","message":[{"code":"invalid_string","path":["url"],"message":"Invalid url"}]}`,
			want:   "Invalid url",
		},
		{name: "not json", status: http.StatusBadGateway, body: "<html>Bad gateway</html>", want: "status 502"},
		{
			// An output that failed inside a 200, as in the "Partial
			// success" example.
			name:   "markdown timed out",
			status: http.StatusOK,
			body:   `{"url":"https://example.com/","markdown":{"requested":true,"success":false,"data":null,"error_code":"REQUEST_TIMEOUT","message":"This output was not ready before the deadline."},"metadata":{},"cache_metadata":{"status":"miss","age_ms":0}}`,
			want:   "REQUEST_TIMEOUT",
		},
		{
			name:   "empty markdown",
			status: http.StatusOK,
			body:   `{"url":"https://example.com/","markdown":{"requested":true,"success":true,"data":"# Example Domain"},"metadata":{"title":"Example Domain"},"cache_metadata":{"status":"miss","age_ms":0}}`,
			want:   errNoContent.Error(),
		},
		{name: "oversized", status: http.StatusOK, body: `{"markdown":{"data":"` + strings.Repeat("a", maxExtractorResponseBytes) + `"}}`, want: "too large"},
	}

	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			srv := contextDevServer(t, func(w http.ResponseWriter, r *http.Request, _ map[string]any) {
				w.WriteHeader(tc.status)
				_, _ = io.WriteString(w, tc.body)
			})

			_, err := newTestContextDev(t, srv, ContextDevConfig{APIKey: "secret-key"}).Extract(context.Background(), "https://example.com/")
			if err == nil || !strings.Contains(err.Error(), tc.want) {
				t.Errorf("err = %v, want one containing %q", err, tc.want)
			}
			if err != nil && strings.Contains(err.Error(), "secret-key") {
				t.Errorf("error leaks the key: %v", err)
			}
		})
	}
}

func TestContextDevTimeout(t *testing.T) {
	srv := contextDevServer(t, func(w http.ResponseWriter, r *http.Request, _ map[string]any) {
		select {
		case <-r.Context().Done():
		case <-time.After(5 * time.Second):
		}
	})

	start := time.Now()
	_, err := newTestContextDev(t, srv, ContextDevConfig{Timeout: 100 * time.Millisecond}).Extract(context.Background(), "https://example.com/")
	if err == nil {
		t.Fatal("no error")
	}
	if time.Since(start) > 2*time.Second {
		t.Errorf("took %v", time.Since(start))
	}
}

func TestJSONLDIsArticle(t *testing.T) {
	for in, want := range map[string]bool{
		`{"@type":"NewsArticle"}`:                                     true,
		`{"@type":["Thing","BlogPosting"]}`:                           true,
		`{"@graph":[{"@type":"WebSite"},{"@type":"Article"}]}`:        true,
		`{"@type":"Product"}`:                                         false,
		`{"@graph":[{"@type":"WebSite"},{"@type":"BreadcrumbList"}]}`: false,
	} {
		var block map[string]any
		if err := json.Unmarshal([]byte(in), &block); err != nil {
			t.Fatal(err)
		}
		if got := jsonLDIsArticle(block); got != want {
			t.Errorf("jsonLDIsArticle(%s) = %v", in, got)
		}
	}
}
