package analyze

import (
	"context"
	"errors"
	"io"
	"net/http"
	"strings"
	"testing"
)

func TestSummarizeDoesNotApplyAnotherWordLimit(t *testing.T) {
	c := &Client{aiClient: NewTestClient()}
	got, err := c.Summarize(context.Background(), strings.Repeat("Readable content. ", 130))
	if err != nil || !strings.Contains(got, "summary") {
		t.Fatalf("Summarize returned %q, %v", got, err)
	}
}

// roundTripFunc stands in for the network, so that the tests decide what the
// page and iFramely answer and nothing leaves the machine.
type roundTripFunc func(*http.Request) (*http.Response, error)

func (f roundTripFunc) RoundTrip(r *http.Request) (*http.Response, error) {
	return f(r)
}

func response(status int, body string) (*http.Response, error) {
	return &http.Response{
		StatusCode: status,
		Header:     make(http.Header),
		Body:       io.NopCloser(strings.NewReader(body)),
	}, nil
}

// newClient returns a client whose requests for the page are answered by the
// given function. iFramely always answers that it found nothing.
func newClient(page func() (*http.Response, error)) *Client {
	return &Client{
		classifer: &nullBackend{},
		httpClient: &http.Client{Transport: roundTripFunc(func(r *http.Request) (*http.Response, error) {
			if r.URL.Host == "iframe.ly" {
				return response(http.StatusOK, `{"meta":{}}`)
			}

			return page()
		})},
	}
}

// A page that tells us nothing about itself is still a page that the user
// wants to keep. BACKEND-M: such links could not be saved at all.
func TestDoFallsBackWhenNothingCanBeExtracted(t *testing.T) {
	const (
		pageURL = "https://m.example.com/reports/2026.pdf?page=2"
		// Do strips the "m." that mobile sites put in front of the host.
		cleanURL = "https://example.com/reports/2026.pdf?page=2"
		favicon  = "https://example.com/icon.png"
	)

	pages := map[string]func() (*http.Response, error){
		"empty body":               func() (*http.Response, error) { return response(http.StatusOK, "") },
		"empty body, error status": func() (*http.Response, error) { return response(http.StatusForbidden, "") },
		"unreachable":              func() (*http.Response, error) { return nil, errors.New("connection refused") },
	}

	tests := []struct {
		Name      string
		Request   Request
		WantTitle string
		WantSite  string
	}{
		{
			Name:      "the URL alone, as the web app sends it",
			Request:   Request{URL: pageURL},
			WantTitle: cleanURL,
			WantSite:  "example.com",
		},
		{
			Name:      "with the tab's details, as the browser extension sends them",
			Request:   Request{URL: pageURL, Title: "Annual report", Site: "Example", Favicon: favicon},
			WantTitle: "Annual report",
			WantSite:  "Example",
		},
	}

	for pageName, page := range pages {
		for _, tcase := range tests {
			req := tcase.Request

			t.Run(pageName+"/"+tcase.Name, func(t *testing.T) {
				res, err := newClient(page).Do(context.Background(), &req)
				if err != nil {
					t.Fatalf("Do: %v", err)
				}

				if res.Title != tcase.WantTitle {
					t.Errorf("title = %q, want %q", res.Title, tcase.WantTitle)
				}

				if res.URL != cleanURL {
					t.Errorf("url = %q, want %q", res.URL, cleanURL)
				}

				if res.Site != tcase.WantSite {
					t.Errorf("site = %q, want %q", res.Site, tcase.WantSite)
				}

				if res.Favicon != req.Favicon {
					t.Errorf("favicon = %q, want %q", res.Favicon, req.Favicon)
				}
			})
		}
	}
}
