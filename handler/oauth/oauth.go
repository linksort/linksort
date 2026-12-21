package oauth

import (
	"context"
	"embed"
	"html/template"
	"net/http"
	"net/url"
	"strings"
	"time"
	"unicode"

	"github.com/gorilla/mux"
	"github.com/linksort/linksort/errors"
	"github.com/linksort/linksort/log"
	"github.com/linksort/linksort/model"
	"github.com/linksort/linksort/payload"
)

//go:embed templates/*.html
var f embed.FS

type Config struct {
	OAuthController interface {
		Authenticate(context.Context, *OAuthAuthRequest) (*model.User, error)
	}
	AuthController interface {
		WithCookie(context.Context, string) (*model.User, error)
	}
	CSRF interface {
		CSRF() []byte
		VerifyCSRF(token string, expiry time.Duration) error
	}
}

type config struct {
	*Config
	template *template.Template
}

func Handler(c *Config) *mux.Router {
	cc := config{Config: c}

	cc.template = template.Must(template.ParseFS(f, "templates/oauth.html"))

	r := mux.NewRouter()
	r.Use(withPrivateResponse)

	r.HandleFunc("/oauth", cc.OauthForm).Methods("GET")
	r.HandleFunc("/oauth", cc.Oauth).Methods("POST")

	return r
}

// errInvalidRedirectURI leaves out the URI, which can carry a token. The
// request's access log line has the redacted address.
var errInvalidRedirectURI = errors.Str("invalid redirect uri")

type OAuthAuthRequest struct {
	Email    string `json:"email" validate:"required,email"`
	Password string `json:"password" validate:"required,min=6,max=128"`
}

func (s *config) Oauth(w http.ResponseWriter, r *http.Request) {
	if err := s.CSRF.VerifyCSRF(r.FormValue("csrf"), time.Hour); err != nil {
		s.handleError(w, r, err, "You ran out of time. Please refresh the page and try again.")
		return
	}

	redirectURI := r.URL.Query().Get("redirect_uri")
	if !isAllowedRedirectURI(redirectURI) {
		s.handleError(w, r, errInvalidRedirectURI, "Invalid redirect URI.")
		return
	}

	req := &OAuthAuthRequest{
		Email:    r.FormValue("email"),
		Password: r.FormValue("password"),
	}

	if err := payload.Valid(req); err != nil {
		s.handleError(w, r, err, "Invalid credentials given.")
		return
	}

	usr, err := s.OAuthController.Authenticate(r.Context(), req)
	if err != nil {
		s.handleError(w, r, err, "Invalid credentials given.")
		return
	}

	s.redirectWithToken(w, r, redirectURI, usr.Token)
}

func (s *config) OauthForm(w http.ResponseWriter, r *http.Request) {
	redirectURI := r.URL.Query().Get("redirect_uri")
	if !isAllowedRedirectURI(redirectURI) {
		s.handleError(w, r, errInvalidRedirectURI, "Invalid redirect URI.")
		return
	}

	c, err := r.Cookie("session_id")
	if err == nil {
		if user, err := s.AuthController.WithCookie(r.Context(), c.Value); err == nil {
			s.redirectWithToken(w, r, redirectURI, user.Token)
			return
		}
	}

	s.render(w, r, "")
}

func (s *config) handleError(w http.ResponseWriter, r *http.Request, err error, message string) {
	log.FromRequest(r).Print(err)

	s.render(w, r, message)
}

// render writes the sign-in page, with the error message if there is one.
// The analytics script reports the page's address, so the page leaves the
// script out when that address carries a token, as it does where the browser
// extensions land after signing in.
func (s *config) render(w http.ResponseWriter, r *http.Request, errMessage string) {
	data := map[string]string{
		"RedirectURI": r.URL.Query().Get("redirect_uri"),
		"CSRF":        string(s.CSRF.CSRF()),
	}

	if errMessage != "" {
		data["IsError"] = "1"
		data["Error"] = errMessage
	}

	if carriesToken := log.RedactQuery(r.URL.RawQuery) != r.URL.RawQuery; carriesToken {
		data["NoAnalytics"] = "1"
	}

	if err := s.template.Execute(w, data); err != nil {
		log.Alarm(err)
		http.Error(w, err.Error(), http.StatusInternalServerError)
	}
}

// withPrivateResponse keeps OAuth responses, which can carry the user's API
// token in their address or Location header, out of caches and Referer headers.
func withPrivateResponse(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Cache-Control", "no-store")
		w.Header().Set("Referrer-Policy", "no-referrer")
		next.ServeHTTP(w, r)
	})
}

// isAllowedRedirectURI reports whether the sign-in flow may send the user's
// API token to the given URI. It accepts the iOS app's callback and any path
// on https://linksort.com, which is what the browser extensions use. Browser
// extension builds have sent both "https://linksort.com/oauth" and
// "https://linksort.com/", so the path is not pinned.
func isAllowedRedirectURI(s string) bool {
	if s == "" || strings.ContainsAny(s, "\\") || strings.IndexFunc(s, unicode.IsControl) >= 0 {
		return false
	}

	if s == "linksort://oauth-callback" {
		return true
	}

	u, err := url.Parse(s)
	if err != nil {
		return false
	}

	return u.Scheme == "https" &&
		u.Opaque == "" &&
		u.User == nil &&
		u.Host == "linksort.com" &&
		u.Fragment == "" &&
		(u.Path == "" || strings.HasPrefix(u.Path, "/"))
}

// redirectWithToken redirects to an allowed redirect URI with the token added
// to its query.
func (s *config) redirectWithToken(w http.ResponseWriter, r *http.Request, redirectURI, token string) {
	u, err := url.Parse(redirectURI)
	if err != nil {
		s.handleError(w, r, err, "Invalid redirect URI.")
		return
	}

	q := u.Query()
	q.Set("token", token)
	u.RawQuery = q.Encode()

	http.Redirect(w, r, u.String(), http.StatusFound)
}
