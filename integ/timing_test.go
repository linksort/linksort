package integ_test

import (
	"bytes"
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/linksort/linksort/analyze"
	"github.com/linksort/linksort/errors"
	"github.com/linksort/linksort/handler"
	"github.com/linksort/linksort/log"
	"github.com/linksort/linksort/log/logtest"
	"github.com/linksort/linksort/model"
	"github.com/linksort/linksort/testutil"
)

// interruptedLinkCreator is a LinkStore whose CreateLink can be interfered
// with, which lets a test act while a save is inside its transaction.
type interruptedLinkCreator struct {
	model.LinkStore
	createLink func(ctx context.Context, create func() (*model.Link, error)) (*model.Link, error)
}

func (s *interruptedLinkCreator) CreateLink(ctx context.Context, l *model.Link) (*model.Link, error) {
	return s.createLink(ctx, func() (*model.Link, error) { return s.LinkStore.CreateLink(ctx, l) })
}

// requestLines returns the lines logged for the request with the given ID, in
// order, and the position among them of the access log line that ended it.
func requestLines(t *testing.T, rec *logtest.Recorder, requestID string) (lines []logtest.Line, access int) {
	t.Helper()

	access = -1

	for _, l := range rec.Lines(t) {
		if l.Str("RequestID") != requestID {
			continue
		}

		if _, ok := l["Duration"]; ok {
			access = len(lines)
		}

		lines = append(lines, l)
	}

	if access < 0 {
		t.Fatalf("no access log line for request %s in:\n%s", requestID, rec)
	}

	return lines, access
}

func saveLink(t *testing.T, h http.Handler, ctx context.Context, usr *model.User, url string) *httptest.ResponseRecorder {
	t.Helper()

	body, err := json.Marshal(map[string]string{"url": url})
	if err != nil {
		t.Fatal(err)
	}

	req := httptest.NewRequest(http.MethodPost, "/api/links", bytes.NewReader(body)).WithContext(ctx)
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("X-Csrf-Token", testutil.UserCSRF(usr.SessionID))
	req.AddCookie(&http.Cookie{Name: "session_id", Value: usr.SessionID})

	res := httptest.NewRecorder()
	h.ServeHTTP(res, req)

	return res
}

// Saving a link logs how long its steps took under the request's ID: those
// that the client waited for before the access log line, and those that the
// response does not wait for marked as background work. Neither is stopped
// by a client that goes away.
func TestSaveLinkLogsItsSteps(t *testing.T) {
	const linkURL = "https://timing.example.com/private-path"

	usr, _ := testutil.NewUser(t, context.Background())
	rec := logtest.Capture(t)

	ctx, clientGoesAway := context.WithCancel(context.Background())
	defer clientGoesAway()

	store := new(interruptedLinkCreator)
	store.createLink = func(_ context.Context, create func() (*model.Link, error)) (*model.Link, error) {
		clientGoesAway()

		return create()
	}

	h := testutil.HandlerWith(func(c *handler.Config) {
		store.LinkStore = c.LinkStore
		c.LinkStore = store
	})

	answered := make(chan struct{})
	gathered := make(chan error, 1)

	testutil.Analyzer().SetGatherCorpusHook(func(ctx context.Context, url string) (*analyze.Response, error) {
		// This work starts before the response is written, so its lines
		// can come on either side of the access log line. Here it waits
		// for the response, which also means the request's context is done.
		<-answered
		log.Step(ctx, "content provider test")(nil)
		gathered <- ctx.Err()

		return &analyze.Response{URL: url}, nil
	})
	t.Cleanup(func() { testutil.Analyzer().SetGatherCorpusHook(nil) })

	res := saveLink(t, h, ctx, usr, linkURL)
	close(answered)

	if res.Code != http.StatusCreated {
		t.Fatalf("status: got %d want %d: %s", res.Code, http.StatusCreated, res.Body)
	}

	select {
	case err := <-gathered:
		if err != nil {
			t.Errorf("the background work was canceled with the request: %v", err)
		}
	case <-time.After(10 * time.Second):
		t.Fatal("the background work did not run")
	}

	// The background line is written before the hook reports back.
	lines, access := requestLines(t, rec, res.Header().Get("X-Request-ID"))

	position := map[string]int{}

	for i, l := range lines {
		step := l.Str("Step")
		if step == "" {
			continue
		}

		position[step] = i

		if l.Str("Outcome") != "ok" {
			t.Errorf("step = %v, want outcome ok", l)
		}

		for _, v := range l {
			if s, _ := v.(string); strings.Contains(s, "timing.example.com") || strings.Contains(s, "private-path") {
				t.Errorf("step line has the saved address: %v", l)
			}
		}

		if background, _ := l["Background"].(bool); background != (step == "content provider test") {
			t.Errorf("Background = %v on %v", l["Background"], l)
		}
	}

	if i, ok := position["database transaction"]; !ok || i > access {
		t.Errorf("database transaction at %d, want before the access log line at %d:\n%s", i, access, rec)
	}
	if _, ok := position["content provider test"]; !ok {
		t.Errorf("no background step:\n%s", rec)
	}
}

