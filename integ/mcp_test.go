package integ_test

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"strings"
	"testing"
	"time"

	"github.com/steinfletcher/apitest"

	"github.com/linksort/linksort/db"
	"github.com/linksort/linksort/model"
	"github.com/linksort/linksort/testutil"
)

const (
	mcpPath          = "/mcp"
	mcpModernVersion = "2026-07-28"
	mcpPing          = `{"jsonrpc":"2.0","id":1,"method":"ping"}`

	// Well-formed IDs of a link and a folder that do not exist.
	noSuchLinkID   = "000000000000000000000000"
	noSuchFolderID = "8c2b0d6e-1f5a-4c3e-9b7d-2a4f6e8c0b1d"
)

// obj is a decoded JSON object.
type obj = map[string]interface{}

type mcpResponse struct {
	Status int
	Header http.Header
	Raw    string
	Body   obj
}

// postMCP POSTs a JSON-RPC message to the MCP endpoint.
func postMCP(t *testing.T, token string, headers map[string]string, body interface{}) *mcpResponse {
	t.Helper()

	return postMCPTo(t, mcpPath, token, headers, body)
}

// postMCPTo POSTs a JSON-RPC message (a string is sent verbatim, anything
// else is JSON-encoded) to the given path and decodes the response.
func postMCPTo(t *testing.T, path, token string, headers map[string]string, body interface{}) *mcpResponse {
	t.Helper()

	return postMCPToHandler(t, testutil.Handler(), path, token, headers, body)
}

// postMCPToHandler is postMCPTo against the given handler.
func postMCPToHandler(t *testing.T, h http.Handler, path, token string, headers map[string]string, body interface{}) *mcpResponse {
	t.Helper()

	raw, ok := body.(string)
	if !ok {
		b, err := json.Marshal(body)
		if err != nil {
			t.Fatal(err)
		}
		raw = string(b)
	}

	contentType := "application/json"
	if ct, ok := headers["Content-Type"]; ok {
		contentType = ct
	}

	req := apitest.New().Handler(h).Post(path).
		ContentType(contentType).Body(raw)
	if token != "" {
		req = req.Header("Authorization", "Bearer "+token)
	}
	if _, ok := headers["Accept"]; !ok {
		req = req.Header("Accept", "application/json, text/event-stream")
	}
	for k, v := range headers {
		if k != "Content-Type" {
			req = req.Header(k, v)
		}
	}

	res := req.Expect(t).End().Response

	b, err := io.ReadAll(res.Body)
	if err != nil {
		t.Fatal(err)
	}

	out := &mcpResponse{Status: res.StatusCode, Header: res.Header, Raw: string(b)}
	// Transport-level rejections are plain text. Everything else is JSON.
	if strings.HasPrefix(res.Header.Get("Content-Type"), "application/json") {
		if err := json.Unmarshal([]byte(out.Raw), &out.Body); err != nil {
			t.Fatalf("response is not a JSON object: %v: %s", err, out.Raw)
		}
	}

	return out
}

func rpc(id interface{}, method string, params interface{}) obj {
	m := obj{"jsonrpc": "2.0", "id": id, "method": method}
	if params != nil {
		m["params"] = params
	}

	return m
}

// modernParams adds the per-request metadata of protocol version 2026-07-28.
func modernParams(params obj) obj {
	if params == nil {
		params = obj{}
	}
	params["_meta"] = obj{
		"io.modelcontextprotocol/protocolVersion":    mcpModernVersion,
		"io.modelcontextprotocol/clientCapabilities": obj{},
	}

	return params
}

func modernHeaders(method, name string) map[string]string {
	h := map[string]string{"MCP-Protocol-Version": mcpModernVersion, "Mcp-Method": method}
	if name != "" {
		h["Mcp-Name"] = name
	}

	return h
}

// initializeParams are the parameters of the handshake that protocol
// versions before 2026-07-28 start with.
func initializeParams(version string) obj {
	return obj{"protocolVersion": version, "capabilities": obj{}, "clientInfo": obj{"name": "test", "version": "1"}}
}

// modernCall makes a request the way protocol version 2026-07-28 wants it
// and returns the result.
func modernCall(t *testing.T, u *model.User, method, name string, params obj) obj {
	t.Helper()

	return rpcResult(t, postMCP(t, u.Token, modernHeaders(method, name), rpc(1, method, modernParams(params))))
}

func rpcError(t *testing.T, res *mcpResponse) (int, string) {
	t.Helper()

	e, ok := res.Body["error"].(obj)
	if !ok {
		t.Fatalf("expected a JSON-RPC error, got %s", res.Raw)
	}

	return int(e["code"].(float64)), e["message"].(string)
}

func rpcResult(t *testing.T, res *mcpResponse) obj {
	t.Helper()

	if res.Status != http.StatusOK {
		t.Fatalf("expected 200, got %d: %s", res.Status, res.Raw)
	}
	r, ok := res.Body["result"].(obj)
	if !ok {
		t.Fatalf("expected a JSON-RPC result, got %s", res.Raw)
	}

	return r
}

// callTool calls a tool (legacy era) and returns isError and the text content.
func callTool(t *testing.T, u *model.User, name string, args interface{}) (bool, string) {
	t.Helper()

	return callToolOn(t, testutil.Handler(), u, name, args)
}

// callToolOn is callTool against the given handler.
func callToolOn(t *testing.T, h http.Handler, u *model.User, name string, args interface{}) (bool, string) {
	t.Helper()

	params := obj{"name": name}
	if args != nil {
		params["arguments"] = args
	}
	result := rpcResult(t, postMCPToHandler(t, h, mcpPath, u.Token, nil, rpc(1, "tools/call", params)))

	content := result["content"].([]interface{})
	if len(content) != 1 {
		t.Fatalf("expected one content block, got %v", content)
	}
	block := content[0].(obj)
	if block["type"] != "text" {
		t.Fatalf("expected text content, got %v", block)
	}

	// The SDK leaves isError out of successful results.
	isError, _ := result["isError"].(bool)

	return isError, block["text"].(string)
}

// toolJSON calls a tool that must succeed and decodes its JSON result.
func toolJSON(t *testing.T, u *model.User, name string, args interface{}) obj {
	t.Helper()

	isError, text := callTool(t, u, name, args)
	if isError {
		t.Fatalf("%s(%v) failed: %s", name, args, text)
	}

	var out obj
	if err := json.Unmarshal([]byte(text), &out); err != nil {
		t.Fatalf("%s returned non-JSON text: %v: %s", name, err, text)
	}

	return out
}

// toolLink calls a tool that must succeed and returns the link in its result,
// which never includes the corpus.
func toolLink(t *testing.T, u *model.User, name string, args interface{}) obj {
	t.Helper()

	l := toolJSON(t, u, name, args)["link"].(obj)
	if _, ok := l["corpus"]; ok {
		t.Errorf("%s must not return the corpus", name)
	}

	return l
}

// toolError calls a tool that must fail and returns its message.
func toolError(t *testing.T, u *model.User, name string, args interface{}) string {
	t.Helper()

	isError, text := callTool(t, u, name, args)
	if !isError {
		t.Fatalf("%s(%v) unexpectedly succeeded: %s", name, args, text)
	}

	return text
}

