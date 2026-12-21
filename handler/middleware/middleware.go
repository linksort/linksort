package middleware

import (
	"context"
	"fmt"
	"net/http"
	"net/url"
	"runtime/debug"
	"strings"
	"time"

	"github.com/getsentry/raven-go"

	"github.com/linksort/linksort/cookie"
	"github.com/linksort/linksort/errors"
	"github.com/linksort/linksort/log"
	"github.com/linksort/linksort/model"
	"github.com/linksort/linksort/payload"
)

type contextKey int

const (
	_userKey         contextKey = iota
	_userCsrfTimeout            = time.Hour * 24 * 7
	_csrfTimeout                = time.Hour * 24
)

// WithUser adds the authenticated user to the context and validates her CSRF
// token if the incoming request is a write request. If the user cannot be
// found, then a 401 unauthorized response is returned.
func WithUser(auth interface {
	WithCookie(context.Context, string) (*model.User, error)
	WithToken(context.Context, string) (*model.User, error)
}, m interface {
	VerifyUserCSRF(string, string, time.Duration) error
}) func(http.Handler) http.Handler {
	return func(next http.Handler) http.Handler {
		return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			op := errors.Op("middleware.WithUser")
			ctx := r.Context()

			// If a token is in the headers, use that to authenticate. Otherwise,
			// default to cookie-based auth.
			if token, found := GetAuthBearerToken(r.Header); found {
				user, err := auth.WithToken(ctx, token)
				if err != nil {
					payload.WriteError(w, r, err)
					return
				}
				serveAs(user, next, w, r)
				return
			}

			c, err := r.Cookie("session_id")
			if err != nil {
				payload.WriteError(w, r, errors.E(op, err,
					http.StatusUnauthorized,
					errors.M{"message": "Unauthorized"}))
				return
			}

			user, err := auth.WithCookie(ctx, c.Value)
			if err != nil {
				cookie.UnsetSession(r, w)
				payload.WriteError(w, r, errors.E(op, err))
				return
			}

			if isWriteRequest(r.Method) {
				err = m.VerifyUserCSRF(
					r.Header.Get("X-Csrf-Token"), user.SessionID, _userCsrfTimeout)
				if err != nil {
					payload.WriteError(w, r, errors.E(op,
						http.StatusForbidden,
						errors.M{"message": "Forbidden"},
						errors.Str("invalid user csrf token")))
					return
				}
			}

			serveAs(user, next, w, r)
		})
	}
}

// WithBearerToken adds the authenticated user to the context using only the
// API token from the Authorization header. Unlike WithUser, there is no
// fallback to cookie-based auth, so handlers behind this middleware carry no
// ambient browser credentials and need no CSRF protection. If the token is
// missing or invalid, a 401 unauthorized response is returned.
func WithBearerToken(auth interface {
	WithToken(context.Context, string) (*model.User, error)
}) func(http.Handler) http.Handler {
	return func(next http.Handler) http.Handler {
		return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			op := errors.Op("middleware.WithBearerToken")
			ctx := r.Context()

			token, found := GetAuthBearerToken(r.Header)
			if !found || strings.TrimSpace(token) == "" {
				w.Header().Set("WWW-Authenticate", "Bearer")
				payload.WriteError(w, r, errors.E(op,
					errors.Str("missing bearer token"),
					http.StatusUnauthorized,
					errors.M{"message": "Unauthorized"}))

				return
			}

			user, err := auth.WithToken(ctx, token)
			if err != nil {
				// nolint
				if cr, ok := err.(payload.ClientReporter); ok && cr.Status() == http.StatusUnauthorized {
					w.Header().Set("WWW-Authenticate", `Bearer error="invalid_token"`)
				}

				payload.WriteError(w, r, errors.E(op, err))

				return
			}

			serveAs(user, next, w, r)
		})
	}
}

// serveAs calls the next handler with the authenticated user in the context.
func serveAs(user *model.User, next http.Handler, w http.ResponseWriter, r *http.Request) {
	ctx := r.Context()

	log.UpdateContext(ctx, "UserID", user.ID)
	next.ServeHTTP(w, r.WithContext(context.WithValue(ctx, _userKey, user)))
}

