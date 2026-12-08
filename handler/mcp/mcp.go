// Package mcp exposes the Linksort API as a Model Context Protocol (MCP)
// server so that AI agents and MCP clients can work with a user's links and
// folders.
//
// The server speaks the Streamable HTTP transport on a single endpoint,
// POST /api/mcp, and authenticates with the same API bearer token as the REST
// API. It is stateless: every request is answered with a single JSON object,
// there are no sessions, and no SSE streams are opened.
//
// The protocol itself (JSON-RPC, version negotiation, header validation) is
// handled by the official Go SDK. This package supplies the HTTP wiring in
// this file and the tools in tools.go.
package mcp

import (
	"bytes"
	"context"
	"encoding/json"
	"net/http"
	"net/url"
	"strings"

	"github.com/gorilla/mux"
	sdk "github.com/modelcontextprotocol/go-sdk/mcp"

	"github.com/linksort/linksort/errors"
	"github.com/linksort/linksort/handler/folder"
	"github.com/linksort/linksort/handler/link"
	"github.com/linksort/linksort/handler/middleware"
	"github.com/linksort/linksort/log"
	"github.com/linksort/linksort/model"
	"github.com/linksort/linksort/payload"
)

const (
	// Path is where the MCP endpoint is mounted.
	Path = "/api/mcp"

	_serverName    = "linksort"
	_serverTitle   = "Linksort"
	_serverVersion = "1.0.0"

	// Requests are small: the largest legitimate one is an update_link call
	// with a long note.
	_maxBodyBytes = 4 << 20

	// How long clients may cache the tool list and the server's description
	// of itself. Both are the same for every user and only change when a new
	// version of the server is deployed.
	_cacheTTLMs = 5 * 60 * 1000

	_instructions = "Linksort is the user's personal library of saved links: bookmarks and articles, " +
		"organized with folders and tags and annotated with notes and highlights. " +
		"Call get_user to see the folder tree and the tags in use, get_links to search and filter the " +
		"library, and get_link to read one link in full, including the article text, the user's note " +
		"('annotation') and their highlights. Link IDs are 24-character hex strings; folder and highlight " +
		"IDs are UUIDs. To file a link in a folder, call update_link with 'folderId' (use \"root\" to take " +
		"it out of its folder)."
)

// AllowedHeaders lists the request headers that MCP clients send. It is used
// to answer CORS preflight requests.
var AllowedHeaders = []string{
	"Accept",
	"Authorization",
	"Content-Type",
	"Last-Event-ID",
	"MCP-Protocol-Version",
	"Mcp-Method",
	"Mcp-Name",
	"Mcp-Session-Id",
}

type Config struct {
	LinkController interface {
		CreateLink(context.Context, *model.User, *link.CreateLinkRequest) (*model.Link, *model.User, error)
		GetLink(context.Context, *model.User, string) (*model.Link, error)
		GetLinks(context.Context, *model.User, *link.GetLinksRequest) ([]*model.Link, error)
		UpdateLink(context.Context, *model.User, *link.UpdateLinkRequest) (*model.Link, *model.User, error)
		DeleteLink(context.Context, *model.User, string) (*model.User, error)
		SummarizeLink(context.Context, *model.User, string) (*model.Link, error)
		CreateHighlight(context.Context, *model.User, *link.CreateHighlightRequest) (*model.Link, error)
		UpdateHighlight(context.Context, *model.User, *link.UpdateHighlightRequest) (*model.Link, error)
		DeleteHighlight(context.Context, *model.User, string, string) (*model.Link, error)
	}
	FolderController interface {
		CreateFolder(context.Context, *model.User, *folder.CreateFolderRequest) (*model.User, error)
		UpdateFolder(context.Context, *model.User, *folder.UpdateFolderRequest) (*model.User, error)
		DeleteFolder(context.Context, *model.User, string) (*model.User, error)
	}
	AuthController interface {
		WithToken(context.Context, string) (*model.User, error)
	}
}

type config struct {
	*Config
}

func Handler(c *Config) *mux.Router {
	cc := &config{Config: c}

	server := sdk.NewServer(
		&sdk.Implementation{Name: _serverName, Title: _serverTitle, Version: _serverVersion},
		&sdk.ServerOptions{
			Instructions: _instructions,
			// Tools only, and the list never changes while the server runs.
			// Left unset, the SDK also advertises logging and list changes.
			Capabilities: &sdk.ServerCapabilities{Tools: &sdk.ToolCapabilities{}},
			SetCacheable: func(_ context.Context, _ sdk.Request, c *sdk.Cacheable) {
				c.TTLMs = _cacheTTLMs
				c.CacheScope = "public"
			},
		})

	for _, t := range newTools() {
		server.AddTool(t.Tool, cc.handle(t))
	}

	// Stateless with JSON responses: there is no session to resume and no
	// stream to hold open, so any instance can answer any request. The SDK
	// answers GET and DELETE with 405 in this mode.
	//
	// The SDK's DNS rebinding protection is left on: a request that arrives
	// over a loopback address with a Host header that is not a loopback name
	// gets a 403. If the server ever sits behind a reverse proxy or a tunnel
	// on the same machine that does not rewrite Host, set
	// DisableLocalhostProtection; the endpoint takes no cookies, so the
	// bearer token is what keeps a hostile page out either way.
	h := sdk.NewStreamableHTTPHandler(
		func(*http.Request) *sdk.Server { return server },
		&sdk.StreamableHTTPOptions{
			Stateless:           true,
			JSONResponse:        true,
			MaxRequestBodyBytes: _maxBodyBytes,
			// As in the REST API, stop working when the client goes away.
			PropagateRequestCancellation: true,
		})

	r := mux.NewRouter()

	r.Use(withAllowedOrigin)
	r.Use(middleware.WithBearerToken(c.AuthController))

	r.Handle(Path, h)

	return r
}

