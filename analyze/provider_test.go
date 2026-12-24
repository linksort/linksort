package analyze

import (
	"context"
	"errors"
	"net/http"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

// fakeExtractor stands in for an extraction API.
type fakeExtractor struct {
	page  *Page
	err   error
	calls atomic.Int32
}

func (f *fakeExtractor) Name() string { return "fake" }

func (f *fakeExtractor) Extract(ctx context.Context, url string) (*Page, error) {
	f.calls.Add(1)
	return f.page, f.err
}

// site answers requests for example.com pages from pages (path → page),
// and Diffbot requests with one article. It counts requests per host and
// fails the test on any other host.
type site struct {
	t     *testing.T
	pages map[string]sitePage
	hits  map[string]int
	mu    sync.Mutex
}

type sitePage struct {
	status      int
	contentType string
	body        string
}

func newSite(t *testing.T, pages map[string]sitePage) *site {
	return &site{t: t, pages: pages, hits: map[string]int{}}
}

func (s *site) count(host string) int {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.hits[host]
}

func (s *site) client() *http.Client {
	return &http.Client{Transport: roundTripFunc(func(r *http.Request) (*http.Response, error) {
		s.mu.Lock()
		s.hits[r.URL.Host]++
		s.mu.Unlock()

		switch r.URL.Host {
		case "api.diffbot.com":
			return response(http.StatusOK, `{"type":"article","title":"T","objects":[{"type":"article","pageUrl":"https://example.com/a","html":"<p>`+strings.Repeat("Diffbot words. ", 400)+`</p>"}]}`)
		case "example.com", "www.youtube.com":
			p, ok := s.pages[r.URL.Path]
			if !ok {
				return response(http.StatusNotFound, "not found")
			}
			res, err := response(p.status, p.body)
			res.Header.Set("Content-Type", p.contentType)
			return res, err
		default:
			s.t.Errorf("unexpected request to %s", r.URL.Host)
			return response(http.StatusNotFound, "")
		}
	})}
}

var testPages = map[string]sitePage{
	"/article": {200, "text/html; charset=utf-8", articleHTML("An article", "article")},
	"/page":    {200, "text/html", articleHTML("A page", "website")},
	"/thin":    {200, "text/html", `<html><head><title>Issue</title><style>` + strings.Repeat("/* padding */ ", 400) + `</style></head><body><article><p>` + strings.Repeat("You can not perform that action at this time. ", 6) + `</p></article></body></html>`},
	"/shell":   {200, "text/html", `<html><head><title>App</title></head><body><div id="root"></div><script src="/app.js"></script></body></html>`},
	"/wall":    {200, "text/html", `<html><head><title>Just a moment...</title></head><body><p>` + strings.Repeat("Checking your browser before accessing the site. ", 12) + `</p></body></html>`},
	"/blocked": {403, "text/html", articleHTML("Access denied", "website")},
	"/paper":   {200, "application/pdf", "%PDF-1.4 binary"},
	"/watch":   {200, "text/html", `<html><head><title>Video</title></head><body></body></html>`},
}

func providerClient(t *testing.T, providers []Extractor, diffbotToken string) (*Client, *site) {
	t.Helper()
	s := newSite(t, testPages)
	return &Client{
		classifer:    &nullBackend{},
		httpClient:   s.client(),
		diffbotToken: diffbotToken,
		providers:    providers,
		providersSet: providers != nil,
	}, s
}

type countingClassifier struct {
	nullBackend
	calls int
}

func (c *countingClassifier) Classify(_ context.Context, res *Response) (*Response, error) {
	c.calls++
	return res, nil
}

func TestSaveWithoutAI(t *testing.T) {
	ctx := context.Background()
	deny := func(context.Context) bool { return false }
	c, _ := providerClient(t, nil, "")
	classifier := &countingClassifier{}
	c.classifer = classifier
	res, err := c.Do(ctx, &Request{URL: "https://example.com/article", CanClassify: deny})
	if err != nil || res.Corpus == "" {
		t.Fatalf("local extraction failed: %v", err)
	}
	if classifier.calls != 0 {
		t.Fatal("called the classifier without permission")
	}
}

func TestGatherCorpusWithoutProviderSettingKeepsDiffbot(t *testing.T) {
	c, s := providerClient(t, nil, "diffbot-token")

	// As before EXTRACTION_PROVIDER existed: Diffbot for every link,
	// without looking at the page first.
	res, err := c.GatherCorpus(context.Background(), "https://example.com/article")
	if err != nil {
		t.Fatal(err)
	}
	if s.count("api.diffbot.com") != 1 || s.count("example.com") != 0 {
		t.Errorf("hits = %v", s.hits)
	}
	if !strings.Contains(res.Corpus, "Diffbot words.") || !res.IsArticle || res.FromProvider {
		t.Errorf("res = %+v", res)
	}
}

// With no keys and no setting, nothing is called and the link keeps the
// corpus that the save extracted locally.
func TestGatherCorpusWithoutAnyProvider(t *testing.T) {
	c, s := providerClient(t, nil, "")

	res, err := c.GatherCorpus(context.Background(), "https://example.com/shell")
	if err != nil {
		t.Fatal(err)
	}
	if res.Corpus != "" || len(s.hits) != 0 {
		t.Errorf("res = %+v, hits = %v", res, s.hits)
	}
}

func TestGatherCorpusNone(t *testing.T) {
	c, s := providerClient(t, []Extractor{}, "diffbot-token")

	res, err := c.GatherCorpus(context.Background(), "https://example.com/shell")
	if err != nil {
		t.Fatal(err)
	}
	if res.Corpus != "" || s.count("api.diffbot.com") != 0 {
		t.Errorf("res = %+v, hits = %v", res, s.hits)
	}
}

func TestGatherCorpusKeepsGoodLocalResult(t *testing.T) {
	ex := &fakeExtractor{page: &Page{Content: "<p>From the API.</p>"}}

	for path, wantArticle := range map[string]bool{"/page": false, "/article": true} {
		t.Run(path, func(t *testing.T) {
			c, _ := providerClient(t, []Extractor{ex}, "")

			res, err := c.GatherCorpus(context.Background(), "https://example.com"+path)
			if err != nil {
				t.Fatal(err)
			}
			if ex.calls.Load() != 0 || res.FromProvider {
				t.Error("asked a provider for a page that was read locally")
			}
			// An article's corpus is stored again to mark it as one;
			// anything else is left as the save stored it.
			if res.IsArticle != wantArticle || (res.Corpus != "") != wantArticle {
				t.Errorf("IsArticle = %v, corpus = %.80q", res.IsArticle, res.Corpus)
			}
		})
	}
}

func TestGatherCorpusEscalates(t *testing.T) {
	for _, path := range []string{"/shell", "/wall", "/blocked", "/paper", "/missing"} {
		t.Run(path, func(t *testing.T) {
			ex := &fakeExtractor{page: &Page{Content: "<p>From the API.</p>", IsArticle: true}}
			c, _ := providerClient(t, []Extractor{ex}, "")

			res, err := c.GatherCorpus(context.Background(), "https://example.com"+path)
			if err != nil {
				t.Fatal(err)
			}
			if ex.calls.Load() != 1 || res.Corpus != "<p>From the API.</p>" || !res.IsArticle {
				t.Errorf("calls = %d, res = %+v", ex.calls.Load(), res)
			}
		})
	}
}

func TestGatherCorpusReturnsProviderDetails(t *testing.T) {
	body := "<p>" + strings.Repeat("The article itself. ", 60) + "</p>"
	for title, want := range map[string]string{
		"The Real Title":   "The Real Title",
		"Just a moment...": "",
	} {
		ex := &fakeExtractor{page: &Page{
			Title: title, Description: "What it is about.", Image: "https://example.com/i.png",
			Favicon: "https://example.com/f.ico", Site: "Example", Content: body,
		}}
		c, _ := providerClient(t, []Extractor{ex}, "")

		res, err := c.GatherCorpus(context.Background(), "https://example.com/wall")
		if err != nil {
			t.Fatal(err)
		}
		if !res.FromProvider || res.Title != want || res.Description != "What it is about." ||
			res.Image != "https://example.com/i.png" || res.Favicon != "https://example.com/f.ico" || res.Site != "Example" {
			t.Errorf("provider title %q: res = %+v", title, res)
		}
	}
}

func TestGatherCorpusTriesProvidersInOrder(t *testing.T) {
	first := &fakeExtractor{err: errors.New("first: status 503")}
	c, s := providerClient(t, nil, "diffbot-token")
	c.providers, c.providersSet = []Extractor{first, diffbotExtractor{c}}, true

	res, err := c.GatherCorpus(context.Background(), "https://example.com/shell")
	if err != nil {
		t.Fatal(err)
	}
	if first.calls.Load() != 1 || s.count("api.diffbot.com") != 1 || !strings.Contains(res.Corpus, "Diffbot words.") {
		t.Errorf("first calls = %d, hits = %v, res = %+v", first.calls.Load(), s.hits, res)
	}
}

func TestGatherCorpusSkipsProviderNoBetterThanLocal(t *testing.T) {
	// The thin page's text, as a provider that fetched the same HTML
	// would return it.
	same := &fakeExtractor{page: &Page{Content: "<p>" + strings.Repeat("You can not perform that action at this time. ", 6) + "</p>"}}
	better := &fakeExtractor{page: &Page{Content: "<p>" + strings.Repeat("The article itself. ", 60) + "</p>", IsArticle: true}}
	c, _ := providerClient(t, []Extractor{same, better}, "")

	res, err := c.GatherCorpus(context.Background(), "https://example.com/thin")
	if err != nil {
		t.Fatal(err)
	}
	if same.calls.Load() != 1 || better.calls.Load() != 1 || !strings.Contains(res.Corpus, "The article itself.") {
		t.Errorf("calls = %d, %d; res = %+v", same.calls.Load(), better.calls.Load(), res)
	}

	c, _ = providerClient(t, []Extractor{same}, "")
	_, err = c.GatherCorpus(context.Background(), "https://example.com/thin")
	if err == nil || !strings.Contains(err.Error(), "no more text than the local result") {
		t.Errorf("err = %v", err)
	}
}

func TestGatherCorpusReportsEveryFailure(t *testing.T) {
	a := &fakeExtractor{err: errors.New("first: status 503")}
	b := &fakeExtractor{err: errors.New("second: no content")}
	c, _ := providerClient(t, []Extractor{a, b}, "")

	_, err := c.GatherCorpus(context.Background(), "https://example.com/shell")
	if err == nil {
		t.Fatal("no error")
	}
	for _, want := range []string{"too short", "first: status 503", "second: no content"} {
		if !strings.Contains(err.Error(), want) {
			t.Errorf("error %q does not mention %q", err, want)
		}
	}
}

func TestGatherCorpusSkipsOembedSites(t *testing.T) {
	ex := &fakeExtractor{page: &Page{Content: "<p>From the API.</p>"}}
	c, _ := providerClient(t, []Extractor{ex}, "")

	res, err := c.GatherCorpus(context.Background(), "https://www.youtube.com/watch")
	if err != nil {
		t.Fatal(err)
	}
	if ex.calls.Load() != 0 || res.Corpus != "" {
		t.Errorf("calls = %d, res = %+v", ex.calls.Load(), res)
	}
}

func TestDiffbotErrorsDoNotLeakToken(t *testing.T) {
	c := &Client{
		diffbotToken: "very-secret-token",
		httpClient: &http.Client{
			Timeout: 50 * time.Millisecond,
			Transport: roundTripFunc(func(r *http.Request) (*http.Response, error) {
				<-r.Context().Done()
				return nil, r.Context().Err()
			}),
		},
	}

	_, err := c.diffbot(context.Background(), "https://example.com/a")
	if err == nil {
		t.Fatal("no error")
	}
	if strings.Contains(err.Error(), "very-secret-token") {
		t.Errorf("error leaks the token: %v", err)
	}
}

func TestIframelyErrorsDoNotLeakKey(t *testing.T) {
	c := &Client{
		iframelyKey: "very-secret-key",
		httpClient: &http.Client{Transport: roundTripFunc(func(r *http.Request) (*http.Response, error) {
			return nil, errors.New("connection refused")
		})},
	}

	_, err := c.iframely(context.Background(), "https://example.com/a")
	if err == nil || strings.Contains(err.Error(), "very-secret-key") {
		t.Errorf("error = %v", err)
	}
}

func TestProvidersFromEnv(t *testing.T) {
	keys := []string{"EXTRACTION_PROVIDER", "EXTRACTION_TIMEOUT", "CONTEXT_DEV_API_KEY", "DIFFBOT_TOKEN"}
	tests := []struct {
		name    string
		env     map[string]string
		want    string // provider names, comma-separated
		wantSet bool
		wantErr string
	}{
		{name: "unset", env: map[string]string{"DIFFBOT_TOKEN": "t", "CONTEXT_DEV_API_KEY": "k"}},
		{name: "none", env: map[string]string{"EXTRACTION_PROVIDER": "none"}, wantSet: true},
		{name: "one", env: map[string]string{"EXTRACTION_PROVIDER": "contextdev"}, want: "contextdev", wantSet: true},
		{name: "ordered", env: map[string]string{"EXTRACTION_PROVIDER": " ContextDev, string ,jina,diffbot", "DIFFBOT_TOKEN": "t"}, want: "contextdev,string,jina,diffbot", wantSet: true},
		{name: "contextdev with key", env: map[string]string{"EXTRACTION_PROVIDER": "contextdev", "CONTEXT_DEV_API_KEY": "k"}, want: "contextdev", wantSet: true},
		{name: "diffbot without token", env: map[string]string{"EXTRACTION_PROVIDER": "diffbot"}, wantErr: "DIFFBOT_TOKEN"},
		{name: "unknown", env: map[string]string{"EXTRACTION_PROVIDER": "contextdev,nope"}, wantErr: "nope"},
		{name: "twice", env: map[string]string{"EXTRACTION_PROVIDER": "string,string"}, wantErr: "twice"},
		{name: "none and more", env: map[string]string{"EXTRACTION_PROVIDER": "none,string"}, wantErr: "none"},
		{name: "bad timeout", env: map[string]string{"EXTRACTION_PROVIDER": "string", "EXTRACTION_TIMEOUT": "soon"}, wantErr: "EXTRACTION_TIMEOUT"},
	}

	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			for _, k := range keys {
				t.Setenv(k, tc.env[k])
			}

			providers, set, err := ProvidersFromEnv(diffbotExtractor{&Client{}})
			if tc.wantErr != "" {
				if err == nil || !strings.Contains(err.Error(), tc.wantErr) {
					t.Errorf("err = %v, want one mentioning %q", err, tc.wantErr)
				}
				return
			}
			if err != nil {
				t.Fatal(err)
			}

			names := make([]string, len(providers))
			for i, p := range providers {
				names[i] = p.Name()
			}
			if got := strings.Join(names, ","); got != tc.want || set != tc.wantSet {
				t.Errorf("got %q (set %v), want %q (set %v)", got, set, tc.want, tc.wantSet)
			}
		})
	}
}

