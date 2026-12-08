package integ_test

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"sort"
	"strings"
	"testing"

	"github.com/modelcontextprotocol/go-sdk/mcp"
	"github.com/steinfletcher/apitest"

	"github.com/linksort/linksort/model"
	"github.com/linksort/linksort/testutil"
)

const mcpAccept = "application/json, text/event-stream"

// bearerTransport adds the user's API token to every request, as an MCP
// client configured with an Authorization header would.
type bearerTransport struct {
	token string
}

func (b *bearerTransport) RoundTrip(r *http.Request) (*http.Response, error) {
	r = r.Clone(r.Context())
	r.Header.Set("Authorization", "Bearer "+b.token)

	return http.DefaultTransport.RoundTrip(r)
}

// mcpSession connects the official MCP Go SDK client to the real handler over
// Streamable HTTP, authenticated as u.
func mcpSession(t *testing.T, ctx context.Context, u *model.User) *mcp.ClientSession {
	t.Helper()

	srv := httptest.NewServer(testutil.Handler())
	t.Cleanup(srv.Close)

	client := mcp.NewClient(&mcp.Implementation{Name: "integ-test", Version: "0"}, nil)
	cs, err := client.Connect(ctx, &mcp.StreamableClientTransport{
		Endpoint:             srv.URL + "/api/mcp",
		HTTPClient:           &http.Client{Transport: &bearerTransport{token: u.Token}},
		DisableStandaloneSSE: true,
	}, nil)
	if err != nil {
		t.Fatalf("connect: %v", err)
	}
	t.Cleanup(func() { _ = cs.Close() })

	return cs
}

// callTool calls a tool and decodes its JSON text result into out (if
// non-nil). It returns the result so callers can inspect IsError.
func callTool(t *testing.T, ctx context.Context, cs *mcp.ClientSession, name string, args map[string]any, out any) *mcp.CallToolResult {
	t.Helper()

	res, err := cs.CallTool(ctx, &mcp.CallToolParams{Name: name, Arguments: args})
	if err != nil {
		t.Fatalf("%s: %v", name, err)
	}

	if out != nil && !res.IsError {
		if err := json.Unmarshal([]byte(toolText(t, res)), out); err != nil {
			t.Fatalf("%s: decoding result: %v", name, err)
		}
	}

	return res
}

func toolText(t *testing.T, res *mcp.CallToolResult) string {
	t.Helper()

	if len(res.Content) == 0 {
		t.Fatal("tool result has no content")
	}

	tc, ok := res.Content[0].(*mcp.TextContent)
	if !ok {
		t.Fatalf("tool result content is %T, want *mcp.TextContent", res.Content[0])
	}

	return tc.Text
}

func expectToolError(t *testing.T, res *mcp.CallToolResult, contains string) {
	t.Helper()

	if !res.IsError {
		t.Fatalf("expected a tool error containing %q, got success: %s", contains, toolText(t, res))
	}

	if got := toolText(t, res); !strings.Contains(got, contains) {
		t.Fatalf("expected tool error containing %q, got %q", contains, got)
	}
}

type linkResult struct {
	Link *model.Link `json:"link"`
}

type linksResult struct {
	Links []*model.Link `json:"links"`
}

type folderResult struct {
	Folder     *model.Folder `json:"folder"`
	FolderTree *model.Folder `json:"folderTree"`
}

func TestMCPAuth(t *testing.T) {
	ctx := context.Background()
	usr, _ := testutil.NewUser(t, ctx)
	initialize := `{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"t","version":"0"}}}`

	tests := []struct {
		Name               string
		GivenAuthorization string
		GivenSessionCookie string
		ExpectStatus       int
		ExpectAuthenticate string
	}{
		{
			Name:               "no credentials",
			ExpectStatus:       http.StatusUnauthorized,
			ExpectAuthenticate: `Bearer realm="linksort"`,
		},
		{
			Name:               "invalid token",
			GivenAuthorization: "Bearer not-a-real-token",
			ExpectStatus:       http.StatusUnauthorized,
			ExpectAuthenticate: `Bearer realm="linksort", error="invalid_token"`,
		},
		{
			Name:               "non-bearer scheme",
			GivenAuthorization: "Basic " + usr.Token,
			ExpectStatus:       http.StatusUnauthorized,
			ExpectAuthenticate: `Bearer realm="linksort"`,
		},
		{
			// Cookie sessions are for the web app (and require CSRF); the MCP
			// endpoint only accepts API tokens.
			Name:               "session cookie is not accepted",
			GivenSessionCookie: usr.SessionID,
			ExpectStatus:       http.StatusUnauthorized,
			ExpectAuthenticate: `Bearer realm="linksort"`,
		},
		{
			Name:               "valid token",
			GivenAuthorization: "Bearer " + usr.Token,
			ExpectStatus:       http.StatusOK,
		},
	}

	for _, tcase := range tests {
		t.Run(tcase.Name, func(t *testing.T) {
			req := apitest.New(tcase.Name).
				Handler(testutil.Handler()).
				Post("/api/mcp").
				Header("Content-Type", "application/json").
				Header("Accept", mcpAccept).
				Body(initialize)

			if tcase.GivenAuthorization != "" {
				req = req.Header("Authorization", tcase.GivenAuthorization)
			}

			if tcase.GivenSessionCookie != "" {
				req = req.Cookie("session_id", tcase.GivenSessionCookie)
			}

			res := req.Expect(t).Status(tcase.ExpectStatus)
			if tcase.ExpectAuthenticate != "" {
				res = res.Header("WWW-Authenticate", tcase.ExpectAuthenticate).
					Body(`{"message":"Unauthorized"}`)
			}
			res.End()
		})
	}
}

