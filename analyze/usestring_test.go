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
	"sync/atomic"
	"testing"
	"time"
)

// testdata/string-example.json is a live keyless response from
// POST https://request.usestring.ai/v1/fetch for https://example.com/
// (December 2026). Its shape is the JSON envelope of
// https://docs.usestring.ai/api-reference/fetch, except that the live API
// sends each header as a string, not the documented list of strings.

func stringServer(t *testing.T, handler func(w http.ResponseWriter, r *http.Request, body map[string]any)) *httptest.Server {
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

func envelope(t *testing.T, status int, contentType, data string) string {
	t.Helper()
	b, err := json.Marshal(map[string]any{
		"statusCode": status,
		"headers":    map[string][]string{"content-type": {contentType}},
		"data":       data,
		"finalUrl":   "https://example.com/final",
	})
	if err != nil {
		t.Fatal(err)
	}
	return string(b)
}

func TestStringExtractLiveShape(t *testing.T) {
	srv := stringServer(t, func(w http.ResponseWriter, r *http.Request, body map[string]any) {
		if _, ok := r.Header["Authorization"]; ok {
			t.Error("sent an Authorization header without a key")
		}
		// Without a key String accepts only url, format and executeJS,
		// and it rejects unknown fields.
		if len(body) != 2 || body["url"] != "https://example.com/" || body["format"] != "json" {
			t.Errorf("body = %v", body)
		}
		// example.com is too short to have main content, so keep the
		// live envelope and headers but give it an article.
		b, err := os.ReadFile("testdata/string-example.json")
		if err != nil {
			t.Fatal(err)
		}
		var env map[string]any
		if err := json.Unmarshal(b, &env); err != nil {
			t.Fatal(err)
		}
		if _, ok := env["headers"].(map[string]any)["Content-Type"].(string); !ok {
			t.Fatal("fixture headers are not strings")
		}
		env["data"] = strings.Replace(env["data"].(string), "<p>", "<article>"+strings.Repeat("<p>Long enough text about the domain to be main content. </p>", 80)+"</article><p>", 1)
		_ = json.NewEncoder(w).Encode(env)
	})

	page, err := NewString(StringConfig{Endpoint: srv.URL}).Extract(context.Background(), "https://example.com/")
	if err != nil {
		t.Fatal(err)
	}
	if page.Title != "Example Domain" || !strings.Contains(page.Content, "Long enough text") || page.URL != "https://example.com/" {
		t.Errorf("page = %+v", page)
	}
}

func TestStringExtractArticle(t *testing.T) {
	srv := stringServer(t, func(w http.ResponseWriter, r *http.Request, body map[string]any) {
		if got := r.Header.Get("Authorization"); got != "Bearer test-key" {
			t.Errorf("Authorization = %q", got)
		}
		_, _ = io.WriteString(w, envelope(t, 200, "text/html; charset=utf-8", articleHTML("A story", "article")))
	})

	page, err := NewString(StringConfig{APIKey: "test-key", Endpoint: srv.URL}).Extract(context.Background(), "https://example.com/a")
	if err != nil {
		t.Fatal(err)
	}
	if page.Title != "A story" || !page.IsArticle || !strings.Contains(page.Content, "<p>Some real sentences") {
		t.Errorf("page = %+v", page)
	}
}

func TestStringExtractPDF(t *testing.T) {
	for _, tc := range []struct {
		extraction string
		wantErr    bool
	}{
		{extraction: "extracted"},
		{extraction: "no_text", wantErr: true},
		{extraction: "failed", wantErr: true},
	} {
		t.Run(tc.extraction, func(t *testing.T) {
			var calls atomic.Int32
			srv := stringServer(t, func(w http.ResponseWriter, r *http.Request, body map[string]any) {
				calls.Add(1)
				switch body["format"] {
				case "json":
					_, _ = io.WriteString(w, envelope(t, 200, "application/pdf", "%PDF-1.4 \x00\x01binary"))
				case "markdown":
					// https://docs.usestring.ai/fetch/response-formats
					w.Header().Set("Content-Type", "text/markdown; charset=utf-8")
					w.Header().Set("X-Pdf-Extraction", tc.extraction)
					w.Header().Set("X-Pdf-Pages", "9")
					_, _ = io.WriteString(w, "Bitcoin: A Peer-to-Peer Electronic Cash System\n\n"+strings.Repeat("A purely peer-to-peer version of electronic cash. ", 40))
				default:
					t.Errorf("format = %v", body["format"])
				}
			})

			page, err := NewString(StringConfig{Endpoint: srv.URL}).Extract(context.Background(), "https://example.com/paper.pdf")
			if calls.Load() != 2 {
				t.Errorf("calls = %d, want 2", calls.Load())
			}
			if tc.wantErr {
				if !errors.Is(err, errNoContent) {
					t.Errorf("err = %v", err)
				}
				return
			}
			if err != nil {
				t.Fatal(err)
			}
			if !strings.Contains(page.Content, "<p>A purely peer-to-peer") || strings.Contains(page.Content, "%PDF") {
				t.Errorf("Content = %.200q", page.Content)
			}
		})
	}
}

func TestStringFailures(t *testing.T) {
	tests := []struct {
		name   string
		status int
		body   string
		want   string
	}{
		{name: "destination 404", status: 200, body: `{"statusCode":404,"headers":{"content-type":"text/html"},"data":"<html>Not found</html>","finalUrl":"https://example.com/x"}`, want: "status 404"},
		{name: "not a page", status: 200, body: `{"statusCode":200,"headers":{"content-type":["application/json"]},"data":{"message":"Hello World"},"finalUrl":"https://httpbin.org/json"}`, want: errNoContent.Error()},
		{name: "no content", status: 200, body: `{"statusCode":200,"headers":{"content-type":"text/html"},"data":"<html><body><div id=root></div></body></html>","finalUrl":"https://example.com/"}`, want: errNoContent.Error()},
		{
			// The keyless refusal example in
			// https://docs.usestring.ai/get-started/authentication.
			name:   "keyless limit",
			status: http.StatusTooManyRequests,
			body:   `{"error":"Keyless limit reached","message":"This address has used today's keyless allowance. It resets at 00:00 UTC, or sign up free for more: https://portal.usestring.ai/sign-up.","signupUrl":"https://portal.usestring.ai/sign-up"}`,
			want:   "status 429: Keyless limit reached",
		},
		{
			// ErrorResponse in https://docs.usestring.ai/api-reference/errors.
			name:   "validation",
			status: http.StatusBadRequest,
			body:   `{"error":"Validation error","message":"URL protocol must be http or https","statusCode":404,"traceId":"x","issues":[{"field":"url","message":"URL protocol must be http or https"}]}`,
			want:   "URL protocol must be http or https",
		},
		{name: "upstream", status: http.StatusGatewayTimeout, body: `{"error":"Gateway Timeout","message":"The destination did not respond in time.","errorType":"TargetTimeoutError"}`, want: "status 504: TargetTimeoutError"},
		{name: "oversized", status: 200, body: `{"data":"` + strings.Repeat("a", maxExtractorResponseBytes) + `"}`, want: "too large"},
	}

	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			srv := stringServer(t, func(w http.ResponseWriter, r *http.Request, _ map[string]any) {
				w.WriteHeader(tc.status)
				_, _ = io.WriteString(w, tc.body)
			})

			_, err := NewString(StringConfig{APIKey: "secret-key", Endpoint: srv.URL}).Extract(context.Background(), "https://example.com/")
			if err == nil || !strings.Contains(err.Error(), tc.want) {
				t.Errorf("err = %v, want one containing %q", err, tc.want)
			}
			if err != nil && strings.Contains(err.Error(), "secret-key") {
				t.Errorf("error leaks the key: %v", err)
			}
		})
	}
}

