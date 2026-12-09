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

// testdata/jina-article.json is a response from the live API for an Ars
// Technica article (Accept: application/json, December 2026), with the
// content shortened, most <meta> tags left out, and a script and a
// javascript: link added to the Markdown to check that they are removed.
// The shape is the one documented under "JSON mode" at
// https://github.com/jina-ai/reader and https://jina.ai/reader/.

func jinaServer(t *testing.T, h http.HandlerFunc) (*httptest.Server, Extractor) {
	t.Helper()
	srv := httptest.NewServer(h)
	t.Cleanup(srv.Close)

	return srv, NewJina(JinaConfig{Endpoint: srv.URL, Timeout: 2 * time.Second})
}

func TestJinaExtractsArticle(t *testing.T) {
	fixture, err := os.ReadFile("testdata/jina-article.json")
	if err != nil {
		t.Fatal(err)
	}

	var gotBody map[string]string
	var gotHeader http.Header
	_, ex := jinaServer(t, func(w http.ResponseWriter, r *http.Request) {
		gotHeader = r.Header.Clone()
		if r.Method != http.MethodPost {
			t.Errorf("method = %s, want POST", r.Method)
		}
		_ = json.NewDecoder(r.Body).Decode(&gotBody)
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write(fixture)
	})

	const pageURL = "https://arstechnica.com/health/2026/12/man-lands-in-icu-after-eating-bear-meat-salad-riddled-with-sinister-worms/"
	page, err := ex.Extract(context.Background(), pageURL)
	if err != nil {
		t.Fatalf("Extract: %v", err)
	}

	if gotBody["url"] != pageURL {
		t.Errorf("requested url = %q", gotBody["url"])
	}
	for k, want := range map[string]string{"Accept": "application/json", "Dnt": "1", "X-Retain-Images": "none"} {
		if got := gotHeader.Get(k); got != want {
			t.Errorf("header %s = %q, want %q", k, got, want)
		}
	}
	if gotHeader.Get("Authorization") != "" {
		t.Error("sent an Authorization header without a key")
	}
	if gotHeader.Get("X-Timeout") != "" {
		t.Error("sent X-Timeout, which makes Jina wait for network idle")
	}

	checks := map[string][2]string{
		"title":       {page.Title, "Man lands in ICU after eating bear meat salad riddled with sinister worms"},
		"description": {page.Description, "In a bear vs. human vs. worms matchup, the worms have a sinister edge."},
		"site":        {page.Site, "Ars Technica"},
		"image":       {page.Image, "https://cdn.arstechnica.net/wp-content/uploads/2026/12/GettyImages-601067166-1152x648.jpg"},
		"favicon":     {page.Favicon, "https://cdn.arstechnica.net/wp-content/uploads/2016/10/cropped-ars-logo-512_480-60x60.png"},
		"url":         {page.URL, pageURL},
	}
	for name, c := range checks {
		if c[0] != c[1] {
			t.Errorf("%s = %q, want %q", name, c[0], c[1])
		}
	}
	if !page.IsArticle {
		t.Error("og:type article not recognised")
	}

	for _, want := range []string{"<h2>Winning worms</h2>", "<li><a href=\"https://en.wikipedia.org/wiki/Trichinella\">Trichinella</a> is a <strong>parasitic</strong> roundworm.</li>", "<p>Usually"} {
		if !strings.Contains(page.Content, want) {
			t.Errorf("content lacks %q:\n%s", want, page.Content)
		}
	}
	for _, unwanted := range []string{"<script", "alert(1)</script>", "javascript:"} {
		if strings.Contains(page.Content, unwanted) {
			t.Errorf("content contains %q:\n%s", unwanted, page.Content)
		}
	}
}

func TestJinaSendsKey(t *testing.T) {
	fixture, _ := os.ReadFile("testdata/jina-article.json")
	var auth string
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		auth = r.Header.Get("Authorization")
		_, _ = w.Write(fixture)
	}))
	defer srv.Close()

	ex := NewJina(JinaConfig{Endpoint: srv.URL, APIKey: "jina_secret", Timeout: time.Second})
	if _, err := ex.Extract(context.Background(), "https://example.com/"); err != nil {
		t.Fatal(err)
	}
	if auth != "Bearer jina_secret" {
		t.Errorf("Authorization = %q", auth)
	}
}