func TestMCPInitializeAndListTools(t *testing.T) {
	ctx := context.Background()
	usr, _ := testutil.NewUser(t, ctx)
	cs := mcpSession(t, ctx, usr)

	init := cs.InitializeResult()
	if init.ServerInfo.Name != "linksort" {
		t.Errorf("server name = %q, want linksort", init.ServerInfo.Name)
	}
	if init.Capabilities.Tools == nil {
		t.Error("server does not advertise the tools capability")
	}

	res, err := cs.ListTools(ctx, nil)
	if err != nil {
		t.Fatal(err)
	}

	got := make([]string, 0, len(res.Tools))
	byName := make(map[string]*mcp.Tool)
	for _, tool := range res.Tools {
		got = append(got, tool.Name)
		byName[tool.Name] = tool
	}
	sort.Strings(got)

	want := []string{
		"add_link_to_folder", "create_folder", "create_highlight", "create_link",
		"delete_folder", "delete_highlight", "delete_link", "get_link", "get_links",
		"get_user", "remove_link_from_folder", "summarize_link", "update_folder",
		"update_highlight", "update_link",
	}
	if strings.Join(got, ",") != strings.Join(want, ",") {
		t.Fatalf("tools = %v, want %v", got, want)
	}

	for _, name := range []string{"get_user", "get_links", "get_link"} {
		if a := byName[name].Annotations; a == nil || !a.ReadOnlyHint {
			t.Errorf("%s should be annotated readOnlyHint", name)
		}
	}

	for _, name := range want {
		a := byName[name].Annotations
		if a == nil {
			t.Errorf("%s has no annotations", name)
			continue
		}
		isDelete := strings.HasPrefix(name, "delete_")
		if a.ReadOnlyHint {
			continue
		}
		if a.DestructiveHint == nil || *a.DestructiveHint != isDelete {
			t.Errorf("%s destructiveHint = %v, want %v", name, a.DestructiveHint, isDelete)
		}
	}
}

