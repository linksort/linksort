package frontend

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/http/httputil"
	"os"
	"path/filepath"
	"strings"
	"syscall"

	"github.com/gorilla/handlers"
	"github.com/gorilla/mux"

	"github.com/linksort/linksort/cookie"
	"github.com/linksort/linksort/errors"
	"github.com/linksort/linksort/log"
	"github.com/linksort/linksort/magic"
	"github.com/linksort/linksort/model"
)

var applicationRoutes = map[string]bool{
	"sign-in":                    true,
	"sign-up":                    true,
	"forgot-password":            true,
	"forgot-password-sent-email": true,
	"change-password":            true,
	"links":                      true,
	"extensions":                 true,
	"graph":                      true,
	"account":                    true,
}

var staticExts = []string{".js", ".css", ".png", ".jpg", ".jpeg"}

type Config struct {
	FrontendProxyHostname string
	FrontendProxyPort     string
	Magic                 *magic.Client
	AuthController        interface {
		WithCookie(context.Context, string) (*model.User, error)
		WithToken(context.Context, string) (*model.User, error)
	}
}

func Server(c *Config) http.Handler {
	r := mux.NewRouter()

	r.Use(c.withIndexHandler(), with404Handler("./assets", "404.html"))
	r.PathPrefix("/").Handler(http.FileServer(http.Dir("./assets")))

	return handlers.CompressHandler(r)
}

func ReverseProxy(c *Config) http.Handler {
	return &httputil.ReverseProxy{
		Director: func(r *http.Request) {
			r.URL.Scheme = "http"
			r.URL.Host = fmt.Sprintf("%s:%s", c.FrontendProxyHostname, c.FrontendProxyPort)
			delete(r.Header, "Accept-Encoding")
		},
		ModifyResponse: func(r *http.Response) error {
			if r.Request.URL.Path != "/sockjs-node" &&
				strings.HasPrefix(r.Header.Get("Content-Type"), "text/html") {
				op := errors.Op("ReverseProxy.ModifyResponse")

				b, err := io.ReadAll(r.Body)
				if err != nil {
					return errors.E(op, err)
				}

				if err := r.Body.Close(); err != nil {
					return errors.E(op, err)
				}

				d, _, err := c.getUserData(r.Request)
				if err != nil {
					return errors.E(op, err)
				}

				// Set session cookie if a new session was created (e.g., from Bearer token)
				if d.sessionID != "" {
					r.Header.Add("Set-Cookie", cookie.NewSessionCookie(r.Request.Host, d.sessionID).String())
				}

				b = bytes.Replace(b, []byte("//SERVER_DATA//"), d.userData, 1)
				b = bytes.Replace(b, []byte("//CSRF//"), d.csrf, 1)
				r.Body = io.NopCloser(bytes.NewReader(b))
				r.ContentLength = int64(len(b))
				r.StatusCode = http.StatusOK
				r.Header.Add("Cache-Control", "no-cache")
				r.Header.Del("ETag")
				r.Header.Del("X-Powered-By")
			}

			return nil
		},
	}
}

func (c *Config) withIndexHandler() mux.MiddlewareFunc {
	dat, err := os.ReadFile("./assets/app.html")
	if err != nil {
		panic(err)
	}

	return func(next http.Handler) http.Handler {
		return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			if isAppRoute := isApplicationRoute(r.URL.Path); isIndexRoute(r.URL.Path) || isAppRoute {
				d, found, err := c.getUserData(r)
				if err != nil {
					log.FromRequest(r).Print(err)
					lserr := new(errors.Error)
					if errors.As(err, &lserr) && lserr.Status() == http.StatusBadRequest {
						http.Error(w, "Invalid request", http.StatusBadRequest)
						return
					}
					http.Error(w, "Uh oh!", http.StatusInternalServerError)
					return
				}

				if found || isAppRoute {
					// Set session cookie if a new session was created (e.g., from Bearer token)
					if d.sessionID != "" {
						cookie.SetSession(r, w, d.sessionID)
					}

					b := make([]byte, len(dat))
					_ = copy(b, dat)
					b = bytes.Replace(b, []byte("//SERVER_DATA//"), d.userData, 1)
					b = bytes.Replace(b, []byte("//CSRF//"), d.csrf, 1)

					w.Header().Add("Cache-Control", "no-cache")
					w.WriteHeader(http.StatusOK)

					_, err = w.Write(b)
					if err != nil {
						log.FromRequest(r).Print(err)
						http.Error(w, "Uh oh!", http.StatusInternalServerError)
					}

					return
				}
			}

			next.ServeHTTP(w, r)
		})
	}
}

