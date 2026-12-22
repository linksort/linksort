package log_test

import (
	"context"
	"fmt"
	"net/url"
	"strings"
	"testing"
	"time"

	"github.com/linksort/linksort/errors"
	"github.com/linksort/linksort/log"
	"github.com/linksort/linksort/log/logtest"
)

// timeoutError is a net.Error that timed out, like the one an HTTP client
// returns when its own timeout runs out.
type timeoutError struct{}

func (timeoutError) Error() string   { return "timed out" }
func (timeoutError) Timeout() bool   { return true }
func (timeoutError) Temporary() bool { return true }

func TestStep(t *testing.T) {
	const address = "https://private.example.com/page?secret=1"

	tests := []struct {
		Name          string
		GivenErr      error
		ExpectOutcome string
	}{
		{"no error", nil, "ok"},
		{"an error", errors.Str("boom"), "error"},
		{
			"an HTTP error, which quotes the address",
			&url.Error{Op: "Get", URL: address, Err: errors.Str("connection refused")},
			"error",
		},
		{"the deadline passed", fmt.Errorf("fetch: %w", context.DeadlineExceeded), "timeout"},
		{
			"the HTTP client timed out",
			fmt.Errorf("fetch: %w", &url.Error{Op: "Get", URL: address, Err: timeoutError{}}),
			"timeout",
		},
		{"canceled", errors.E(errors.Op("fetch"), context.Canceled), "canceled"},
	}

	for _, tc := range tests {
		t.Run(tc.Name, func(t *testing.T) {
			rec := new(logtest.Recorder)

			done := log.Step(rec.Context("req-1"), "page fetch")
			time.Sleep(2 * time.Millisecond)
			done(tc.GivenErr)

			lines := rec.Lines(t)
			if len(lines) != 1 {
				t.Fatalf("logged %d lines, want 1: %s", len(lines), rec)
			}

			l := lines[0]
			if l.Str("RequestID") != "req-1" || l.Str("Step") != "page fetch" || l.Str("Outcome") != tc.ExpectOutcome {
				t.Errorf("line = %v, want request req-1, step page fetch, outcome %s", l, tc.ExpectOutcome)
			}

			took, ok := l["StepDuration"].(float64)
			if !ok || took < 2 || took > 2000 {
				t.Errorf("StepDuration = %v, want milliseconds as a number", l["StepDuration"])
			}

			if want := fmt.Sprintf("page fetch took %d ms (%s)", int(took), tc.ExpectOutcome); l.Str("message") != want {
				t.Errorf("message = %q, want %q", l.Str("message"), want)
			}

			// These belong to the access log line that ends the request.
			for _, name := range []string{"Duration", "Status"} {
				if _, ok := l[name]; ok {
					t.Errorf("line has %s: %v", name, l)
				}
			}

			if tc.GivenErr != nil && strings.Contains(rec.String(), "example.com") {
				t.Errorf("line quotes the error: %s", rec)
			}
		})
	}
}

func TestDetachOutlivesTheRequest(t *testing.T) {
	tests := []struct {
		Name             string
		Detach           func(context.Context) context.Context
		ExpectBackground bool
	}{
		{"Detach", log.Detach, false},
		{"Background", log.Background, true},
	}

	for _, tc := range tests {
		t.Run(tc.Name, func(t *testing.T) {
			rec := new(logtest.Recorder)

			request, cancel := context.WithCancel(rec.Context("req-2"))
			detached := tc.Detach(request)
			cancel()

			if request.Err() == nil {
				t.Fatal("the request was not canceled")
			}
			if err := detached.Err(); err != nil {
				t.Fatalf("detached context was canceled with the request: %v", err)
			}

			// What the request learns later is not for the detached work.
			log.UpdateContext(request, "UserID", "user-1")

			log.FromContext(detached).Print("still going")
			log.Step(detached, "follow-up")(nil)

			lines := rec.Lines(t)
			if len(lines) != 2 {
				t.Fatalf("logged %d lines, want 2: %s", len(lines), rec)
			}

			for _, l := range lines {
				if l.Str("RequestID") != "req-2" {
					t.Errorf("line lost the request ID: %v", l)
				}
				if got, _ := l["Background"].(bool); got != tc.ExpectBackground {
					t.Errorf("Background = %v, want %t: %v", l["Background"], tc.ExpectBackground, l)
				}
				if _, ok := l["UserID"]; ok {
					t.Errorf("line has a field added to the request after detaching: %v", l)
				}
			}
		})
	}
}

func TestContextWithoutRequestLogsGlobally(t *testing.T) {
	rec := logtest.Capture(t)
	ctx := context.Background()

	log.FromContext(ctx).Print("from nowhere")
	log.Step(ctx, "startup")(nil)
	log.Step(log.Background(ctx), "sweep")(nil)

	lines := rec.Lines(t)
	if len(lines) != 3 {
		t.Fatalf("logged %d lines, want 3: %s", len(lines), rec)
	}

	if lines[0].Str("message") != "from nowhere" || lines[1].Str("Step") != "startup" {
		t.Errorf("lines = %v", lines)
	}
	if got, _ := lines[2]["Background"].(bool); !got || lines[2].Str("Step") != "sweep" {
		t.Errorf("background line = %v", lines[2])
	}
}