// handle adapts a tool to the SDK. Failures are reported inside a successful
// result with isError set, rather than as protocol errors, so that the model
// sees them and gets a chance to correct itself.
func (s *config) handle(t *tool) sdk.ToolHandler {
	return func(ctx context.Context, req *sdk.CallToolRequest) (res *sdk.CallToolResult, _ error) {
		op := errors.Opf("mcp.callTool(%q)", t.Name)

		log.UpdateContext(ctx, "MCPTool", t.Name)

		// The SDK runs handlers outside of the HTTP handler's goroutine,
		// where the panic handling middleware cannot reach.
		defer func() {
			if rec := recover(); rec != nil {
				res = toolErrorResult(ctx, errors.E(op, errors.Strf("panic: %v", rec)))
			}
		}()

		u := middleware.UserFromContext(ctx)
		if u == nil {
			return toolErrorResult(ctx, errors.E(op, errors.Str("no user in context"))), nil
		}

		out, err := t.call(ctx, s, u, req.Params.Arguments)
		if err != nil {
			return toolErrorResult(ctx, errors.E(op, err)), nil
		}

		text, err := marshal(out)
		if err != nil {
			return toolErrorResult(ctx, errors.E(op, err)), nil
		}

		return &sdk.CallToolResult{Content: []sdk.Content{&sdk.TextContent{Text: string(text)}}}, nil
	}
}

// toolErrorResult turns an error into a tool result. As in the REST API,
// client errors carry their user-facing messages while server errors are
// logged, alarmed on, and replaced with a generic message.
func toolErrorResult(ctx context.Context, err error) *sdk.CallToolResult {
	text := "Something has gone wrong on the Linksort server. Please try again later."

	// nolint
	if cr, ok := err.(payload.ClientReporter); ok && cr.Status() < http.StatusInternalServerError {
		log.FromContext(ctx).Print(cr.Error())

		text = describeMessages(cr.Message())
	} else {
		log.AlarmWithContext(ctx, err)
	}

	return &sdk.CallToolResult{Content: []sdk.Content{&sdk.TextContent{Text: text}}, IsError: true}
}

// marshal encodes v as JSON without escaping HTML characters, which keeps
// URLs and article text readable for the models on the other end.
func marshal(v interface{}) ([]byte, error) {
	buf := new(bytes.Buffer)

	enc := json.NewEncoder(buf)
	enc.SetEscapeHTML(false)

	if err := enc.Encode(v); err != nil {
		return nil, err
	}

	return bytes.TrimRight(buf.Bytes(), "\n"), nil
}

// withAllowedOrigin rejects browser requests from origins that are not
// allowed to talk to the MCP endpoint, as the transport spec requires.
// Requests without an Origin header, which is to say requests from anything
// other than a browser, are let through.
//
// This is defense in depth. The same-origin test compares against the Host
// header, which a DNS rebinding attack controls, so what actually keeps a
// hostile page out is that the endpoint takes no cookies: the page would
// need the user's API token.
func withAllowedOrigin(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if origin := r.Header.Get("Origin"); origin != "" && !isSameOrigin(origin, r.Host) && !IsAllowedOrigin(origin) {
			payload.Write(w, r, map[string]string{"message": "Origin not allowed"}, http.StatusForbidden)

			return
		}

		next.ServeHTTP(w, r)
	})
}

// IsAllowedOrigin reports whether cross-origin browser requests from the
// given origin may use the MCP endpoint. Browser extensions are allowed, as
// they are for the rest of the API, and so are pages served from the user's
// own machine, which is where local MCP developer tools run.
func IsAllowedOrigin(origin string) bool {
	if strings.HasPrefix(origin, "moz-extension://") ||
		strings.HasPrefix(origin, "chrome-extension://") ||
		strings.HasPrefix(origin, "safari-web-extension://") {
		return true
	}

	u, err := url.Parse(origin)
	if err != nil || (u.Scheme != "http" && u.Scheme != "https") {
		return false
	}

	switch u.Hostname() {
	case "localhost", "127.0.0.1", "::1":
		return true
	default:
		return false
	}
}

func isSameOrigin(origin, host string) bool {
	u, err := url.Parse(origin)
	if err != nil || (u.Scheme != "http" && u.Scheme != "https") {
		return false
	}

	return host != "" && strings.EqualFold(u.Host, host)
}

func isJSONNull(raw json.RawMessage) bool {
	trimmed := bytes.TrimSpace(raw)

	return len(trimmed) == 0 || string(trimmed) == "null"
}