type toolErrorCase struct {
	Name   string
	Args   obj
	Expect string
}

// assertToolErrors calls a tool with each case's arguments and expects it to
// fail with the given message.
func assertToolErrors(t *testing.T, u *model.User, name string, tests []toolErrorCase) {
	t.Helper()

	for _, tcase := range tests {
		t.Run(tcase.Name, func(t *testing.T) {
			assertEqual(t, toolError(t, u, name, tcase.Args), tcase.Expect)
		})
	}
}

func assertContains(t *testing.T, got, want string) {
	t.Helper()

	if !strings.Contains(got, want) {
		t.Errorf("expected %q to contain %q", got, want)
	}
}

func assertEqual(t *testing.T, got, want interface{}) {
	t.Helper()

	if fmt.Sprint(got) != fmt.Sprint(want) {
		t.Errorf("got %v, want %v", got, want)
	}
}

func linkIDs(res obj) []string {
	ids := []string{}
	for _, l := range res["links"].([]interface{}) {
		ids = append(ids, l.(obj)["id"].(string))
	}

	return ids
}

// restGetLink fetches a link through the REST API with the bearer token and
// returns it, or nil if the status is not 200.
func restGetLink(t *testing.T, u *model.User, id string, wantStatus int) obj {
	t.Helper()

	res := apitest.New().Handler(testutil.Handler()).
		Get("/api/links/"+id).
		Header("Authorization", "Bearer "+u.Token).
		Expect(t).Status(wantStatus).End()

	var body struct {
		Link obj `json:"link"`
	}
	res.JSON(&body)

	return body.Link
}

// The SDK lists tools sorted by name.
var mcpToolNames = []string{
	"add_link_to_folder", "create_folder", "create_highlight", "create_link", "delete_folder", "delete_highlight",
	"delete_link", "get_link", "get_links", "get_user", "remove_link_from_folder", "summarize_link", "update_folder",
	"update_highlight", "update_link",
}

func TestMCPAuthAndHTTP(t *testing.T) {
	ctx := context.Background()
	usr, _ := testutil.NewUser(t, ctx)
	tests := []struct {
		Name         string
		Method       string
		Token        string
		Cookie       string
		Origin       string
		ExpectStatus int
		ExpectHeader [2]string
		ExpectBody   string
	}{
		{Name: "no token", Method: http.MethodPost, ExpectStatus: http.StatusUnauthorized,
			ExpectHeader: [2]string{"WWW-Authenticate", "Bearer"}, ExpectBody: `{"message":"Unauthorized"}`},
		{Name: "bad token", Method: http.MethodPost, Token: "not-a-real-token", ExpectStatus: http.StatusUnauthorized,
			ExpectHeader: [2]string{"WWW-Authenticate", `Bearer error="invalid_token"`}, ExpectBody: `{"message":"Unauthorized"}`},
		{Name: "session cookie without bearer", Method: http.MethodPost, Cookie: usr.SessionID,
			ExpectStatus: http.StatusUnauthorized, ExpectHeader: [2]string{"WWW-Authenticate", "Bearer"}},
		{Name: "GET without token", Method: http.MethodGet, ExpectStatus: http.StatusUnauthorized},
		{Name: "GET", Method: http.MethodGet, Token: usr.Token, ExpectStatus: http.StatusMethodNotAllowed,
			ExpectHeader: [2]string{"Allow", "POST"}},
		{Name: "DELETE", Method: http.MethodDelete, Token: usr.Token, ExpectStatus: http.StatusMethodNotAllowed,
			ExpectHeader: [2]string{"Allow", "POST"}},
		{Name: "disallowed origin", Method: http.MethodPost, Token: usr.Token, Origin: "https://evil.example",
			ExpectStatus: http.StatusForbidden, ExpectBody: `{"message":"Origin not allowed"}`},
		{Name: "disallowed origin is checked before auth", Method: http.MethodPost, Origin: "https://evil.example",
			ExpectStatus: http.StatusForbidden},
		{Name: "localhost origin", Method: http.MethodPost, Token: usr.Token, Origin: "http://localhost:6274",
			ExpectStatus: http.StatusOK},
		{Name: "127.0.0.1 origin", Method: http.MethodPost, Token: usr.Token, Origin: "http://127.0.0.1:3000",
			ExpectStatus: http.StatusOK},
		{Name: "extension origin", Method: http.MethodPost, Token: usr.Token, Origin: "chrome-extension://abcdef",
			ExpectStatus: http.StatusOK},
		{Name: "localhost lookalike origin", Method: http.MethodPost, Token: usr.Token,
			Origin: "http://localhost.evil.example", ExpectStatus: http.StatusForbidden},
		{Name: "valid token", Method: http.MethodPost, Token: usr.Token, ExpectStatus: http.StatusOK,
			ExpectBody: `{"jsonrpc":"2.0","id":1,"result":{}}`},
	}

	for _, tcase := range tests {
		t.Run(tcase.Name, func(t *testing.T) {
			req := apitest.New(tcase.Name).Handler(testutil.Handler()).Method(tcase.Method).URL(mcpPath)
			if tcase.Method == http.MethodPost {
				req = req.ContentType("application/json").Body(mcpPing).
					Header("Accept", "application/json, text/event-stream")
			}
			if tcase.Token != "" {
				req = req.Header("Authorization", "Bearer "+tcase.Token)
			}
			if tcase.Cookie != "" {
				req = req.Cookie("session_id", tcase.Cookie).
					Header("X-Csrf-Token", testutil.UserCSRF(tcase.Cookie))
			}
			if tcase.Origin != "" {
				req = req.Header("Origin", tcase.Origin)
			}

			tt := req.Expect(t).Status(tcase.ExpectStatus)
			if tcase.ExpectHeader[0] != "" {
				tt.Header(tcase.ExpectHeader[0], tcase.ExpectHeader[1])
			}
			if tcase.ExpectBody != "" {
				tt.Body(tcase.ExpectBody)
			}
			tt.End()
		})
	}
}

// The endpoint is served at /mcp and nowhere else.
func TestMCPRouting(t *testing.T) {
	ctx := context.Background()
	usr, _ := testutil.NewUser(t, ctx)

	t.Run("not under /api", func(t *testing.T) {
		res := postMCPTo(t, "/api/mcp", usr.Token, nil, mcpPing)
		assertEqual(t, res.Status, http.StatusNotFound)
		assertEqual(t, res.Raw, `{"message":"Not found"}`)
	})

	// Anything but the exact path belongs to the frontend, which is not
	// running during tests.
	for _, path := range []string{"/mcp/", "/mcp/tools", "/mcpx"} {
		t.Run(path+" is left to the frontend", func(t *testing.T) {
			res := postMCPTo(t, path, usr.Token, nil, mcpPing)
			if res.Status == http.StatusOK || strings.Contains(res.Raw, "jsonrpc") {
				t.Errorf("%s was answered by the MCP endpoint: %d %s", path, res.Status, res.Raw)
			}
		})
	}
}

