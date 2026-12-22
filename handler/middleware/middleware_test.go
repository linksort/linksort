package middleware_test

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	raven "github.com/getsentry/raven-go"

	"github.com/linksort/linksort/handler/middleware"
	"github.com/linksort/linksort/testutil"
)

func TestPanicReportLeavesOutCredentials(t *testing.T) {
	reports := testutil.CaptureReports(t)

	h := middleware.WithPanicHandling(http.HandlerFunc(func(http.ResponseWriter, *http.Request) {
		panic("boom")
	}))

	secrets := []string{
		"query-s3cret", "nested-s3cret", "header-s3cret", "csrf-s3cret", "cookie-s3cret", "referer-s3cret",
		"password-s3cret",
	}

	r := httptest.NewRequest(http.MethodGet,
		"/oauth?token=query-s3cret&redirect_uri=https%3A%2F%2Flinksort.com%2Foauth%3Ftoken%3Dnested-s3cret&x=1&password=password-s3cret", nil)
	r.Header.Set("Authorization", "Bearer header-s3cret")
	r.Header.Set("X-Csrf-Token", "csrf-s3cret")
	r.Header.Set("Referer", "https://linksort.com/oauth?token=referer-s3cret")
	r.Header.Set("User-Agent", "test-agent")
	r.AddCookie(&http.Cookie{Name: "session_id", Value: "cookie-s3cret"})
	w := httptest.NewRecorder()

	h.ServeHTTP(w, r)

	if w.Code != http.StatusInternalServerError {
		t.Fatalf("status = %d, want %d", w.Code, http.StatusInternalServerError)
	}

	// Only the request is checked: the stack trace quotes this file.
	var request *raven.Http

	for _, p := range reports() {
		for _, i := range p.Interfaces {
			if h, ok := i.(*raven.Http); ok {
				request = h
			}
		}
	}

	if request == nil {
		t.Fatal("no report describes the request")
	}

	body, err := json.Marshal(request)
	if err != nil {
		t.Fatal(err)
	}

	for _, s := range secrets {
		if strings.Contains(string(body), s) {
			t.Errorf("report contains %q: %s", s, body)
		}
	}

	// The password is masked by raven, the tokens by log.RedactQuery.
	if want := "password=%2A%2A%2A%2A%2A%2A%2A%2A&redirect_uri=REDACTED&token=REDACTED&x=1"; request.Query != want {
		t.Errorf("query = %q, want %q", request.Query, want)
	}

	if want := "https://linksort.com/oauth?token=REDACTED"; request.Headers["Referer"] != want {
		t.Errorf("Referer = %q, want %q", request.Headers["Referer"], want)
	}

	if got := request.Headers["User-Agent"]; got != "test-agent" {
		t.Errorf("User-Agent = %q, want it kept", got)
	}
}
