package integ_test

import (
	"context"
	"net/http"
	"net/http/httptest"
	"net/url"
	"strings"
	"testing"

	"github.com/linksort/linksort/testutil"
)

func TestOAuthFormRedirect(t *testing.T) {
	ctx := context.Background()
	usr, _ := testutil.NewUser(t, ctx)

	tests := []struct {
		Name          string
		GivenRedirect string
		ExpectToken   bool
	}{
		{"extension", "https://linksort.com/oauth", true},
		{"ios app", "linksort://oauth-callback", true},
		{"other host", "https://linksort.com.example.net/", false},
		{"userinfo", "https://linksort.com@example.net/", false},
		{"plain http", "http://linksort.com/oauth", false},
		{"scheme relative", "//example.net", false},
		{"missing", "", false},
	}

	for _, tc := range tests {
		t.Run(tc.Name, func(t *testing.T) {
			r := httptest.NewRequest(http.MethodGet,
				"/oauth?redirect_uri="+url.QueryEscape(tc.GivenRedirect), nil)
			r.AddCookie(&http.Cookie{Name: "session_id", Value: usr.SessionID})
			w := httptest.NewRecorder()

			testutil.Handler().ServeHTTP(w, r)

			if got := w.Header().Get("Cache-Control"); got != "no-store" {
				t.Errorf("Cache-Control = %q, want no-store", got)
			}

			location := w.Header().Get("Location")
			if !tc.ExpectToken {
				if w.Code != http.StatusOK || location != "" {
					t.Fatalf("status = %d, Location = %q; want 200 and no Location", w.Code, location)
				}
				if !strings.Contains(w.Body.String(), "Invalid redirect URI.") {
					t.Fatalf("body does not show the error page")
				}
				if strings.Contains(w.Body.String(), usr.Token) {
					t.Fatalf("body contains the user's token")
				}
				return
			}

			if w.Code != http.StatusFound {
				t.Fatalf("status = %d, want %d", w.Code, http.StatusFound)
			}
			u, err := url.Parse(location)
			if err != nil {
				t.Fatal(err)
			}
			if got := u.Query().Get("token"); got != usr.Token {
				t.Fatalf("token = %q, want the user's token", got)
			}
			u.RawQuery = ""
			if u.String() != tc.GivenRedirect {
				t.Fatalf("redirected to %q, want %q", u.String(), tc.GivenRedirect)
			}
		})
	}
}