// The runbook's query for errors takes the last message of a request to be
// its error, so the lines for steps must come before it.
func TestFailedSaveLogsItsErrorLast(t *testing.T) {
	usr, _ := testutil.NewUser(t, context.Background())
	rec := logtest.Capture(t)
	alarms := testutil.CaptureAlarms(t)

	store := new(interruptedLinkCreator)
	store.createLink = func(context.Context, func() (*model.Link, error)) (*model.Link, error) {
		return nil, errors.Str("the database is on fire")
	}

	h := testutil.HandlerWith(func(c *handler.Config) {
		store.LinkStore = c.LinkStore
		c.LinkStore = store
	})

	res := saveLink(t, h, context.Background(), usr, "https://timing.example.com/failed")
	if res.Code != http.StatusInternalServerError {
		t.Fatalf("status: got %d want %d: %s", res.Code, http.StatusInternalServerError, res.Body)
	}

	_ = alarms()

	lines, access := requestLines(t, rec, res.Header().Get("X-Request-ID"))

	var step, lastMessage = -1, ""

	for i, l := range lines[:access] {
		if l.Str("Step") == "database transaction" {
			step = i

			if l.Str("Outcome") != "error" {
				t.Errorf("step = %v, want outcome error", l)
			}
			if strings.Contains(l.Str("message"), "on fire") {
				t.Errorf("step line quotes the error: %v", l)
			}
		}

		if m := l.Str("message"); m != "" {
			lastMessage = m
		}
	}

	if step < 0 {
		t.Errorf("no database transaction step before the access log line:\n%s", rec)
	}
	if !strings.Contains(lastMessage, "the database is on fire") {
		t.Errorf("last message = %q, want the error", lastMessage)
	}
}

func TestSummarizeLinkLogsTheModelCall(t *testing.T) {
	usr, _ := testutil.NewUser(t, context.Background())
	lnk := newSummarizableLink(t, usr)
	rec := logtest.Capture(t)
	h := testutil.HandlerWith(func(*handler.Config) {})

	req := httptest.NewRequest(http.MethodPost, "/api/links/"+lnk.ID+"/summarize", nil)
	req.Header.Set("X-Csrf-Token", testutil.UserCSRF(usr.SessionID))
	req.AddCookie(&http.Cookie{Name: "session_id", Value: usr.SessionID})

	res := httptest.NewRecorder()
	h.ServeHTTP(res, req)

	if res.Code != http.StatusOK {
		t.Fatalf("status: got %d want %d: %s", res.Code, http.StatusOK, res.Body)
	}

	lines, access := requestLines(t, rec, res.Header().Get("X-Request-ID"))

	for _, l := range lines[:access] {
		if l.Str("Step") == "summary model call" {
			if l.Str("Outcome") != "ok" {
				t.Errorf("step = %v, want outcome ok", l)
			}

			return
		}
	}

	t.Errorf("no summary model call step before the access log line:\n%s", rec)
}