func with404Handler(assetsPath, notFoundPath string) mux.MiddlewareFunc {
	notFoundPage, err := os.ReadFile(filepath.Join(assetsPath, notFoundPath))
	if err != nil {
		panic(err)
	}

	return func(next http.Handler) http.Handler {
		return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			// get the absolute path to prevent directory traversal
			path, err := filepath.Abs(r.URL.Path)
			if err != nil {
				// if we failed to get the absolute path respond with a 400 bad request
				// and stop
				log.FromRequest(r).Print(err)
				http.Error(w, "Uh oh!", http.StatusBadRequest)

				return
			}

			// prepend the path with the path to the static directory
			path = filepath.Join(assetsPath, path)

			// check whether a file exists at the given path. ENOTDIR means the path
			// continues below a file, such as /app.js/app.js.map, and ENAMETOOLONG
			// means a part of it is longer than a file name can be.
			_, err = os.Stat(path)
			if os.IsNotExist(err) || errors.Is(err, syscall.ENOTDIR) || errors.Is(err, syscall.ENAMETOOLONG) {
				w.Header().Set("Content-Type", "text/html; charset=utf-8")
				w.WriteHeader(http.StatusNotFound)
				if _, err := w.Write(notFoundPage); err != nil {
					log.FromRequest(r).Print(err)
				}

				return
			} else if err != nil {
				// if we got an error (that wasn't that the file doesn't exist) stating the
				// file, return a 500 internal server error and stop
				log.FromRequest(r).Print(err)
				http.Error(w, "Uh oh!", http.StatusInternalServerError)

				return
			}

			// at this point, anything being served should be static
			for _, ext := range staticExts {
				if strings.HasSuffix(path, ext) {
					w.Header().Add("Cache-Control", "max-age=31536000")
				}
			}

			next.ServeHTTP(w, r)
		})
	}
}

type getUserDataResponse struct {
	userData  json.RawMessage
	csrf      []byte
	sessionID string
}

func (c *Config) getUserData(r *http.Request) (*getUserDataResponse, bool, error) {
	op := errors.Op("getUserData")

	// Check for Authorization header with Bearer token
	authHeader := r.Header.Get("Authorization")
	if authHeader != "" && strings.HasPrefix(authHeader, "Bearer ") {
		token := strings.TrimPrefix(authHeader, "Bearer ")

		usr, err := c.AuthController.WithToken(r.Context(), token)
		if err != nil {
			lserr := new(errors.Error)
			if errors.As(err, &lserr) && lserr.Status() == http.StatusInternalServerError {
				return nil, false, errors.E(op, err)
			}
			// Return error for invalid bearer token
			return nil, false, errors.E(op, err, http.StatusBadRequest, errors.M{
				"message": "Invalid request",
			})
		}

		// Token is valid, return user data with session ID for cookie setting
		encodedUser, err := json.Marshal(struct {
			User *model.User `json:"user"`
		}{usr})
		if err != nil {
			return nil, false, errors.E(op, err)
		}

		return &getUserDataResponse{
			userData:  encodedUser,
			csrf:      c.Magic.UserCSRF(usr.SessionID),
			sessionID: usr.SessionID,
		}, true, nil
	}

	cookie, err := r.Cookie("session_id")
	if err != nil {
		if errors.Is(err, http.ErrNoCookie) {
			return &getUserDataResponse{
				userData: json.RawMessage("{}"),
				csrf:     c.Magic.CSRF(),
			}, false, nil
		}

		return nil, false, errors.E(op, err)
	}

	usr, err := c.AuthController.WithCookie(r.Context(), cookie.Value)
	if err != nil {
		lserr := new(errors.Error)
		if errors.As(err, &lserr) && lserr.Status() == http.StatusInternalServerError {
			return nil, false, errors.E(op, err)
		}

		return &getUserDataResponse{
			userData: json.RawMessage("{}"),
			csrf:     c.Magic.CSRF(),
		}, false, nil
	}

	encodedUser, err := json.Marshal(struct {
		User *model.User `json:"user"`
	}{usr})
	if err != nil {
		return nil, false, errors.E(op, err)
	}

	return &getUserDataResponse{
		userData: encodedUser,
		csrf:     c.Magic.UserCSRF(usr.SessionID),
	}, true, nil
}

func isApplicationRoute(path string) bool {
	split := strings.Split(path, "/")
	if len(split) > 1 {
		_, ok := applicationRoutes[split[1]]

		return ok
	}

	return false
}

func isIndexRoute(path string) bool {
	p := strings.Trim(path, "/")
	return p == "" || p == "index.html"
}