// The protocol is the SDK's business and is tested there. These tests pin
// down how the endpoint is configured: stateless, JSON only, tools only.
func TestMCPTransport(t *testing.T) {
	ctx := context.Background()
	usr, _ := testutil.NewUser(t, ctx)

	t.Run("ids are echoed", func(t *testing.T) {
		for _, id := range []string{`"abc"`, `7`} {
			res := postMCP(t, usr.Token, nil, `{"jsonrpc":"2.0","id":`+id+`,"method":"ping"}`)
			assertEqual(t, res.Status, http.StatusOK)
			assertEqual(t, res.Header.Get("Content-Type"), "application/json")
			if !strings.HasPrefix(res.Raw, `{"jsonrpc":"2.0","id":`+id+`,`) {
				t.Errorf("id %s not echoed verbatim: %s", id, res.Raw)
			}
		}
	})

	t.Run("notifications get 202 with empty body", func(t *testing.T) {
		res := postMCP(t, usr.Token, nil, `{"jsonrpc":"2.0","method":"notifications/initialized"}`)
		assertEqual(t, res.Status, http.StatusAccepted)
		assertEqual(t, res.Raw, "")
	})

	t.Run("malformed requests", func(t *testing.T) {
		tests := []struct {
			Name         string
			Headers      map[string]string
			Body         string
			ExpectStatus int
		}{
			{"parse error", nil, `{"jsonrpc":"2.0",`, http.StatusBadRequest},
			{"wrong jsonrpc version", nil, `{"jsonrpc":"1.0","id":5,"method":"ping"}`, http.StatusBadRequest},
			{"unsupported version header", map[string]string{"MCP-Protocol-Version": "1999-01-01"},
				mcpPing, http.StatusBadRequest},
			{"content type", map[string]string{"Content-Type": "text/plain"},
				mcpPing, http.StatusUnsupportedMediaType},
			{"accept without event stream", map[string]string{"Accept": "application/json"},
				mcpPing, http.StatusBadRequest},
			{"body too large", nil,
				`{"jsonrpc":"2.0","id":1,"method":"ping","params":{"x":"` + strings.Repeat("a", 4<<20) + `"}}`,
				http.StatusRequestEntityTooLarge},
		}

		for _, tcase := range tests {
			t.Run(tcase.Name, func(t *testing.T) {
				assertEqual(t, postMCP(t, usr.Token, tcase.Headers, tcase.Body).Status, tcase.ExpectStatus)
			})
		}
	})

	t.Run("stateless: no session id", func(t *testing.T) {
		res := postMCP(t, usr.Token, nil, rpc(1, "initialize", initializeParams("2025-11-25")))
		assertEqual(t, res.Status, http.StatusOK)
		assertEqual(t, res.Header.Get("Mcp-Session-Id"), "")
	})
}

func TestMCPLegacyEra(t *testing.T) {
	ctx := context.Background()
	usr, _ := testutil.NewUser(t, ctx)

	t.Run("initialize", func(t *testing.T) {
		tests := []struct{ Requested, Expect string }{
			{"2025-11-25", "2025-11-25"},
			{"2025-06-18", "2025-06-18"},
			{"2025-03-26", "2025-03-26"},
			{"2024-11-05", "2024-11-05"},
			{"1999-01-01", "2025-11-25"},
		}
		for _, tcase := range tests {
			res := rpcResult(t, postMCP(t, usr.Token, nil, rpc(1, "initialize", initializeParams(tcase.Requested))))
			assertEqual(t, res["protocolVersion"], tcase.Expect)
			assertEqual(t, res["serverInfo"], obj{"name": "linksort", "title": "Linksort", "version": "1.0.0"})
			assertEqual(t, res["capabilities"], obj{"tools": obj{}})
			assertContains(t, res["instructions"].(string), "get_links")
		}
	})

	t.Run("ping", func(t *testing.T) {
		assertEqual(t, rpcResult(t, postMCP(t, usr.Token, nil, rpc(1, "ping", nil))), obj{})
	})

	t.Run("tools/list", func(t *testing.T) {
		res := rpcResult(t, postMCP(t, usr.Token, map[string]string{"MCP-Protocol-Version": "2025-06-18"},
			rpc(1, "tools/list", nil)))
		tools := res["tools"].([]interface{})

		names := []string{}
		for _, raw := range tools {
			tl := raw.(obj)
			names = append(names, tl["name"].(string))

			schema := tl["inputSchema"].(obj)
			assertEqual(t, schema["type"], "object")
			assertEqual(t, schema["additionalProperties"], false)
			if tl["title"] == "" || tl["description"] == "" {
				t.Errorf("%s: missing title or description", tl["name"])
			}

			// Hints that are false are left out, except for the two that
			// default to true.
			ann := tl["annotations"].(obj)
			hint := func(k string) bool { v, _ := ann[k].(bool); return v }
			for _, k := range []string{"title", "destructiveHint", "openWorldHint"} {
				if _, ok := ann[k]; !ok {
					t.Errorf("%s: annotations lack %q", tl["name"], k)
				}
			}

			// Tools that overwrite or remove something are marked as
			// destructive. Moving a link replaces the folder it was in.
			name := tl["name"].(string)
			verb, _, _ := strings.Cut(name, "_")
			assertEqual(t, hint("readOnlyHint"), verb == "get")
			assertEqual(t, hint("destructiveHint"),
				verb == "update" || verb == "delete" || verb == "add" || verb == "remove")
			assertEqual(t, hint("idempotentHint"), verb != "create")
			assertEqual(t, hint("openWorldHint"), name == "create_link")

			// IDs are constrained to the shapes the server accepts.
			for prop, raw := range schema["properties"].(obj) {
				if _, ok := raw.(obj)["pattern"]; strings.HasSuffix(prop, "Id") && !ok {
					t.Errorf("%s: %q has no pattern", name, prop)
				}
			}
		}
		assertEqual(t, names, mcpToolNames)
	})

	t.Run("unknown method", func(t *testing.T) {
		assertEqual(t, postMCP(t, usr.Token, nil, rpc(1, "links/steal", nil)).Status, http.StatusBadRequest)
	})
}

