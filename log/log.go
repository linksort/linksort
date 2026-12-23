// Package log provides helpers for logging and error reporting.
package log

import (
	"context"
	"encoding/hex"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"os"
	"regexp"
	"strings"
	"time"

	"github.com/aws/aws-sdk-go-v2/service/cloudwatchlogs"
	raven "github.com/getsentry/raven-go"
	"github.com/linksort/linksort/errors"
	"github.com/rs/zerolog"
	"github.com/rs/zerolog/hlog"
)

// nolint
var (
	_logger zerolog.Logger
	_sink   *sink
)

func ConfigureGlobalLogger(ctx context.Context, isProd bool, cwlogsClient *cloudwatchlogs.Client) {
	_logger = zerolog.New(resolveWriter(ctx, isProd, cwlogsClient)).With().Timestamp().Logger()
}

// WriteTo makes the global logger write to w, without timestamps, and returns
// the function that puts the previous logger back. Tests use it to read what
// was logged; handlers log to the logger that was global when they were made.
func WriteTo(w io.Writer) (restore func()) {
	saved := _logger
	_logger = zerolog.New(w)

	return func() { _logger = saved }
}

func CleanUp() {
	if _sink != nil {
		_sink.flush()
	}
}

// Print logs to stderr.
func Print(v ...interface{}) {
	_logger.Print(v...)
}

// Printf logs to stderr with a format string.
func Printf(format string, i ...interface{}) {
	_logger.Printf(format, i...)
}

// Fatal is equivalent to Print() followed by a call to panic().
func Panicf(format string, i ...interface{}) {
	_logger.Printf(format, i...)
	panic(fmt.Sprintf(format, i...))
}

// Fatal is equivalent to Print() followed by a call to os.Exit(1).
func Fatal(v ...interface{}) {
	_logger.Fatal().Msg(fmt.Sprint(v...))
}

// Alarm logs the error to stderr and triggers an alarm.
func Alarm(err error) {
	raven.CaptureError(err, nil)
	_logger.Error().Msg(err.Error())
}

// AlarmWithContext logs the error to stderr and triggers an alarm that includes information,
// such as the request ID, from the given context.
func AlarmWithContext(ctx context.Context, err error) {
	FromContext(ctx).Print(err.Error())
	raven.CaptureError(errors.E(errors.Opf("RequestID=%s", RequestIDFromContext(ctx)), err), nil)
}

type Printer interface {
	Print(v ...interface{})
	Printf(format string, i ...interface{})
	WithContext(ctx context.Context) context.Context
}

// FromContext returns a Printer from the given request.
func FromRequest(r *http.Request) Printer {
	return hlog.FromRequest(r)
}

// FromContext returns a Printer from the given context. A context that does
// not belong to a request gets the global logger.
func FromContext(ctx context.Context) Printer {
	return fromContext(ctx)
}

// UpdateContext adds a key-value pair to the logger's context.
func UpdateContext(ctx context.Context, key, value string) {
	zerolog.Ctx(ctx).UpdateContext(func(c zerolog.Context) zerolog.Context {
		return c.Str(key, value)
	})
}

// WithAccessLogging prints access logs for the given handler.
func WithAccessLogging(h http.Handler) http.Handler {
	return hlog.NewHandler(_logger)(
		hlog.AccessHandler(func(r *http.Request, status, size int, duration time.Duration) {
			hlog.FromRequest(r).Info().
				Str("Method", r.Method).
				Str("UserAgent", r.UserAgent()).
				Str("IP", r.Header.Get("X-Forwarded-For")).
				Str("URL", redactURL(r.URL)).
				Int("Status", status).
				Int("Size", size).
				Dur("Duration", duration).
				Msg("")
		})(
			hlog.RequestIDHandler("RequestID", "X-Request-ID")(
				h,
			),
		),
	)
}

// redacted replaces a value that must not be logged.
const redacted = "REDACTED"

// maxUnescapes bounds how many layers of percent-encoding throughEncoding
// looks through. One layer is a URL carried in a parameter such as
// "redirect_uri".
const maxUnescapes = 3

// tokenAssignment matches a token parameter inside another value, such as
// "token=" or "access_token=". Only characters of a parameter name may stand
// between "token" and "=", so that a search for "tokenizer x=1" is kept.
var tokenAssignment = regexp.MustCompile(`(?i)token[\w.\-\[\]]*=`)

// percentEscape matches one percent-encoded byte.
var percentEscape = regexp.MustCompile(`%[0-9A-Fa-f]{2}`)

// RedactQuery returns the raw query with every value that may hold a token
// replaced, because the sign-in flow puts the user's API token there. A value
// is replaced when its parameter is named like a token or when the value
// itself carries a token parameter, as a URL in "redirect_uri" can. In a
// signed link (see magic.Client.Link) every value is replaced, because the
// link gives access to the account.
func RedactQuery(rawQuery string) string {
	q, err := url.ParseQuery(rawQuery)
	signed := q.Has("u") && q.Has("s")

	if err != nil {
		if signed || throughEncoding(rawQuery, mentionsToken) {
			// The query might still hold a token, so drop all of it.
			return redacted
		}

		return rawQuery
	}

	changed := false

	for name, values := range q {
		for i, v := range values {
			if signed || mentionsToken(name) || throughEncoding(v, tokenAssignment.MatchString) {
				values[i] = redacted
				changed = true
			}
		}
	}

	if !changed {
		return rawQuery
	}

	return q.Encode()
}

// redactURL returns the URL as a string with its query redacted by
// RedactQuery.
func redactURL(u *url.URL) string {
	if u == nil {
		return ""
	}

	c := *u
	c.RawQuery = RedactQuery(u.RawQuery)

	return c.String()
}

func mentionsToken(s string) bool {
	return strings.Contains(strings.ToLower(s), "token")
}

// throughEncoding reports whether match holds for s as it is or under its
// percent-encoding, as it would for a URL nested in a parameter. A value still
// encoded after maxUnescapes layers counts as a match, because what it holds
// is unknown.
func throughEncoding(s string, match func(string) bool) bool {
	for i := 0; i < maxUnescapes; i++ {
		if match(s) {
			return true
		}

		unescaped := unescape(s)
		if unescaped == s {
			return false
		}

		s = unescaped
	}

	return match(s) || unescape(s) != s
}

// unescape removes one layer of percent-encoding. Unlike url.QueryUnescape it
// skips malformed escapes rather than failing, so that one of them cannot
// hide the rest of the value.
func unescape(s string) string {
	return percentEscape.ReplaceAllStringFunc(s, func(e string) string {
		b, err := hex.DecodeString(e[1:])
		if err != nil {
			return e
		}

		return string(b)
	})
}

// RequestIDFromContext gets the request's ID from the context, if there is one.
func RequestIDFromContext(ctx context.Context) string {
	id, ok := hlog.IDFromCtx(ctx)
	if ok {
		return id.String()
	}

	return "missing-request-id"
}

func resolveWriter(ctx context.Context, isProd bool, cwlogsClient *cloudwatchlogs.Client) io.Writer {
	if isProd {
		_sink = newCloudwatchSink(ctx, os.Stderr, cwlogsClient)
		return _sink
	}
	return zerolog.ConsoleWriter{Out: os.Stderr}
}
