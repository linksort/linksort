// Package logtest lets tests read what was logged.
package logtest

import (
	"bytes"
	"context"
	"encoding/json"
	"strings"
	"sync"
	"testing"

	"github.com/rs/zerolog"

	"github.com/linksort/linksort/log"
)

// A Line is one logged line, decoded from JSON.
type Line map[string]interface{}

// Str returns the line's string field of the given name, or "".
func (l Line) Str(name string) string {
	s, _ := l[name].(string)

	return s
}

// A Recorder keeps what is logged to it. It is safe to log to from several
// goroutines, as a request and the work it leaves behind do.
type Recorder struct {
	mu  sync.Mutex
	buf bytes.Buffer
}

// Capture makes the global logger write to a new Recorder until the test
// ends. Make the handler under test afterwards: handlers log to the logger
// that was global when they were made.
func Capture(t *testing.T) *Recorder {
	t.Helper()

	r := new(Recorder)
	t.Cleanup(log.WriteTo(r))

	return r
}

// Context returns a context that logs to r as a request with the given ID
// would.
func (r *Recorder) Context(requestID string) context.Context {
	l := zerolog.New(r).With().Str("RequestID", requestID).Logger()

	return l.WithContext(context.Background())
}

func (r *Recorder) Write(p []byte) (int, error) {
	r.mu.Lock()
	defer r.mu.Unlock()

	return r.buf.Write(p)
}

// String returns everything logged so far as it was written.
func (r *Recorder) String() string {
	r.mu.Lock()
	defer r.mu.Unlock()

	return r.buf.String()
}

// Lines returns the lines logged so far, in order.
func (r *Recorder) Lines(t *testing.T) []Line {
	t.Helper()

	var lines []Line

	for _, raw := range strings.Split(strings.TrimSpace(r.String()), "\n") {
		if raw == "" {
			continue
		}

		var l Line
		if err := json.Unmarshal([]byte(raw), &l); err != nil {
			t.Fatalf("logged line is not JSON: %s", raw)
		}

		lines = append(lines, l)
	}

	return lines
}

// Steps returns the step lines logged so far, in order.
func (r *Recorder) Steps(t *testing.T) []Line {
	t.Helper()

	var steps []Line

	for _, l := range r.Lines(t) {
		if _, ok := l["Step"]; ok {
			steps = append(steps, l)
		}
	}

	return steps
}

// Step returns the first line logged for the step of the given name, and
// fails the test if there is none.
func (r *Recorder) Step(t *testing.T, name string) Line {
	t.Helper()

	for _, l := range r.Steps(t) {
		if l.Str("Step") == name {
			return l
		}
	}

	t.Fatalf("no line for step %q in:\n%s", name, r.String())

	return nil
}