func TestMCPModernEra(t *testing.T) {
	ctx := context.Background()
	usr, _ := testutil.NewUser(t, ctx)

	assertModernResult := func(t *testing.T, res obj) {
		t.Helper()
		assertEqual(t, res["resultType"], "complete")
		meta := res["_meta"].(obj)
		assertEqual(t, meta["io.modelcontextprotocol/serverInfo"].(obj)["name"], "linksort")
	}

	t.Run("server/discover", func(t *testing.T) {
		res := modernCall(t, usr, "server/discover", "", nil)
		assertModernResult(t, res)
		assertEqual(t, res["supportedVersions"].([]interface{})[0], mcpModernVersion)
		assertEqual(t, res["capabilities"], obj{"tools": obj{}})
		assertEqual(t, res["cacheScope"], "public")
		if res["ttlMs"].(float64) <= 0 {
			t.Error("expected a positive ttlMs")
		}
		assertContains(t, res["instructions"].(string), "get_user")
	})

	t.Run("tools/list", func(t *testing.T) {
		res := modernCall(t, usr, "tools/list", "", nil)
		assertModernResult(t, res)
		assertEqual(t, len(res["tools"].([]interface{})), len(mcpToolNames))
		assertEqual(t, res["cacheScope"], "public")
		if res["ttlMs"].(float64) <= 0 {
			t.Error("expected a positive ttlMs")
		}
	})

	t.Run("tools/call", func(t *testing.T) {
		res := modernCall(t, usr, "tools/call", "get_user", obj{"name": "get_user", "arguments": obj{}})
		assertModernResult(t, res)
		assertEqual(t, res["isError"], nil)
		assertContains(t, res["content"].([]interface{})[0].(obj)["text"].(string), usr.Email)

		// Failures are reported the same way in this era.
		res = modernCall(t, usr, "tools/call", "get_link", obj{"name": "get_link", "arguments": obj{}})
		assertModernResult(t, res)
		assertEqual(t, res["isError"], true)
	})

	t.Run("unknown method", func(t *testing.T) {
		res := postMCP(t, usr.Token, modernHeaders("links/steal", ""), rpc(1, "links/steal", modernParams(nil)))
		assertEqual(t, res.Status, http.StatusNotFound)
		code, _ := rpcError(t, res)
		assertEqual(t, code, -32601)
		assertEqual(t, res.Body["id"], float64(1))
	})

	t.Run("headers must match the body", func(t *testing.T) {
		call := rpc(1, "tools/call", modernParams(obj{"name": "get_user", "arguments": obj{}}))

		for name, headers := range map[string]map[string]string{
			"mismatched Mcp-Method": modernHeaders("tools/list", "get_user"),
			"mismatched Mcp-Name":   modernHeaders("tools/call", "get_links"),
			"missing Mcp-Name":      modernHeaders("tools/call", ""),
		} {
			t.Run(name, func(t *testing.T) {
				res := postMCP(t, usr.Token, headers, call)
				assertEqual(t, res.Status, http.StatusBadRequest)
				code, _ := rpcError(t, res)
				assertEqual(t, code, -32020)
			})
		}
	})
}

func TestMCPToolCallErrors(t *testing.T) {
	ctx := context.Background()
	usr, _ := testutil.NewUser(t, ctx)

	t.Run("unknown tool is a protocol error", func(t *testing.T) {
		res := postMCP(t, usr.Token, nil, rpc(1, "tools/call", obj{"name": "drop_database", "arguments": obj{}}))
		assertEqual(t, res.Status, http.StatusOK)
		code, msg := rpcError(t, res)
		assertEqual(t, code, -32602)
		assertContains(t, msg, "drop_database")
	})

	t.Run("arguments must be an object", func(t *testing.T) {
		assertEqual(t, toolError(t, usr, "get_user", []interface{}{}), "The arguments must be an object.")
		assertEqual(t, toolError(t, usr, "get_user", "x"), "The arguments must be an object.")
	})

	t.Run("unknown and wrong-typed arguments", func(t *testing.T) {
		assertEqual(t, toolError(t, usr, "get_user", obj{"foo": 1}), `Unknown argument "foo".`)
		assertEqual(t, toolError(t, usr, "get_links", obj{"favorite": "yes"}),
			`The argument "favorite" must be a boolean, not string.`)
		assertEqual(t, toolError(t, usr, "get_links", obj{"page": 1.5}),
			`The argument "page" must be an integer, not number 1.5.`)
		assertEqual(t, toolError(t, usr, "update_link", obj{"linkId": "x", "userTags": "go"}),
			`The argument "userTags" must be an array, not string.`)
		assertEqual(t, toolError(t, usr, "get_link", obj{"linkId": 12}),
			`The argument "linkId" must be a string, not number.`)
		assertEqual(t, toolError(t, usr, "update_link", obj{"linkId": noSuchLinkID, "userTags": []interface{}{1}}),
			`Each item of the argument "userTags" must be a string, not number.`)
	})

	t.Run("null arguments are treated as empty", func(t *testing.T) {
		res := rpcResult(t, postMCP(t, usr.Token, nil, rpc(1, "tools/call", obj{"name": "get_user", "arguments": nil})))
		assertEqual(t, res["isError"], nil)
	})
}

func TestMCPGetUser(t *testing.T) {
	ctx := context.Background()
	usr, _ := testutil.NewUser(t, ctx)

	_, text := callTool(t, usr, "get_user", nil)
	if strings.Contains(text, usr.Token) || strings.Contains(text, `"token"`) {
		t.Fatalf("get_user leaks the API token: %s", text)
	}
	for _, secret := range []string{usr.SessionID, "password", "sessionId"} {
		if strings.Contains(text, secret) {
			t.Errorf("get_user contains %q: %s", secret, text)
		}
	}

	u := toolJSON(t, usr, "get_user", obj{})["user"].(obj)
	assertEqual(t, u["id"], usr.ID)
	assertEqual(t, u["email"], usr.Email)
	assertEqual(t, u["firstName"], usr.FirstName)
	assertEqual(t, u["folderTree"].(obj)["id"], "root")
	assertEqual(t, u["tagTree"].(obj)["path"], "root")
	assertEqual(t, u["userTags"], obj{})
}