// pageClient answers requests for the page with the given status, content
// type and body, and fails the test if anything else is requested (iFramely
// must not be called without a key).
func pageClient(t *testing.T, status int, contentType, body string) *Client {
	t.Helper()
	return &Client{
		classifer: &nullBackend{},
		httpClient: &http.Client{Transport: roundTripFunc(func(r *http.Request) (*http.Response, error) {
			if r.URL.Host != "example.com" {
				t.Errorf("unexpected request to %s", r.URL.Host)
			}
			res, err := response(status, body)
			if contentType != "" {
				res.Header.Set("Content-Type", contentType)
			}
			return res, err
		})},
	}
}

func articleHTML(title string, ogType ...string) string {
	og := ""
	if len(ogType) > 0 {
		og = `<meta property="og:type" content="` + ogType[0] + `">`
	}
	return `<html><head><title>` + title + `</title>` + og + `<meta property="og:description" content="About it."></head><body><article>` +
		strings.Repeat("<p>Some real sentences about the subject, long enough to count as an article. </p>", 80) +
		`</article></body></html>`
}

func TestDoKeepsLocalExtractionWithoutKeys(t *testing.T) {
	c := pageClient(t, http.StatusOK, "text/html; charset=utf-8", articleHTML("A page"))

	res, err := c.Do(context.Background(), &Request{URL: "https://example.com/a", Title: "Tab title"})
	if err != nil {
		t.Fatal(err)
	}
	if res.Title != "A page" {
		t.Errorf("title = %q, want the page's own", res.Title)
	}
	if !strings.Contains(res.Corpus, "<p>Some real sentences") || strings.Contains(res.Corpus, "<html>") {
		t.Errorf("corpus = %.200q", res.Corpus)
	}
}