func TestStringTimeout(t *testing.T) {
	srv := stringServer(t, func(w http.ResponseWriter, r *http.Request, _ map[string]any) {
		select {
		case <-r.Context().Done():
		case <-time.After(5 * time.Second):
		}
	})

	start := time.Now()
	_, err := NewString(StringConfig{Endpoint: srv.URL, Timeout: 100 * time.Millisecond}).Extract(context.Background(), "https://example.com/")
	if err == nil {
		t.Fatal("no error")
	}
	if time.Since(start) > 2*time.Second {
		t.Errorf("took %v", time.Since(start))
	}
}

// The timeout bounds the whole call: a slow PDF answer and a slow refetch
// together still stop at one timeout, not two.
func TestStringTimeoutCoversPDFRefetch(t *testing.T) {
	const timeout = 400 * time.Millisecond
	srv := stringServer(t, func(w http.ResponseWriter, r *http.Request, body map[string]any) {
		if body["format"] == "json" {
			time.Sleep(timeout * 3 / 4)
			_, _ = io.WriteString(w, envelope(t, 200, "application/pdf", "%PDF-1.4 \x00\x01binary"))
			return
		}
		select {
		case <-r.Context().Done():
		case <-time.After(5 * time.Second):
		}
	})

	start := time.Now()
	_, err := NewString(StringConfig{Endpoint: srv.URL, Timeout: timeout}).Extract(context.Background(), "https://example.com/paper.pdf")
	if err == nil {
		t.Fatal("no error")
	}
	if took := time.Since(start); took > timeout*3/2 {
		t.Errorf("took %v, want about %v", took, timeout)
	}
}