func TestMCPGetLinks(t *testing.T) {
	ctx := context.Background()
	usr, _ := testutil.NewUser(t, ctx)
	other, _ := testutil.NewUser(t, ctx)
	_ = testutil.NewLink(t, ctx, other)

	// Links are sorted by createdAt alone, which has millisecond precision, so
	// give them distinct timestamps to make the order deterministic.
	store := db.NewLinkStore(testutil.Mongo())
	newLink := func(age time.Duration) *model.Link {
		l := testutil.NewLink(t, ctx, usr)
		l.CreatedAt = time.Now().Add(-age)
		if _, err := store.UpdateLink(ctx, l); err != nil {
			t.Fatal(err)
		}
		return l
	}
	l1 := newLink(4 * time.Hour)
	l2 := newLink(3 * time.Hour)
	l3 := newLink(2 * time.Hour)
	l4 := newLink(1 * time.Hour)
	usr = testutil.GetUser(t, ctx, usr.Email)
	f := testutil.NewFolder(t, ctx, usr, "root")

	toolJSON(t, usr, "update_link", obj{"linkId": l1.ID, "isFavorite": true, "userTags": []string{"to-read"}})
	toolJSON(t, usr, "update_link", obj{"linkId": l2.ID, "annotation": "A note"})
	toolJSON(t, usr, "update_link", obj{"linkId": l3.ID, "folderId": f.ID, "title": "Zebracorn migration patterns"})
	toolJSON(t, usr, "create_highlight", obj{"linkId": l4.ID, "exact": "highlighted words", "note": "hl note"})

	tests := []struct {
		Name   string
		Args   obj
		Expect []string
	}{
		{"all, newest first", obj{}, []string{l4.ID, l3.ID, l2.ID, l1.ID}},
		{"oldest first", obj{"sort": "oldest"}, []string{l1.ID, l2.ID, l3.ID, l4.ID}},
		{"search", obj{"search": "zebracorn"}, []string{l3.ID}},
		{"favorite", obj{"favorite": true}, []string{l1.ID}},
		{"favorite false means no filter", obj{"favorite": false}, []string{l4.ID, l3.ID, l2.ID, l1.ID}},
		{"annotated", obj{"annotated": true}, []string{l4.ID, l2.ID}},
		{"folder", obj{"folderId": f.ID}, []string{l3.ID}},
		{"user tag", obj{"userTag": "to-read"}, []string{l1.ID}},
		{"combined filters", obj{"favorite": true, "annotated": true}, []string{}},
		{"page size", obj{"size": 3, "sort": "oldest"}, []string{l1.ID, l2.ID, l3.ID}},
		{"second page", obj{"size": 3, "page": 1, "sort": "oldest"}, []string{l4.ID}},
		{"past the end", obj{"size": 3, "page": 5}, []string{}},
	}

	for _, tcase := range tests {
		t.Run(tcase.Name, func(t *testing.T) {
			res := toolJSON(t, usr, "get_links", tcase.Args)
			assertEqual(t, linkIDs(res), tcase.Expect)
		})
	}

	t.Run("page and size are reported", func(t *testing.T) {
		res := toolJSON(t, usr, "get_links", obj{})
		assertEqual(t, res["page"], 0)
		assertEqual(t, res["size"], 18)
		res = toolJSON(t, usr, "get_links", obj{"size": 2, "page": 1})
		assertEqual(t, res["page"], 1)
		assertEqual(t, res["size"], 2)
	})

	t.Run("list items are trimmed", func(t *testing.T) {
		_, text := callTool(t, usr, "get_links", obj{"annotated": true})
		for _, key := range []string{`"corpus"`, `"summary"`, `"userId"`, `"tagDetails"`, `"isSummarized"`, `"isArticle"`, `"prefix"`} {
			if strings.Contains(text, key) {
				t.Errorf("get_links result contains %s", key)
			}
		}

		links := toolJSON(t, usr, "get_links", obj{"annotated": true})["links"].([]interface{})
		first := links[0].(obj)
		assertEqual(t, first["id"], l4.ID)
		for _, key := range []string{"url", "title", "annotation", "isAnnotated", "isFavorite", "folderId", "userTags", "createdAt"} {
			if _, ok := first[key]; !ok {
				t.Errorf("list item lacks %q", key)
			}
		}
		hl := first["highlights"].([]interface{})[0].(obj)
		assertEqual(t, len(hl), 3)
		assertEqual(t, hl["exact"], "highlighted words")
		assertEqual(t, hl["note"], "hl note")
		assertEqual(t, links[1].(obj)["annotation"], "A note")
	})

	t.Run("invalid arguments", func(t *testing.T) {
		assertEqual(t, toolError(t, usr, "get_links", obj{"size": 101}), "size: This value exceeds the maximum of 100.")
		assertEqual(t, toolError(t, usr, "get_links", obj{"page": -1}), "page: This value does not meet the minimum of 0.")
		// A page this large used to overflow the offset and fail with a 500.
		assertEqual(t, toolError(t, usr, "get_links", obj{"page": 9223372036854775807, "size": 100}),
			"page: This value exceeds the maximum of 100000.")
		assertEqual(t, toolError(t, usr, "get_links", obj{"sort": "random"}), "sort: This is not valid.")
		assertEqual(t, toolError(t, usr, "get_links", obj{"folderId": "root"}), "folderId: This is not valid.")
	})
}

func TestMCPGetLink(t *testing.T) {
	ctx := context.Background()
	usr, _ := testutil.NewUser(t, ctx)
	other, _ := testutil.NewUser(t, ctx)
	othersLink := testutil.NewLink(t, ctx, other)

	// 30 characters, but 3 + 4 + 1 bytes each: windows must count runes.
	lnk := testutil.NewLink(t, ctx, usr)
	lnk.Corpus = strings.Repeat("é🌍x", 10)
	if _, err := db.NewLinkStore(testutil.Mongo()).UpdateLink(ctx, lnk); err != nil {
		t.Fatal(err)
	}

	t.Run("link without corpus field", func(t *testing.T) {
		_, text := callTool(t, usr, "get_link", obj{"linkId": lnk.ID, "corpusLimit": 0})
		var res struct {
			Link map[string]json.RawMessage `json:"link"`
		}
		if err := json.Unmarshal([]byte(text), &res); err != nil {
			t.Fatal(err)
		}
		if _, ok := res.Link["corpus"]; ok {
			t.Error("link must not contain corpus")
		}
		for _, key := range []string{"id", "url", "title", "summary", "highlights", "annotation", "userTags", "tagPaths"} {
			if _, ok := res.Link[key]; !ok {
				t.Errorf("link lacks %q", key)
			}
		}
		assertEqual(t, string(res.Link["id"]), `"`+lnk.ID+`"`)
	})

	tests := []struct {
		Name       string
		Args       obj
		Text       string
		Offset     int
		HasMore    bool
		NextOffset interface{} // nil means absent
	}{
		{"default window is everything", obj{}, lnk.Corpus, 0, false, nil},
		{"first window", obj{"corpusLimit": 4}, "é🌍xé", 0, true, 4},
		{"middle window", obj{"corpusOffset": 4, "corpusLimit": 4}, "🌍xé🌍", 4, true, 8},
		{"last window", obj{"corpusOffset": 28, "corpusLimit": 10}, "🌍x", 28, false, nil},
		{"exact end", obj{"corpusOffset": 27, "corpusLimit": 3}, "é🌍x", 27, false, nil},
		{"offset past the end", obj{"corpusOffset": 1000}, "", 30, false, nil},
		{"limit 0 leaves the text out", obj{"corpusLimit": 0}, "", 0, true, 0},
	}

	for _, tcase := range tests {
		t.Run(tcase.Name, func(t *testing.T) {
			args := obj{"linkId": lnk.ID}
			for k, v := range tcase.Args {
				args[k] = v
			}
			c := toolJSON(t, usr, "get_link", args)["corpus"].(obj)
			assertEqual(t, c["text"], tcase.Text)
			assertEqual(t, c["offset"], tcase.Offset)
			assertEqual(t, c["length"], len([]rune(tcase.Text)))
			assertEqual(t, c["totalLength"], 30)
			assertEqual(t, c["hasMore"], tcase.HasMore)
			assertEqual(t, c["nextOffset"], tcase.NextOffset)
		})
	}

	t.Run("errors", func(t *testing.T) {
		assertEqual(t, toolError(t, usr, "get_link", obj{}), "linkId: This field is required.")
		assertEqual(t, toolError(t, usr, "get_link", obj{"linkId": lnk.ID, "corpusLimit": 100001}),
			"corpusLimit: This value exceeds the maximum of 100000.")
		assertEqual(t, toolError(t, usr, "get_link", obj{"linkId": lnk.ID, "corpusOffset": -1}),
			"corpusOffset: This value does not meet the minimum of 0.")
		for _, id := range []string{noSuchLinkID, "not-an-id", othersLink.ID} {
			assertEqual(t, toolError(t, usr, "get_link", obj{"linkId": id}), "The requested resource was not found")
		}
	})
}