// WithCSRF validates the X-Csrf-Token header for anonymous users.
func WithCSRF(m interface {
	VerifyCSRF(string, time.Duration) error
}) func(http.Handler) http.Handler {
	return func(next http.Handler) http.Handler {
		return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			var op errors.Op = "middleware.WithCSRF"

			if isWriteRequest(r.Method) {
				token := r.Header.Get("X-Csrf-Token")

				err := m.VerifyCSRF(token, _csrfTimeout)
				if err != nil {
					payload.WriteError(w, r, errors.E(op,
						http.StatusForbidden,
						errors.M{"message": "Forbidden"},
						errors.Str("invalid csrf token")))

					return
				}
			}

			next.ServeHTTP(w, r)
		})
	}
}

// UserFromContext returns the User object that was added to the context via
// WithUser middleware.
func UserFromContext(ctx context.Context) *model.User {
	got := ctx.Value(_userKey)

	if u, ok := got.(*model.User); ok {
		return u
	}

	return &model.User{ID: "Anonymous"}
}

// GetAuthBearerToken extracts the Authorization Bearer token from request
// headers if present.
func GetAuthBearerToken(h http.Header) (string, bool) {
	if val := h.Get("Authorization"); val != "" && len(val) >= 7 {
		if strings.ToLower(val[:7]) == "bearer " {
			return val[7:], true
		}
	}

	return "", false
}

// IsExtensionOrigin reports whether the given origin is that of a browser
// extension. Extensions may make cross-origin requests to the API.
func IsExtensionOrigin(origin string) bool {
	return strings.HasPrefix(origin, "moz-extension://") ||
		strings.HasPrefix(origin, "chrome-extension://") ||
		strings.HasPrefix(origin, "safari-web-extension://")
}

// WithPanicHandling reports errors to Sentry and returns a 500 error to the user.
func WithPanicHandling(handler http.Handler) http.Handler {
	// This code is coped and slightly altered from
	// github.com/getsentry/raven-go@v0.2.0/http.go
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		defer func() {
			if rval := recover(); rval != nil {
				debug.PrintStack()
				rvalStr := fmt.Sprint(rval)
				var packet *raven.Packet
				if err, ok := rval.(error); ok {
					packet = raven.NewPacket(
						rvalStr,
						raven.NewException(errors.Str(rvalStr),
							raven.GetOrNewStacktrace(err, 2, 3, nil)),
						sentryRequest(r))
				} else {
					packet = raven.NewPacket(
						rvalStr,
						raven.NewException(errors.Str(rvalStr),
							raven.NewStacktrace(2, 3, nil)),
						sentryRequest(r))
				}
				raven.Capture(packet, nil)
				payload.WriteError(w, r, errors.Str(rvalStr))
			}
		}()

		handler.ServeHTTP(w, r)
	})
}

// sentryRequest describes the request for a Sentry report without the
// credentials it carries: the session cookie, the API and CSRF tokens in its
// headers, and any token in its query or in the address it was sent from.
// raven.NewHttp has already masked passwords and secrets in the query.
func sentryRequest(r *http.Request) *raven.Http {
	h := raven.NewHttp(r)
	h.Query = log.RedactQuery(h.Query)
	h.Cookies = ""

	for _, name := range []string{"Authorization", "Cookie", "X-Csrf-Token"} {
		delete(h.Headers, name)
	}

	if referer, ok := h.Headers["Referer"]; ok {
		if u, err := url.Parse(referer); err == nil {
			u.RawQuery = log.RedactQuery(u.RawQuery)
			h.Headers["Referer"] = u.String()
		} else {
			delete(h.Headers, "Referer")
		}
	}

	return h
}

func isWriteRequest(method string) bool {
	return method == http.MethodDelete ||
		method == http.MethodPatch ||
		method == http.MethodPost ||
		method == http.MethodPut
}
