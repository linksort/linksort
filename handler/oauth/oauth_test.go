package oauth

import (
	"net/http"
	"net/http/httptest"
	"net/url"
	"testing"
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