func TestMCPCreateLink(t *testing.T) {
	ctx := context.Background()
	usr, _ := testutil.NewUser(t, ctx)

	l := toolLink(t, usr, "create_link", obj{"url": "https://example.com/article?a=1&b=2"})
	assertEqual(t, l["url"], "https://example.com/article?a=1&b=2")
	assertEqual(t, l["title"], "Testing") // from the test analyzer
	assertEqual(t, l["userId"], usr.ID)
	restGetLink(t, usr, l["id"].(string), http.StatusOK)

	assertToolErrors(t, usr, "create_link", []toolErrorCase{
		{"no url", obj{}, "url: This field is required."},
		{"not a url", obj{"url": "not a url"}, "url: This is not valid."},
		{"not http", obj{"url": "ftp://example.com/file"}, "url: This is not valid."},
		{"url too long", obj{"url": "https://example.com/" + strings.Repeat("a", 2048)},
			"url: This field must be less than 2048 characters long."},
		// The analyzer ignores metadata passed on creation, so the tool only takes the URL.
		{"metadata is not accepted", obj{"url": "https://example.com", "title": "x"}, `Unknown argument "title".`},
		{"unknown argument", obj{"url": "https://example.com", "folderId": "root"}, `Unknown argument "folderId".`},
	})
}

func TestMCPUpdateLink(t *testing.T) {
	ctx := context.Background()
	usr, _ := testutil.NewUser(t, ctx)
	lnk := testutil.NewLink(t, ctx, usr)
	f := testutil.NewFolder(t, ctx, usr, "root")

	update := func(t *testing.T, args obj) obj {
		t.Helper()
		args["linkId"] = lnk.ID
		return toolLink(t, usr, "update_link", args)
	}

	t.Run("favorite", func(t *testing.T) {
		assertEqual(t, update(t, obj{"isFavorite": true})["isFavorite"], true)
		assertEqual(t, restGetLink(t, usr, lnk.ID, http.StatusOK)["isFavorite"], true)
		assertEqual(t, update(t, obj{"isFavorite": false})["isFavorite"], false)
	})

	t.Run("folder", func(t *testing.T) {
		assertEqual(t, update(t, obj{"folderId": f.ID})["folderId"], f.ID)
		assertEqual(t, update(t, obj{"folderId": "root"})["folderId"], "root")
		assertEqual(t, toolError(t, usr, "update_link", obj{"linkId": lnk.ID, "folderId": noSuchFolderID}),
			"folderId: This folder does not exist.")
		assertEqual(t, toolError(t, usr, "update_link", obj{"linkId": lnk.ID, "folderId": "inbox"}),
			"folderId: This is not valid.")
	})

	t.Run("annotation", func(t *testing.T) {
		l := update(t, obj{"annotation": "Worth rereading"})
		assertEqual(t, l["annotation"], "Worth rereading")
		assertEqual(t, l["isAnnotated"], true)
		l = update(t, obj{"annotation": ""})
		assertEqual(t, l["annotation"], "")
		assertEqual(t, l["isAnnotated"], false)
	})

	t.Run("metadata, other fields untouched", func(t *testing.T) {
		l := update(t, obj{"title": "New title", "site": "New site"})
		assertEqual(t, l["title"], "New title")
		assertEqual(t, l["site"], "New site")
		assertEqual(t, l["url"], lnk.URL)
	})

	t.Run("user tags", func(t *testing.T) {
		assertEqual(t, update(t, obj{"userTags": []string{"to-read", "go"}})["userTags"], []interface{}{"to-read", "go"})
		assertEqual(t, toolJSON(t, usr, "get_user", nil)["user"].(obj)["userTags"], obj{"to-read": 1, "go": 1})

		assertEqual(t, update(t, obj{"userTags": []string{"go"}})["userTags"], []interface{}{"go"})
		assertEqual(t, toolJSON(t, usr, "get_user", nil)["user"].(obj)["userTags"], obj{"go": 1})

		for _, bad := range []string{"Bad Tag", "UPPER", "double--dash", "-lead", ""} {
			msg := toolError(t, usr, "update_link", obj{"linkId": lnk.ID, "userTags": []string{"ok", bad}})
			assertContains(t, msg, fmt.Sprintf("userTags: %q is not a valid tag.", bad))
		}
		// Nothing was changed by the failed calls.
		assertEqual(t, toolLink(t, usr, "get_link", obj{"linkId": lnk.ID})["userTags"], []interface{}{"go"})

		assertEqual(t, update(t, obj{"userTags": []string{}})["userTags"], []interface{}{})
	})

	t.Run("errors", func(t *testing.T) {
		assertEqual(t, toolError(t, usr, "update_link", obj{"title": "x"}), "linkId: This field is required.")
		assertEqual(t, toolError(t, usr, "update_link", obj{"linkId": lnk.ID, "url": "nope"}), "url: This is not valid.")
		assertEqual(t, toolError(t, usr, "update_link", obj{"linkId": lnk.ID, "id": "x"}), `Unknown argument "id".`)
		assertEqual(t, toolError(t, usr, "update_link", obj{"linkId": lnk.ID, "isFavorite": "true"}),
			`The argument "isFavorite" must be a boolean, not string.`)
	})
}

func TestMCPLinkFolders(t *testing.T) {
	ctx := context.Background()
	usr, _ := testutil.NewUser(t, ctx)
	lnk := testutil.NewLink(t, ctx, usr)
	f1 := testutil.NewFolder(t, ctx, usr, "root")
	f2 := testutil.NewFolder(t, ctx, usr, "root")

	inFolder := func(t *testing.T, folderID string) []string {
		t.Helper()
		return linkIDs(toolJSON(t, usr, "get_links", obj{"folderId": folderID}))
	}

	t.Run("add", func(t *testing.T) {
		l := toolLink(t, usr, "add_link_to_folder", obj{"linkId": lnk.ID, "folderId": f1.ID})
		assertEqual(t, l["id"], lnk.ID)
		assertEqual(t, l["folderId"], f1.ID)
		assertEqual(t, inFolder(t, f1.ID), []string{lnk.ID})
		assertEqual(t, restGetLink(t, usr, lnk.ID, http.StatusOK)["folderId"], f1.ID)
	})

	t.Run("add moves the link out of its previous folder", func(t *testing.T) {
		for i := 0; i < 2; i++ { // the second call changes nothing
			l := toolLink(t, usr, "add_link_to_folder", obj{"linkId": lnk.ID, "folderId": f2.ID})
			assertEqual(t, l["folderId"], f2.ID)
		}
		assertEqual(t, inFolder(t, f1.ID), []string{})
		assertEqual(t, inFolder(t, f2.ID), []string{lnk.ID})
	})

	t.Run("add errors", func(t *testing.T) {
		assertToolErrors(t, usr, "add_link_to_folder", []toolErrorCase{
			{"no link", obj{"folderId": f1.ID}, "linkId: This field is required."},
			{"no folder", obj{"linkId": lnk.ID}, "folderId: This field is required."},
			{"root", obj{"linkId": lnk.ID, "folderId": "root"}, "folderId: This is not valid."},
			{"not an id", obj{"linkId": lnk.ID, "folderId": "inbox"}, "folderId: This is not valid."},
			{"missing folder", obj{"linkId": lnk.ID, "folderId": noSuchFolderID}, "folderId: This folder does not exist."},
			{"missing link", obj{"linkId": noSuchLinkID, "folderId": f1.ID},
				"The requested resource was not found"},
			{"unknown argument", obj{"linkId": lnk.ID, "folderId": f1.ID, "title": "x"}, `Unknown argument "title".`},
		})
		// Nothing was changed by the failed calls.
		assertEqual(t, inFolder(t, f2.ID), []string{lnk.ID})
	})

	t.Run("remove", func(t *testing.T) {
		for i := 0; i < 2; i++ { // removing a link that is in no folder is fine
			l := toolLink(t, usr, "remove_link_from_folder", obj{"linkId": lnk.ID})
			assertEqual(t, l["id"], lnk.ID)
			assertEqual(t, l["folderId"], "root")
		}
		assertEqual(t, inFolder(t, f2.ID), []string{})
		restGetLink(t, usr, lnk.ID, http.StatusOK)
		if testutil.GetUser(t, ctx, usr.Email).FolderTree.BFS(f2.ID) == nil {
			t.Error("the folder itself must be kept")
		}
	})

	t.Run("remove errors", func(t *testing.T) {
		assertEqual(t, toolError(t, usr, "remove_link_from_folder", obj{}), "linkId: This field is required.")
		assertEqual(t, toolError(t, usr, "remove_link_from_folder", obj{"linkId": noSuchLinkID}),
			"The requested resource was not found")
		assertEqual(t, toolError(t, usr, "remove_link_from_folder", obj{"linkId": lnk.ID, "folderId": f1.ID}),
			`Unknown argument "folderId".`)
	})
}

