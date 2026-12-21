package oauth

import (
	"bytes"
	"net/http"
	"net/http/httptest"
	"net/url"
	"strings"
	"testing"
	"time"

	"github.com/rs/zerolog"
)

func TestIsAllowedRedirectURI(t *testing.T) {
	tests := []struct {
		Given  string
		Expect bool
	}{
		{"https://linksort.com/oauth", true},
		{"https://linksort.com/", true},
		{"https://linksort.com", true},
		{"linksort://oauth-callback", true},
		{"", false},
		{"https://linksort.com.example.net/", false},
		{"https://linksort.com.example.net/oauth", false},
		{"https://linksort.com@example.net/", false},
		{"https://user@linksort.com/oauth", false},
		{"https://linksort.computer/", false},
		{"https://linksort.com:8443/oauth", false},
		{"https://linksort.com./oauth", false},
		{"https://LINKSORT.COM/oauth", false},
		{"http://linksort.com/oauth", false},
		{"//example.net", false},
		{"//linksort.com/oauth", false},
		{"/oauth", false},
		{"oauth", false},
		{"https:linksort.com/oauth", false},
		{"https:\\\\example.net/", false},
		{"https://linksort.com\\@example.net/", false},
		{"https://linksort.com/oauth\n", false},
		{"https://linksort.com/oauth#x", false},
		{"https://example.net/?https://linksort.com/oauth", false},
		{"javascript:alert(1)", false},
		{"linksort://other", false},
		{"linksort://oauth-callback.example.net", false},
		{"linksort://oauth-callback/x", false},
		{"linksort://oauth-callback?x=1", false},
	}

	for _, tc := range tests {
		if got := isAllowedRedirectURI(tc.Given); got != tc.Expect {
			t.Errorf("isAllowedRedirectURI(%q) = %v, want %v", tc.Given, got, tc.Expect)
		}
	}
}

func TestRedirectWithToken(t *testing.T) {
	tests := []struct {
		Given  string
		Expect string
	}{
		{"https://linksort.com/oauth", "https://linksort.com/oauth?token=a%2Bb%2Fc%3D"},
		{"linksort://oauth-callback", "linksort://oauth-callback?token=a%2Bb%2Fc%3D"},
		{"https://linksort.com/oauth?token=old&x=1", "https://linksort.com/oauth?token=a%2Bb%2Fc%3D&x=1"},
	}

	for _, tc := range tests {
		w := httptest.NewRecorder()
		r := httptest.NewRequest(http.MethodGet, "/oauth", nil)
		(&config{}).redirectWithToken(w, r, tc.Given, "a+b/c=")

		if w.Code != http.StatusFound {
			t.Fatalf("%s: status = %d, want %d", tc.Given, w.Code, http.StatusFound)
		}
		if got := w.Header().Get("Location"); got != tc.Expect {
			t.Errorf("%s: Location = %q, want %q", tc.Given, got, tc.Expect)
		}
		u, _ := url.Parse(w.Header().Get("Location"))
		if got := u.Query().Get("token"); got != "a+b/c=" {
			t.Errorf("%s: token = %q", tc.Given, got)
		}
	}
}

type fakeCSRF struct{}

func (fakeCSRF) CSRF() []byte { return []byte("csrf") }

func (fakeCSRF) VerifyCSRF(string, time.Duration) error { return nil }

func TestSignInPage(t *testing.T) {
	const analytics = "plausible.io"

	nested := url.QueryEscape("https://example.org/?token=s3cr3t-t0ken")

	tests := []struct {
		Name            string
		GivenURL        string
		ExpectAnalytics bool
	}{
		{"form", "/oauth?redirect_uri=https%3A%2F%2Flinksort.com%2Foauth", true},
		{"missing redirect URI", "/oauth", true},
		{"extension landing", "/oauth?token=s3cr3t-t0ken", false},
		{"token inside the redirect URI", "/oauth?redirect_uri=" + nested, false},
	}

	for _, tc := range tests {
		t.Run(tc.Name, func(t *testing.T) {
			var logged bytes.Buffer

			logger := zerolog.New(&logged)
			r := httptest.NewRequest(http.MethodGet, tc.GivenURL, nil)
			r = r.WithContext(logger.WithContext(r.Context()))
			w := httptest.NewRecorder()

			Handler(&Config{CSRF: fakeCSRF{}}).ServeHTTP(w, r)

			if w.Code != http.StatusOK {
				t.Fatalf("status = %d, want %d", w.Code, http.StatusOK)
			}
			if got := strings.Contains(w.Body.String(), analytics); got != tc.ExpectAnalytics {
				t.Errorf("page loads analytics = %v, want %v", got, tc.ExpectAnalytics)
			}
			if got := w.Header().Get("Cache-Control"); got != "no-store" {
				t.Errorf("Cache-Control = %q, want no-store", got)
			}
			if got := w.Header().Get("Referrer-Policy"); got != "no-referrer" {
				t.Errorf("Referrer-Policy = %q, want no-referrer", got)
			}
			if strings.Contains(logged.String(), "s3cr3t-t0ken") {
				t.Errorf("log contains the token: %s", logged.String())
			}
		})
	}
}