func TestMCPLinkTools(t *testing.T) {
	ctx := context.Background()
	usr, _ := testutil.NewUser(t, ctx)
	cs := mcpSession(t, ctx, usr)

	t.Run("create_link", func(t *testing.T) {
		var out linkResult
		res := callTool(t, ctx, cs, "create_link", map[string]any{"url": "https://example.com/mcp"}, &out)
		if res.IsError {
			t.Fatalf("create_link failed: %s", toolText(t, res))
		}
		if out.Link.URL != "https://example.com/mcp" || out.Link.UserID != usr.ID {
			t.Fatalf("unexpected link: %+v", out.Link)
		}
		if res.StructuredContent == nil {
			t.Error("expected structuredContent alongside the text content")
		}
	})

	t.Run("create_link rejects a non-http url", func(t *testing.T) {
		res := callTool(t, ctx, cs, "create_link", map[string]any{"url": "ftp://example.com"}, nil)
		expectToolError(t, res, "url")
	})

	lnk := testutil.NewLink(t, ctx, usr)

	t.Run("update_link sets the note, favorite, and tags", func(t *testing.T) {
		var out linkResult
		res := callTool(t, ctx, cs, "update_link", map[string]any{
			"linkId":     lnk.ID,
			"annotation": "my note via MCP",
			"isFavorite": true,
			"userTags":   []string{"to-read"},
		}, &out)
		if res.IsError {
			t.Fatalf("update_link failed: %s", toolText(t, res))
		}
		if out.Link.Annotation != "my note via MCP" || !out.Link.IsFavorite || !out.Link.IsAnnotated {
			t.Fatalf("unexpected link: %+v", out.Link)
		}
		if len(out.Link.UserTags) != 1 || out.Link.UserTags[0] != "to-read" {
			t.Fatalf("userTags = %v", out.Link.UserTags)
		}
	})

	t.Run("update_link rejects an invalid tag", func(t *testing.T) {
		res := callTool(t, ctx, cs, "update_link", map[string]any{
			"linkId":   lnk.ID,
			"userTags": []string{"Not Valid"},
		}, nil)
		expectToolError(t, res, "userTags")
	})

	t.Run("get_links filters", func(t *testing.T) {
		var out linksResult
		callTool(t, ctx, cs, "get_links", map[string]any{"favorites": true, "annotated": true}, &out)
		if len(out.Links) != 1 || out.Links[0].ID != lnk.ID {
			t.Fatalf("expected only the annotated favorite, got %d links", len(out.Links))
		}

		callTool(t, ctx, cs, "get_links", map[string]any{"size": 1}, &out)
		if len(out.Links) != 1 {
			t.Fatalf("size=1 returned %d links", len(out.Links))
		}

		callTool(t, ctx, cs, "get_links", map[string]any{"search": "via MCP"}, &out)
		if len(out.Links) == 0 || out.Links[0].ID != lnk.ID {
			t.Fatalf("search did not find the note")
		}
	})

	t.Run("get_links rejects an oversized page", func(t *testing.T) {
		res := callTool(t, ctx, cs, "get_links", map[string]any{"size": 1000}, nil)
		expectToolError(t, res, "size")
	})

	var highlightID string

	t.Run("create_highlight", func(t *testing.T) {
		var out linkResult
		res := callTool(t, ctx, cs, "create_highlight", map[string]any{
			"linkId": lnk.ID,
			"exact":  "a quoted passage",
			"note":   "first thought",
		}, &out)
		if res.IsError {
			t.Fatalf("create_highlight failed: %s", toolText(t, res))
		}
		if len(out.Link.Highlights) != 1 || out.Link.Highlights[0].Note != "first thought" {
			t.Fatalf("highlights = %+v", out.Link.Highlights)
		}
		if out.Link.Corpus != "" {
			t.Error("highlight responses should omit the corpus")
		}
		highlightID = out.Link.Highlights[0].ID
	})

	t.Run("update_highlight", func(t *testing.T) {
		var out linkResult
		callTool(t, ctx, cs, "update_highlight", map[string]any{
			"linkId":      lnk.ID,
			"highlightId": highlightID,
			"note":        "second thought",
		}, &out)
		if out.Link.Highlights[0].Note != "second thought" {
			t.Fatalf("note = %q", out.Link.Highlights[0].Note)
		}
	})

	t.Run("get_link returns the full record", func(t *testing.T) {
		var out linkResult
		callTool(t, ctx, cs, "get_link", map[string]any{"linkId": lnk.ID}, &out)
		if out.Link.Corpus == "" || out.Link.Annotation != "my note via MCP" || len(out.Link.Highlights) != 1 {
			t.Fatalf("unexpected link: %+v", out.Link)
		}
	})

	t.Run("summarize_link", func(t *testing.T) {
		var out linkResult
		callTool(t, ctx, cs, "summarize_link", map[string]any{"linkId": lnk.ID}, &out)
		if out.Link.Summary != "summary" || !out.Link.IsSummarized {
			t.Fatalf("unexpected link: %+v", out.Link)
		}
	})

	t.Run("delete_highlight", func(t *testing.T) {
		var out linkResult
		callTool(t, ctx, cs, "delete_highlight", map[string]any{
			"linkId":      lnk.ID,
			"highlightId": highlightID,
		}, &out)
		if len(out.Link.Highlights) != 0 {
			t.Fatalf("highlights = %+v", out.Link.Highlights)
		}
	})

	t.Run("delete_link", func(t *testing.T) {
		res := callTool(t, ctx, cs, "delete_link", map[string]any{"linkId": lnk.ID}, nil)
		if res.IsError {
			t.Fatalf("delete_link failed: %s", toolText(t, res))
		}

		res = callTool(t, ctx, cs, "get_link", map[string]any{"linkId": lnk.ID}, nil)
		expectToolError(t, res, "not found")
	})

	t.Run("schema validation rejects a malformed id", func(t *testing.T) {
		res := callTool(t, ctx, cs, "get_link", map[string]any{"linkId": "nope"}, nil)
		expectToolError(t, res, "linkId")
	})
}

