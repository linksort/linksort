package mcp

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"net/http/httptest"
	"reflect"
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

// The path in json.UnmarshalTypeError.Field differs between Go versions, so
// both shapes are tested here no matter which one the tests run under.
func TestDescribeDecodeError(t *testing.T) {
	str, strs := reflect.TypeOf(""), reflect.TypeOf([]string{})

	tests := []struct {
		Name   string
		Err    error
		Expect string
	}{
		{"own field", &json.UnmarshalTypeError{Value: "number", Type: str, Field: "linkId"},
			`The argument "linkId" must be a string, not number.`},
		{"embedded field, Go 1.26", &json.UnmarshalTypeError{Value: "object", Type: str, Field: "UpdateLinkRequest.title"},
			`The argument "title" must be a string, not object.`},
		{"embedded field, Go 1.27", &json.UnmarshalTypeError{Value: "object", Type: str, Field: "title"},
			`The argument "title" must be a string, not object.`},
		{"array, Go 1.26", &json.UnmarshalTypeError{Value: "string", Type: strs, Field: "UpdateLinkRequest.userTags"},
			`The argument "userTags" must be an array, not string.`},
		{"array, Go 1.27", &json.UnmarshalTypeError{Value: "string", Type: strs, Field: "userTags"},
			`The argument "userTags" must be an array, not string.`},
		{"array item, Go 1.26", &json.UnmarshalTypeError{Value: "number", Type: str, Field: "UpdateLinkRequest.userTags"},
			`Each item of the argument "userTags" must be a string, not number.`},
		{"array item, Go 1.27", &json.UnmarshalTypeError{Value: "number", Type: str, Field: "userTags.0"},
			`Each item of the argument "userTags" must be a string, not number.`},
		{"later array item, Go 1.27", &json.UnmarshalTypeError{Value: "bool", Type: str, Field: "userTags.12"},
			`Each item of the argument "userTags" must be a string, not bool.`},
		{"not an object", &json.UnmarshalTypeError{Value: "array", Type: reflect.TypeOf(updateLinkArgs{})},
			"The arguments must be an object."},
		{"unknown path", &json.UnmarshalTypeError{Value: "number", Type: str, Field: "a.b"},
			`The argument "b" must be a string, not number.`},
		{"unknown field", errors.New(`json: unknown field "foo"`), `Unknown argument "foo".`},
		{"syntax error", errors.New("unexpected end of JSON input"), "Could not decode the arguments."},
	}

	for _, tcase := range tests {
		t.Run(tcase.Name, func(t *testing.T) {
			if got := describeDecodeError(tcase.Err, new(updateLinkArgs)); got != tcase.Expect {
				t.Errorf("got %q, want %q", got, tcase.Expect)
			}
		})
	}
}
