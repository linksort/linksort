package log

import (
	"bytes"
	"net/http"
	"net/http/httptest"
	"net/url"
	"strings"
	"testing"

	"github.com/rs/zerolog"
)

func TestRedactURL(t *testing.T) {
	tests := []struct {
		Given  string
		Expect string
	}{
		{"/oauth?token=abc%2Bdef", "/oauth?token=REDACTED"},
		{"/oauth?redirect_uri=x&token=abc", "/oauth?redirect_uri=x&token=REDACTED"},
		{"/oauth?token=a&token=b", "/oauth?token=REDACTED&token=REDACTED"},
		{"/oauth?redirect_uri=https%3A%2F%2Flinksort.com%2Foauth", "/oauth?redirect_uri=https%3A%2F%2Flinksort.com%2Foauth"},
		{"/api/links?page=1&size=20", "/api/links?page=1&size=20"},
		{"/oauth?token=abc;x", "/oauth?REDACTED"},
		{"/api/links", "/api/links"},
	}

	for _, tc := range tests {
		u, err := url.Parse(tc.Given)
		if err != nil {
			t.Fatal(err)
		}
		if got := redactURL(u); got != tc.Expect {
			t.Errorf("redactURL(%q) = %q, want %q", tc.Given, got, tc.Expect)
		}
	}

	if got := redactURL(nil); got != "" {
		t.Errorf("redactURL(nil) = %q", got)
	}
}

func TestAccessLogRedactsToken(t *testing.T) {
	var buf bytes.Buffer
	saved := _logger
	_logger = zerolog.New(&buf)
	defer func() { _logger = saved }()

	h := WithAccessLogging(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		w.WriteHeader(http.StatusOK)
	}))
	h.ServeHTTP(httptest.NewRecorder(),
		httptest.NewRequest(http.MethodGet, "/oauth?token=s3cr3t-t0ken", nil))

	if strings.Contains(buf.String(), "s3cr3t-t0ken") {
		t.Fatalf("access log contains the token: %s", buf.String())
	}
	if !strings.Contains(buf.String(), `"URL":"/oauth?token=REDACTED"`) {
		t.Fatalf("access log does not contain the redacted URL: %s", buf.String())
	}
}