func TestMCPDeleteAndSummarizeLink(t *testing.T) {
	ctx := context.Background()
	usr, _ := testutil.NewUser(t, ctx)

	t.Run("delete", func(t *testing.T) {
		lnk := testutil.NewLink(t, ctx, usr)
		toolJSON(t, usr, "update_link", obj{"linkId": lnk.ID, "userTags": []string{"gone"}})

		assertEqual(t, toolJSON(t, usr, "delete_link", obj{"linkId": lnk.ID}), obj{"deleted": true, "linkId": lnk.ID})
		restGetLink(t, usr, lnk.ID, http.StatusNotFound)
		assertEqual(t, toolJSON(t, usr, "get_user", nil)["user"].(obj)["userTags"], obj{})

		assertEqual(t, toolError(t, usr, "delete_link", obj{"linkId": lnk.ID}), "The requested resource was not found")
		assertEqual(t, toolError(t, usr, "delete_link", obj{}), "linkId: This field is required.")
	})

	t.Run("summarize", func(t *testing.T) {
		lnk := testutil.NewLink(t, ctx, usr) // an article with a corpus

		l := toolLink(t, usr, "summarize_link", obj{"linkId": lnk.ID})
		assertEqual(t, l["summary"], "summary") // from the test analyzer
		assertEqual(t, l["isSummarized"], true)

		// Summarizing again returns the stored summary.
		assertEqual(t, toolLink(t, usr, "summarize_link", obj{"linkId": lnk.ID})["summary"], "summary")
		assertEqual(t, toolLink(t, usr, "get_link", obj{"linkId": lnk.ID})["summary"], "summary")

		assertEqual(t, toolError(t, usr, "summarize_link", obj{"linkId": noSuchLinkID}),
			"The requested resource was not found")
	})
}

func TestMCPHighlights(t *testing.T) {
	ctx := context.Background()
	usr, _ := testutil.NewUser(t, ctx)
	lnk := testutil.NewLink(t, ctx, usr)

	res := toolJSON(t, usr, "create_highlight", obj{
		"linkId": lnk.ID, "exact": "  the passage  ", "prefix": "before ", "suffix": " after", "start": 3, "end": 14, "note": "why",
	})
	hl := res["highlight"].(obj)
	hlID := hl["id"].(string)
	if hlID == "" {
		t.Fatal("expected a highlight id")
	}
	assertEqual(t, hl["exact"], "the passage")
	assertEqual(t, hl["note"], "why")
	assertEqual(t, hl["start"], 3)
	assertEqual(t, len(res["link"].(obj)["highlights"].([]interface{})), 1)
	assertEqual(t, res["link"].(obj)["isAnnotated"], true)

	second := toolJSON(t, usr, "create_highlight", obj{"linkId": lnk.ID, "exact": "second"})
	assertEqual(t, second["highlight"].(obj)["exact"], "second")
	secondID := second["highlight"].(obj)["id"].(string)

	t.Run("create errors", func(t *testing.T) {
		assertEqual(t, toolError(t, usr, "create_highlight", obj{"linkId": lnk.ID}), "exact: This field is required.")
		assertEqual(t, toolError(t, usr, "create_highlight", obj{"linkId": lnk.ID, "exact": "   "}), "exact: This field is required.")
		assertEqual(t, toolError(t, usr, "create_highlight", obj{"linkId": lnk.ID, "exact": "x", "start": -1}),
			"start: This value does not meet the minimum of 0.")
		assertEqual(t, toolError(t, usr, "create_highlight", obj{"exact": "x"}), "linkId: This field is required.")
	})

	t.Run("update", func(t *testing.T) {
		l := toolLink(t, usr, "update_highlight", obj{"linkId": lnk.ID, "highlightId": hlID, "note": "updated"})
		assertEqual(t, l["highlights"].([]interface{})[0].(obj)["note"], "updated")

		l = toolLink(t, usr, "update_highlight", obj{"linkId": lnk.ID, "highlightId": hlID, "note": ""})
		assertEqual(t, l["highlights"].([]interface{})[0].(obj)["note"], "")

		assertEqual(t, toolError(t, usr, "update_highlight", obj{"linkId": lnk.ID, "highlightId": hlID}),
			"note: This field is required.")
		assertEqual(t, toolError(t, usr, "update_highlight", obj{"linkId": lnk.ID, "highlightId": "nope", "note": "x"}),
			"The requested resource was not found")
	})

	t.Run("delete", func(t *testing.T) {
		l := toolLink(t, usr, "delete_highlight", obj{"linkId": lnk.ID, "highlightId": hlID})
		hls := l["highlights"].([]interface{})
		assertEqual(t, len(hls), 1)
		assertEqual(t, hls[0].(obj)["id"], secondID)

		assertEqual(t, toolError(t, usr, "delete_highlight", obj{"linkId": lnk.ID, "highlightId": hlID}),
			"The requested resource was not found")

		l = toolLink(t, usr, "delete_highlight", obj{"linkId": lnk.ID, "highlightId": secondID})
		assertEqual(t, l["highlights"], []interface{}{})
		assertEqual(t, l["isAnnotated"], false)
	})
}

