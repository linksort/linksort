package analyze

import (
	"context"
	"errors"
	"net/http"
	"strings"
	"testing"

	"github.com/linksort/linksort/log/logtest"
)

// assertStep fails the test unless the step was logged once, for the
// request, with the outcome.
func assertStep(t *testing.T, rec *logtest.Recorder, name, outcome string) {
	t.Helper()

	var found int

	for _, l := range rec.Steps(t) {
		if l.Str("Step") != name {
			continue
		}

		found++

		if l.Str("Outcome") != outcome || l.Str("RequestID") != "req-1" {
			t.Errorf("step %q = %v, want outcome %s for request req-1", name, l, outcome)
		}
		if _, ok := l["StepDuration"].(float64); !ok {
			t.Errorf("step %q has no StepDuration: %v", name, l)
		}
	}

	if found != 1 {
		t.Errorf("step %q logged %d times, want once:\n%s", name, found, rec)
	}
}

// assertStepsSayNothingAbout fails the test if a step line has any of the
// given strings, such as the address or the title of the saved page.
func assertStepsSayNothingAbout(t *testing.T, rec *logtest.Recorder, secrets ...string) {
	t.Helper()

	assertLinesSayNothingAbout(t, rec.Steps(t), secrets...)
}

// assertNothingSaidAbout is assertStepsSayNothingAbout for every line that
// was logged, whether for a step or not.
func assertNothingSaidAbout(t *testing.T, rec *logtest.Recorder, secrets ...string) {
	t.Helper()

	assertLinesSayNothingAbout(t, rec.Lines(t), secrets...)
}

func assertLinesSayNothingAbout(t *testing.T, lines []logtest.Line, secrets ...string) {
	t.Helper()

	for _, l := range lines {
		for _, v := range l {
			s, _ := v.(string)

			for _, secret := range secrets {
				if strings.Contains(s, secret) {
					t.Errorf("line has %q: %v", secret, l)
				}
			}
		}
	}
}

// Saving a link logs how long each step took under the request's ID, even
// though the steps run on a context of their own so that a client that goes
// away does not stop them.
func TestDoLogsItsSteps(t *testing.T) {
	rec := new(logtest.Recorder)
	c := pageClient(t, http.StatusOK, "text/html; charset=utf-8", articleHTML("A private title"))

	// The client is gone before the work starts.
	ctx, cancel := context.WithCancel(rec.Context("req-1"))
	cancel()

	res, err := c.Do(ctx, &Request{URL: "https://example.com/private-path"})
	if err != nil {
		t.Fatal(err)
	}
	if res.Title != "A private title" {
		t.Fatalf("title = %q, want the page's own", res.Title)
	}

	assertStep(t, rec, "page fetch", "ok")
	assertStep(t, rec, "page parsing", "ok")
	assertStep(t, rec, "classification", "ok")
	assertNothingSaidAbout(t, rec, "example.com", "private-path", "A private title")

	// The status of the page is logged for the request as well.
	var status bool

	for _, l := range rec.Lines(t) {
		if strings.Contains(l.Str("message"), "got status code=200") && l.Str("RequestID") == "req-1" {
			status = true
		}
	}

	if !status {
		t.Errorf("the page's status was not logged for the request:\n%s", rec)
	}
}

// A save whose plan does not include automatic tags never calls the
// classifier, so there is no step to time.
func TestDoLogsNoClassificationStepWhenSkipped(t *testing.T) {
	rec := new(logtest.Recorder)
	c := pageClient(t, http.StatusOK, "text/html; charset=utf-8", articleHTML("A private title"))

	if _, err := c.Do(rec.Context("req-1"), &Request{URL: "https://example.com/a", SkipClassify: true}); err != nil {
		t.Fatal(err)
	}

	assertStep(t, rec, "page fetch", "ok")

	for _, l := range rec.Steps(t) {
		if l.Str("Step") == "classification" {
			t.Errorf("logged a classification step for a save that skipped it:\n%s", rec)
		}
	}
}

func TestDoLogsHowAFailedFetchEnded(t *testing.T) {
	tests := []struct {
		Name          string
		GivenErr      error
		ExpectOutcome string
	}{
		{"refused", errors.New("connection refused"), "error"},
		{"too slow", context.DeadlineExceeded, "timeout"},
	}

	for _, tc := range tests {
		t.Run(tc.Name, func(t *testing.T) {
			rec := new(logtest.Recorder)
			c := newClient(func() (*http.Response, error) { return nil, tc.GivenErr })

			// The link is saved all the same, with what the request says.
			if _, err := c.Do(rec.Context("req-1"), &Request{URL: "https://example.com/private-path"}); err != nil {
				t.Fatal(err)
			}

			assertStep(t, rec, "page fetch", tc.ExpectOutcome)
			assertStepsSayNothingAbout(t, rec, "example.com", "private-path", "refused")

			// A page that was not fetched is not parsed.
			for _, l := range rec.Steps(t) {
				if l.Str("Step") == "page parsing" {
					t.Errorf("logged page parsing: %v", l)
				}
			}
		})
	}
}