func TestMCPFolderTools(t *testing.T) {
	ctx := context.Background()
	usr, _ := testutil.NewUser(t, ctx)
	lnk := testutil.NewLink(t, ctx, usr)
	cs := mcpSession(t, ctx, usr)

	var parent folderResult
	callTool(t, ctx, cs, "create_folder", map[string]any{"name": "Research"}, &parent)
	if parent.Folder == nil || parent.Folder.Name != "Research" {
		t.Fatalf("create_folder returned %+v", parent)
	}

	var child folderResult
	callTool(t, ctx, cs, "create_folder", map[string]any{"name": "Papers", "parentId": parent.Folder.ID}, &child)
	if child.Folder == nil || len(child.FolderTree.Children) != 1 || len(child.FolderTree.Children[0].Children) != 1 {
		t.Fatalf("nested create_folder returned %+v", child)
	}

	var linkOut linkResult
	callTool(t, ctx, cs, "add_link_to_folder", map[string]any{"linkId": lnk.ID, "folderId": child.Folder.ID}, &linkOut)
	if linkOut.Link.FolderID != child.Folder.ID {
		t.Fatalf("folderId = %q", linkOut.Link.FolderID)
	}

	var links linksResult
	callTool(t, ctx, cs, "get_links", map[string]any{"folderId": child.Folder.ID}, &links)
	if len(links.Links) != 1 {
		t.Fatalf("folder filter returned %d links", len(links.Links))
	}

	callTool(t, ctx, cs, "remove_link_from_folder", map[string]any{"linkId": lnk.ID}, &linkOut)
	if linkOut.Link.FolderID != "root" {
		t.Fatalf("folderId = %q", linkOut.Link.FolderID)
	}

	var moved folderResult
	callTool(t, ctx, cs, "update_folder", map[string]any{
		"folderId": child.Folder.ID,
		"name":     "Papers (read)",
		"parentId": "root",
	}, &moved)
	if moved.Folder.Name != "Papers (read)" || len(moved.FolderTree.Children) != 2 {
		t.Fatalf("update_folder returned %+v", moved)
	}

	var user struct {
		User map[string]any `json:"user"`
	}
	callTool(t, ctx, cs, "get_user", map[string]any{}, &user)
	if user.User["email"] != usr.Email {
		t.Fatalf("get_user email = %v", user.User["email"])
	}
	if _, ok := user.User["token"]; ok {
		t.Fatal("get_user must not echo the API token")
	}

	var deleted folderResult
	callTool(t, ctx, cs, "delete_folder", map[string]any{"folderId": parent.Folder.ID}, &deleted)
	if len(deleted.FolderTree.Children) != 1 {
		t.Fatalf("delete_folder left %d top-level folders", len(deleted.FolderTree.Children))
	}

	res := callTool(t, ctx, cs, "delete_folder", map[string]any{"folderId": parent.Folder.ID}, nil)
	expectToolError(t, res, "The given folder was not found.")
}

func TestMCPUserIsolation(t *testing.T) {
	ctx := context.Background()
	owner, _ := testutil.NewUser(t, ctx)
	other, _ := testutil.NewUser(t, ctx)
	lnk := testutil.NewLink(t, ctx, owner)
	cs := mcpSession(t, ctx, other)

	for _, tcase := range []struct {
		tool string
		args map[string]any
	}{
		{"get_link", map[string]any{"linkId": lnk.ID}},
		{"update_link", map[string]any{"linkId": lnk.ID, "annotation": "pwned"}},
		{"create_highlight", map[string]any{"linkId": lnk.ID, "exact": "pwned"}},
		{"delete_link", map[string]any{"linkId": lnk.ID}},
	} {
		t.Run(tcase.tool, func(t *testing.T) {
			res := callTool(t, ctx, cs, tcase.tool, tcase.args, nil)
			if !res.IsError {
				t.Fatalf("%s on another user's link succeeded: %s", tcase.tool, toolText(t, res))
			}
		})
	}

	var links linksResult
	callTool(t, ctx, cs, "get_links", map[string]any{}, &links)
	if len(links.Links) != 0 {
		t.Fatalf("other user sees %d links", len(links.Links))
	}

	// The owner's link is untouched.
	ownerCS := mcpSession(t, ctx, owner)
	var out linkResult
	callTool(t, ctx, ownerCS, "get_link", map[string]any{"linkId": lnk.ID}, &out)
	if out.Link.Annotation != "" || len(out.Link.Highlights) != 0 {
		t.Fatalf("owner's link was modified: %+v", out.Link)
	}
}