func TestJinaFailures(t *testing.T) {
	tests := []struct {
		name    string
		handler http.HandlerFunc
		want    string
		wantErr error
	}{
		{
			// Observed from the live API for a domain Jina refuses
			// anonymously.
			name: "refused domain",
			handler: func(w http.ResponseWriter, r *http.Request) {
				w.WriteHeader(http.StatusForbidden)
				_, _ = io.WriteString(w, `{"data":null,"code":403,"name":"AbuseAlleviationError","status":40305,"message":"Anonymous access to domain example.com blocked","readableMessage":"AbuseAlleviationError: Anonymous access to domain example.com blocked"}`)
			},
			want: "status 403: AbuseAlleviationError",
		},
		{
			// Observed from the live API with a bad key.
			name: "bad key",
			handler: func(w http.ResponseWriter, r *http.Request) {
				w.WriteHeader(http.StatusUnauthorized)
				_, _ = io.WriteString(w, `{"data":null,"code":401,"name":"AuthenticationFailedError","status":40102,"message":"Invalid API key, please get a new one from https://jina.ai","readableMessage":"AuthenticationFailedError: Invalid API key"}`)
			},
			want: "status 401: AuthenticationFailedError",
		},
		{
			name: "rate limited, not JSON",
			handler: func(w http.ResponseWriter, r *http.Request) {
				w.WriteHeader(http.StatusTooManyRequests)
				_, _ = io.WriteString(w, "Too Many Requests")
			},
			want: "status 429, undecodable",
		},
		{
			name: "empty content",
			handler: func(w http.ResponseWriter, r *http.Request) {
				_, _ = io.WriteString(w, `{"code":200,"status":20000,"data":{"title":"Example","url":"https://example.com/","content":"  \n"}}`)
			},
			wantErr: errNoContent,
		},
		{
			name: "content that is only markup",
			handler: func(w http.ResponseWriter, r *http.Request) {
				_, _ = io.WriteString(w, `{"code":200,"status":20000,"data":{"title":"Example","url":"https://example.com/","content":"<script>x()</script>"}}`)
			},
			wantErr: errNoContent,
		},
		{
			name: "oversized response",
			handler: func(w http.ResponseWriter, r *http.Request) {
				_, _ = io.WriteString(w, `{"code":200,"data":{"content":"`)
				chunk := strings.Repeat("a", 1<<20)
				for i := 0; i <= maxExtractorResponseBytes>>20; i++ {
					_, _ = io.WriteString(w, chunk)
				}
				_, _ = io.WriteString(w, `"}}`)
			},
			wantErr: errResponseTooLarge,
		},
	}

	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			_, ex := jinaServer(t, tc.handler)
			page, err := ex.Extract(context.Background(), "https://example.com/")
			if err == nil {
				t.Fatalf("no error; page = %+v", page)
			}
			if tc.wantErr != nil && !errors.Is(err, tc.wantErr) {
				t.Errorf("error = %v, want %v", err, tc.wantErr)
			}
			if tc.want != "" && !strings.Contains(err.Error(), tc.want) {
				t.Errorf("error = %v, want it to contain %q", err, tc.want)
			}
		})
	}
}

func TestJinaTimesOut(t *testing.T) {
	release := make(chan struct{})
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		select {
		case <-release:
		case <-r.Context().Done():
		}
	}))
	defer srv.Close()
	defer close(release)

	ex := NewJina(JinaConfig{Endpoint: srv.URL, Timeout: 200 * time.Millisecond})

	start := time.Now()
	_, err := ex.Extract(context.Background(), "https://example.com/")
	if err == nil {
		t.Fatal("no error")
	}
	if elapsed := time.Since(start); elapsed > 2*time.Second {
		t.Errorf("gave up after %v, want about 200ms", elapsed)
	}
}

func TestJinaBestIcon(t *testing.T) {
	e := jinaExternal{Icon: map[string]struct{ Sizes string }{
		"https://e.com/16.png":  {"16x16"},
		"https://e.com/192.png": {"192x192"},
		"https://e.com/32.png":  {"32x32"},
	}}
	if got := e.bestIcon(); got != "https://e.com/32.png" {
		t.Errorf("bestIcon = %q", got)
	}

	e = jinaExternal{AppleTouchIcon: map[string]struct{ Sizes string }{"https://e.com/a.png": {}}}
	if got := e.bestIcon(); got != "https://e.com/a.png" {
		t.Errorf("bestIcon = %q", got)
	}
}