func TestDoLeavesNonHTMLOutOfCorpus(t *testing.T) {
	c := pageClient(t, http.StatusOK, "application/pdf", "%PDF-1.4\n"+strings.Repeat("binary stream endobj ", 500))

	res, err := c.Do(context.Background(), &Request{URL: "https://example.com/paper.pdf", Title: "Paper"})
	if err != nil {
		t.Fatal(err)
	}
	if res.Corpus != "" {
		t.Errorf("corpus = %.100q, want empty", res.Corpus)
	}
	if res.Title != "Paper" {
		t.Errorf("title = %q, want the client's", res.Title)
	}
}

func TestDoPrefersClientDetailsOverErrorPage(t *testing.T) {
	c := pageClient(t, http.StatusForbidden, "text/html", articleHTML("Just a moment..."))

	res, err := c.Do(context.Background(), &Request{URL: "https://example.com/a", Title: "The real title", Description: "Tab description"})
	if err != nil {
		t.Fatal(err)
	}
	if res.Title != "The real title" || res.Description != "Tab description" {
		t.Errorf("title = %q, description = %q", res.Title, res.Description)
	}
	if res.Corpus != "" {
		t.Errorf("kept the error page's text as corpus: %.100q", res.Corpus)
	}
}

func TestDoNeverLeavesTitleEmpty(t *testing.T) {
	c := pageClient(t, http.StatusOK, "text/html", `<html><head></head><body><p>hi</p></body></html>`)

	res, err := c.Do(context.Background(), &Request{URL: "https://example.com/untitled"})
	if err != nil {
		t.Fatal(err)
	}
	if res.Title == "" {
		t.Error("empty title")
	}
}

func TestDoBoundsPageBody(t *testing.T) {
	// A body that never ends.
	c := &Client{
		classifer: &nullBackend{},
		httpClient: &http.Client{Transport: roundTripFunc(func(r *http.Request) (*http.Response, error) {
			res, _ := response(http.StatusOK, "")
			res.Header.Set("Content-Type", "text/html")
			res.Body = endless{}
			return res, nil
		})},
	}

	done := make(chan struct{})
	go func() {
		defer close(done)
		if _, err := c.Do(context.Background(), &Request{URL: "https://example.com/a"}); err != nil {
			t.Error(err)
		}
	}()

	select {
	case <-done:
	case <-time.After(20 * time.Second):
		t.Fatal("Do did not stop reading an endless body")
	}
}

type endless struct{}

func (endless) Read(p []byte) (int, error) {
	for i := range p {
		p[i] = 'a'
	}
	return len(p), nil
}

func (endless) Close() error { return nil }
