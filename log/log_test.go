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
		{"/api/links?search=token+bucket", "/api/links?search=token+bucket"},
		{"/oauth?access_token=abc", "/oauth?access_token=REDACTED"},
		{"/oauth?Token=abc", "/oauth?Token=REDACTED"},
		{
			"/oauth?redirect_uri=https%3A%2F%2Flinksort.com%2Foauth%3Ftoken%3Dabc",
			"/oauth?redirect_uri=REDACTED",
		},
		{
			"/oauth?redirect_uri=https%253A%252F%252Flinksort.com%252Foauth%253Ftoken%253Dabc",
			"/oauth?redirect_uri=REDACTED",
		},
		{
			"/oauth?redirect_uri=https%3A%2F%2Fexample.org%2F%23access_token%3Dabc&x=1",
			"/oauth?redirect_uri=REDACTED&x=1",
		},
		{
			"/change-password?s=abc&t=MTIz&u=a%40example.com",
			"/change-password?s=REDACTED&t=REDACTED&u=REDACTED",
		},
		{"/change-password?s=abc&u=a%40example.com&x=%zz", "/change-password?REDACTED"},
		{"/oauth?redirect_uri=%zz", "/oauth?redirect_uri=%zz"},
		{"/oauth?%74oken=abc&x=%zz", "/oauth?REDACTED"},
		{"/oauth?x=1;%74oken=abc", "/oauth?REDACTED"},
		{
			"/oauth?redirect_uri=https%253A%252F%252Fexample.org%252F%25zz%253Ftoken%253Dabc",
			"/oauth?redirect_uri=REDACTED",
		},
		{
			"/oauth?redirect_uri=https%252525253A%252525252F%252525252Fexample.org%252525253Ftoken%252525253Dabc",
			"/oauth?redirect_uri=REDACTED",
		},
		{"/api/links?search=tokenizer+x%3D1&page=0", "/api/links?search=tokenizer+x%3D1&page=0"},
		{"/api/links?search=token+price+%3D+5", "/api/links?search=token+price+%3D+5"},
		{"/api/links?search=50%2525+off", "/api/links?search=50%2525+off"},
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
	tests := []struct {
		Name      string
		GivenURL  string
		ExpectURL string
	}{
		{
			Name:      "top level",
			GivenURL:  "/oauth?token=s3cr3t-t0ken",
			ExpectURL: "/oauth?token=REDACTED",
		},
		{
			Name:      "inside the redirect URI",
			GivenURL:  "/oauth?redirect_uri=https%3A%2F%2Flinksort.com%2Foauth%3Ftoken%3Ds3cr3t-t0ken",
			ExpectURL: "/oauth?redirect_uri=REDACTED",
		},
	}

	for _, tc := range tests {
		t.Run(tc.Name, func(t *testing.T) {
			var buf bytes.Buffer
			saved := _logger
			_logger = zerolog.New(&buf)
			defer func() { _logger = saved }()

			h := WithAccessLogging(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
				w.WriteHeader(http.StatusOK)
			}))
			h.ServeHTTP(httptest.NewRecorder(),
				httptest.NewRequest(http.MethodGet, tc.GivenURL, nil))

			if strings.Contains(buf.String(), "s3cr3t-t0ken") {
				t.Fatalf("access log contains the token: %s", buf.String())
			}
			if !strings.Contains(buf.String(), `"URL":"`+tc.ExpectURL+`"`) {
				t.Fatalf("access log does not contain the redacted URL: %s", buf.String())
			}
		})
	}
}