func TestMCPFolders(t *testing.T) {
	ctx := context.Background()
	usr, _ := testutil.NewUser(t, ctx)

	parent := toolJSON(t, usr, "create_folder", obj{"name": "Reading"})
	pf := parent["folder"].(obj)
	parentID := pf["id"].(string)
	assertEqual(t, pf["name"], "Reading")
	assertEqual(t, pf["parentId"], "root")
	assertEqual(t, parent["folderTree"].(obj)["children"].([]interface{})[0].(obj)["id"], parentID)

	child := toolJSON(t, usr, "create_folder", obj{"name": "Papers", "parentId": parentID})["folder"].(obj)
	childID := child["id"].(string)
	assertEqual(t, child["parentId"], parentID)

	stored := testutil.GetUser(t, ctx, usr.Email).FolderTree
	if n := stored.BFS(childID); n == nil || n.Name != "Papers" || stored.BFS(parentID).Children[0].ID != childID {
		t.Fatalf("nested folder not stored under its parent: %+v", stored)
	}

	t.Run("create errors", func(t *testing.T) {
		assertEqual(t, toolError(t, usr, "create_folder", obj{}), "name: This field is required.")
		assertEqual(t, toolError(t, usr, "create_folder", obj{"name": "x", "parentId": noSuchFolderID}),
			"The given parent folder was not found.")
		assertEqual(t, toolError(t, usr, "create_folder", obj{"name": "x", "parentId": "root"}), "parentId: This is not valid.")
	})

	t.Run("rename only", func(t *testing.T) {
		f := toolJSON(t, usr, "update_folder", obj{"folderId": childID, "name": "Research papers"})["folder"].(obj)
		assertEqual(t, f, obj{"id": childID, "name": "Research papers", "parentId": parentID})
	})

	t.Run("move only keeps the name", func(t *testing.T) {
		f := toolJSON(t, usr, "update_folder", obj{"folderId": childID, "parentId": "root"})["folder"].(obj)
		assertEqual(t, f, obj{"id": childID, "name": "Research papers", "parentId": "root"})

		f = toolJSON(t, usr, "update_folder", obj{"folderId": childID, "parentId": parentID})["folder"].(obj)
		assertEqual(t, f, obj{"id": childID, "name": "Research papers", "parentId": parentID})
		assertEqual(t, testutil.GetUser(t, ctx, usr.Email).FolderTree.BFS(parentID).Children[0].Name, "Research papers")
	})

	t.Run("update errors", func(t *testing.T) {
		assertEqual(t, toolError(t, usr, "update_folder", obj{"folderId": childID}),
			"Give a new 'name', a new 'parentId', or both.")
		assertEqual(t, toolError(t, usr, "update_folder", obj{"folderId": "root", "name": "x"}), "folderId: This is not valid.")
		assertEqual(t, toolError(t, usr, "update_folder", obj{"folderId": "abc", "name": "x"}), "folderId: This is not valid.")
		assertEqual(t, toolError(t, usr, "update_folder", obj{"folderId": noSuchFolderID, "name": "x"}), "The given folder was not found.")
		assertEqual(t, toolError(t, usr, "update_folder", obj{"folderId": noSuchFolderID, "parentId": "root"}), "The given folder was not found.")
		assertEqual(t, toolError(t, usr, "update_folder", obj{"folderId": childID, "parentId": noSuchFolderID}),
			"The destination folder was not found.")
		// Moving a folder into its own subtree fails and changes nothing.
		assertEqual(t, toolError(t, usr, "update_folder", obj{"folderId": parentID, "parentId": childID}),
			"The destination folder was not found.")
		if testutil.GetUser(t, ctx, usr.Email).FolderTree.BFS(childID) == nil {
			t.Error("failed move must not lose folders")
		}
	})

	t.Run("delete", func(t *testing.T) {
		res := toolJSON(t, usr, "delete_folder", obj{"folderId": parentID})
		assertEqual(t, res["deleted"], true)
		assertEqual(t, res["folderId"], parentID)
		assertEqual(t, res["folderTree"].(obj)["children"], []interface{}{})

		stored := testutil.GetUser(t, ctx, usr.Email).FolderTree
		if stored.BFS(parentID) != nil || stored.BFS(childID) != nil {
			t.Error("folder and its children should be gone")
		}

		assertEqual(t, toolError(t, usr, "delete_folder", obj{"folderId": parentID}), "The given folder was not found.")
		assertEqual(t, toolError(t, usr, "delete_folder", obj{"folderId": "root"}), "folderId: This is not valid.")
	})
}

func TestMCPUserIsolation(t *testing.T) {
	ctx := context.Background()
	usr, _ := testutil.NewUser(t, ctx)
	other, _ := testutil.NewUser(t, ctx)
	theirs := testutil.NewLink(t, ctx, other)
	theirFolder := testutil.NewFolder(t, ctx, other, "root")
	mine := testutil.NewLink(t, ctx, usr)
	myFolder := testutil.NewFolder(t, ctx, usr, "root")
	toolJSON(t, other, "add_link_to_folder", obj{"linkId": theirs.ID, "folderId": theirFolder.ID})

	const notFound = "The requested resource was not found"
	for _, tcase := range []struct {
		Tool string
		Args obj
	}{
		{"get_link", obj{"linkId": theirs.ID}},
		{"update_link", obj{"linkId": theirs.ID, "title": "pwned"}},
		{"delete_link", obj{"linkId": theirs.ID}},
		{"summarize_link", obj{"linkId": theirs.ID}},
		{"add_link_to_folder", obj{"linkId": theirs.ID, "folderId": myFolder.ID}},
		{"remove_link_from_folder", obj{"linkId": theirs.ID}},
		{"create_highlight", obj{"linkId": theirs.ID, "exact": "x"}},
		{"update_highlight", obj{"linkId": theirs.ID, "highlightId": "x", "note": "x"}},
		{"delete_highlight", obj{"linkId": theirs.ID, "highlightId": "x"}},
	} {
		t.Run(tcase.Tool, func(t *testing.T) {
			assertEqual(t, toolError(t, usr, tcase.Tool, tcase.Args), notFound)
		})
	}

	t.Run("other user's folder", func(t *testing.T) {
		assertEqual(t, toolError(t, usr, "update_link", obj{"linkId": mine.ID, "folderId": theirFolder.ID}),
			"folderId: This folder does not exist.")
		assertEqual(t, toolError(t, usr, "add_link_to_folder", obj{"linkId": mine.ID, "folderId": theirFolder.ID}),
			"folderId: This folder does not exist.")
		assertEqual(t, linkIDs(toolJSON(t, usr, "get_links", obj{"folderId": theirFolder.ID})), []string{})
		assertEqual(t, toolError(t, usr, "delete_folder", obj{"folderId": theirFolder.ID}), "The given folder was not found.")
		assertEqual(t, toolError(t, usr, "update_folder", obj{"folderId": theirFolder.ID, "name": "x"}),
			"The given folder was not found.")
	})

	t.Run("get_links only returns own links", func(t *testing.T) {
		assertEqual(t, linkIDs(toolJSON(t, usr, "get_links", nil)), []string{mine.ID})
	})

	t.Run("other user's data is unchanged", func(t *testing.T) {
		l := toolLink(t, other, "get_link", obj{"linkId": theirs.ID, "corpusLimit": 0})
		assertEqual(t, l["title"], theirs.Title)
		assertEqual(t, l["highlights"], []interface{}{})
		assertEqual(t, l["summary"], "")
		assertEqual(t, l["folderId"], theirFolder.ID)
		// The failed move into their folder left the caller's link where it was.
		assertEqual(t, toolLink(t, usr, "get_link", obj{"linkId": mine.ID, "corpusLimit": 0})["folderId"], "")
		if testutil.GetUser(t, ctx, other.Email).FolderTree.BFS(theirFolder.ID) == nil {
			t.Error("other user's folder is gone")
		}
	})
}
