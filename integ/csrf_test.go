package integ

import (
	"context"
	"net/http"
	"testing"

	"github.com/linksort/linksort/testutil"
	"github.com/steinfletcher/apitest"
	jsonpath "github.com/steinfletcher/apitest-jsonpath"
)

// A page keeps the CSRF token it was rendered with, but the session cookie is
// shared by every tab. When the session ID changes underneath an open or
// cached page, its token stops verifying while its cookie is still good. The
// page must be able to get a token for the current session without a reload.
func TestUserCSRFTokenAfterSessionChange(t *testing.T) {
	ctx := context.Background()
	usr, pw := testutil.NewUser(t, ctx)
	staleToken := testutil.UserCSRF(usr.SessionID)

	// Signing out always moves the user to a new session ID.
	apitest.New("sign out").
		Handler(testutil.Handler()).
		Delete("/api/users/sessions").
		Header("X-Csrf-Token", staleToken).
		Cookie("session_id", usr.SessionID).
		Expect(t).Status(http.StatusNoContent).
		End()

	res := apitest.New("sign in again").
		Handler(testutil.Handler()).
		Post("/api/users/sessions").
		JSON(map[string]string{"email": usr.Email, "password": pw}).
		Expect(t).Status(http.StatusCreated).
		End().Response

	sessionID := ""
	for _, c := range res.Cookies() {
		if c.Name == "session_id" {
			sessionID = c.Value
		}
	}
	if sessionID == "" || sessionID == usr.SessionID {
		t.Fatalf("expected a new session ID, got %q (was %q)", sessionID, usr.SessionID)
	}

	update := func(name, token string) *apitest.Response {
		return apitest.New(name).
			Handler(testutil.Handler()).
			Patch("/api/users").
			Header("X-Csrf-Token", token).
			JSON(map[string]string{"firstName": "Iris"}).
			Cookie("session_id", sessionID).
			Expect(t)
	}

	update("write with the token of the previous session", staleToken).
		Status(http.StatusForbidden).
		Body(`{"message":"Forbidden"}`).
		End()

	res = apitest.New("read the user").
		Handler(testutil.Handler()).
		Get("/api/users").
		Cookie("session_id", sessionID).
		Expect(t).Status(http.StatusOK).
		End().Response

	freshToken := res.Header.Get("X-Csrf-Token")
	if freshToken == "" {
		t.Fatal("GET /api/users sent no X-Csrf-Token, so a page holding a stale " +
			"token cannot recover without reloading the document")
	}

	// A browser that shows a page from its history answers the page's API
	// reads from its cache too, so a stored response would hand back the
	// token of whichever session was current when it was stored.
	if got := res.Header.Get("Cache-Control"); got != "no-store" {
		t.Errorf("Cache-Control = %q, want %q", got, "no-store")
	}

	update("write with the refreshed token", freshToken).
		Status(http.StatusOK).
		Assert(jsonpath.Equal("$.user.firstName", "Iris")).
		End()
}

// The CSRF token in the GET /api/users response must stay unreadable to
// other websites: they get no CORS grant at all, and the extension origins
// that do get one are neither allowed credentials (so the session cookie is
// not honored for them) nor allowed to read the X-Csrf-Token header.
func TestUserCSRFTokenIsNotExposedCrossOrigin(t *testing.T) {
	ctx := context.Background()
	usr, _ := testutil.NewUser(t, ctx)

	tests := []struct {
		Name              string
		GivenOrigin       string
		ExpectAllowOrigin string
	}{
		{
			Name:        "another website",
			GivenOrigin: "https://evil.example",
		},
		{
			Name:              "browser extension",
			GivenOrigin:       "chrome-extension://abcdef",
			ExpectAllowOrigin: "chrome-extension://abcdef",
		},
	}

	for _, tcase := range tests {
		t.Run(tcase.Name, func(t *testing.T) {
			res := apitest.New(tcase.Name).
				Handler(testutil.Handler()).
				Get("/api/users").
				Header("Origin", tcase.GivenOrigin).
				Cookie("session_id", usr.SessionID).
				Expect(t).Status(http.StatusOK).
				End().Response

			if got := res.Header.Get("Access-Control-Allow-Origin"); got != tcase.ExpectAllowOrigin {
				t.Errorf("Access-Control-Allow-Origin = %q, want %q", got, tcase.ExpectAllowOrigin)
			}

			for _, name := range []string{
				"Access-Control-Allow-Credentials",
				"Access-Control-Expose-Headers",
			} {
				if got := res.Header.Get(name); got != "" {
					t.Errorf("%s = %q, want it unset", name, got)
				}
			}
		})
	}
}
