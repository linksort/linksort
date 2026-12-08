package mcp

import (
	"context"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/linksort/linksort/model"
)

type fakeAuth struct{}

func (fakeAuth) WithToken(context.Context, string) (*model.User, error) {
	return &model.User{ID: "1"}, nil
}

// The SDK runs tool handlers on its own goroutines, out of reach of the
// server's panic handling, so a panic in a tool would take the process down.
func TestToolPanicIsRecovered(t *testing.T) {
	// With no controllers, calling a tool dereferences a nil interface.
	srv := httptest.NewServer(Handler(&Config{AuthController: fakeAuth{}}))
	defer srv.Close()

	for i := 0; i < 2; i++ {
		req, err := http.NewRequest(http.MethodPost, srv.URL+Path, strings.NewReader(
			`{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"get_links","arguments":{}}}`))
		if err != nil {
			t.Fatal(err)
		}
		req.Header.Set("Authorization", "Bearer token")
		req.Header.Set("Content-Type", "application/json")
		req.Header.Set("Accept", "application/json, text/event-stream")

		res, err := http.DefaultClient.Do(req)
		if err != nil {
			t.Fatal(err)
		}
		body, _ := io.ReadAll(res.Body)
		res.Body.Close()

		if res.StatusCode != http.StatusOK || !strings.Contains(string(body), `"isError":true`) ||
			!strings.Contains(string(body), "Something has gone wrong on the Linksort server") {
			t.Fatalf("got %d %s", res.StatusCode, body)
		}
		if strings.Contains(string(body), "nil pointer") {
			t.Fatalf("panic details leaked to the client: %s", body)
		}
	}
}