func TestDoLogsIframelyAndOembedSteps(t *testing.T) {
	rec := new(logtest.Recorder)
	c := newClient(func() (*http.Response, error) {
		return response(http.StatusOK, `{"title":"A video","thumbnail_url":"https://i.ytimg.com/x.jpg"}`)
	})
	c.iframelyKey = "key"

	if _, err := c.Do(rec.Context("req-1"), &Request{URL: "https://www.youtube.com/watch?v=private"}); err != nil {
		t.Fatal(err)
	}

	// iFramely answering that it has nothing is an answer.
	assertStep(t, rec, "iframely", "ok")
	assertStep(t, rec, "oembed lookup", "ok")
	assertStepsSayNothingAbout(t, rec, "youtube", "private", "A video")
}

func TestGatherCorpusLogsProviderSteps(t *testing.T) {
	tests := []struct {
		Name          string
		GivenProvider *fakeExtractor
		ExpectOutcome string
	}{
		{"answers", &fakeExtractor{page: &Page{Content: "<p>" + strings.Repeat("From the API. ", 200) + "</p>"}}, "ok"},
		{"fails", &fakeExtractor{err: errors.New("fake: https://example.com/shell is blocked")}, "error"},
	}

	for _, tc := range tests {
		t.Run(tc.Name, func(t *testing.T) {
			rec := new(logtest.Recorder)
			c, _ := providerClient(t, []Extractor{tc.GivenProvider}, "")

			// The local result for this page is too thin to keep.
			_, _ = c.GatherCorpus(rec.Context("req-1"), "https://example.com/shell")

			if tc.GivenProvider.calls.Load() != 1 {
				t.Fatalf("provider called %d times, want once", tc.GivenProvider.calls.Load())
			}

			assertStep(t, rec, "content provider fake", tc.ExpectOutcome)
			assertStep(t, rec, "page fetch", "ok")
			assertStepsSayNothingAbout(t, rec, "example.com", "shell", "blocked")
		})
	}
}

func TestGatherCorpusLogsLegacyDiffbotStep(t *testing.T) {
	rec := new(logtest.Recorder)
	c, _ := providerClient(t, nil, "token")

	if _, err := c.GatherCorpus(rec.Context("req-1"), "https://example.com/article"); err != nil {
		t.Fatal(err)
	}

	assertStep(t, rec, "content provider diffbot", "ok")
	assertNothingSaidAbout(t, rec, "example.com", "article", "token")
}

// GatherCorpus runs for a request without the response waiting for it, and
// what it logs carries the request's and the user's IDs. None of it may say
// what the user saved or quote what the page answered.
func TestGatherCorpusLogsNothingAboutThePage(t *testing.T) {
	const marker = "marker-s3cret"

	provider := func() *fakeExtractor {
		return &fakeExtractor{page: &Page{
			Title:   "A private title",
			Content: "<p>" + strings.Repeat("From the API. ", 200) + "</p>",
		}}
	}

	tests := []struct {
		Name      string
		GivenPage sitePage
	}{
		{"a malformed content type", sitePage{200, marker + "; =", "%PDF-1.4 " + marker}},
		{"a content type of the page's own making", sitePage{200, "application/x-" + marker, marker}},
		{"an error status", sitePage{403, "text/html", articleHTML(marker)}},
		{"a thin page", sitePage{200, "text/html", "<html><head><title>" + marker + "</title></head><body><p>" + marker + "</p></body></html>"}},
		{"a block page", sitePage{200, "text/html", "<html><head><title>Just a moment...</title></head><body><p>" + strings.Repeat(marker+" checking your browser. ", 30) + "</p></body></html>"}},
	}

	for _, tc := range tests {
		t.Run(tc.Name, func(t *testing.T) {
			rec := new(logtest.Recorder)
			ex := provider()
			s := newSite(t, map[string]sitePage{"/private-path": tc.GivenPage})
			c := &Client{classifer: &nullBackend{}, httpClient: s.client(), providers: []Extractor{ex}, providersSet: true}

			res, err := c.GatherCorpus(rec.Context("req-1"), "https://example.com/private-path")
			if err != nil {
				t.Fatal(err)
			}
			if !res.FromProvider || ex.calls.Load() != 1 {
				t.Fatalf("the provider was not used: calls = %d, res = %+v", ex.calls.Load(), res)
			}

			// The line that says why a provider was used is logged.
			var said bool

			for _, l := range rec.Lines(t) {
				if strings.Contains(l.Str("message"), "gathered content with fake because the local result was") {
					said = true
				}
			}

			if !said {
				t.Errorf("no line says why the provider was used:\n%s", rec)
			}

			assertStep(t, rec, "content provider fake", "ok")
			assertNothingSaidAbout(t, rec, marker, "example.com", "private-path", "A private title", "From the API")
		})
	}
}
