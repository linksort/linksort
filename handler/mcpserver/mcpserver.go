// Package mcpserver exposes Linksort's public API as a Model Context Protocol
// (MCP) server over the Streamable HTTP transport.
//
// The server is stateless: every HTTP POST is authenticated with the user's
// API bearer token (the same one used by the public REST API and the iOS
// app), and a fresh mcp.Server bound to that user is built for the request.
// Tool handlers call the controllers directly rather than looping back
// through HTTP.
package mcpserver

import (
	"context"
	"net/http"

	"github.com/modelcontextprotocol/go-sdk/mcp"

	"github.com/linksort/linksort/handler/folder"
	"github.com/linksort/linksort/handler/link"
	"github.com/linksort/linksort/handler/middleware"
	"github.com/linksort/linksort/model"
)

const (
	serverName    = "linksort"
	serverTitle   = "Linksort"
	serverVersion = "1.0.0"
	authRealm     = "linksort"
)

const instructions = `Linksort is a bookmarking app. These tools operate on the authenticated user's saved links, their notes and highlights, and their folders.

- Call get_user first to see the user's folder tree (folder IDs are UUIDs; the top level is "root"), their auto-generated tag tree, and their own tags.
- get_links returns lightweight link records (no article text); use get_link for the full record including the extracted article text ("corpus").
- A link's free-form note is its "annotation". Highlights are quoted passages of the article ("exact") with an optional "note".
- Link IDs are 24-character hex strings.`

// Config holds the dependencies of the MCP endpoint.
type Config struct {
	AuthController interface {
		WithToken(context.Context, string) (*model.User, error)
	}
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
}

// Handler returns the http.Handler serving the MCP endpoint. Requests without
// a valid bearer token are rejected with 401 and a WWW-Authenticate header
// before they reach the MCP transport.
func Handler(c *Config) http.Handler {
	cache := mcp.NewSchemaCache()

	streamable := mcp.NewStreamableHTTPHandler(func(r *http.Request) *mcp.Server {
		u := middleware.UserFromContext(r.Context())
		if u == nil || u.Email == "" {
			// Unreachable behind WithBearerToken; returning nil makes the SDK
			// answer 400 rather than serving an anonymous user.
			return nil
		}

		return NewServer(c, u, cache)
	}, &mcp.StreamableHTTPOptions{
		Stateless:    true,
		JSONResponse: true,
	})

	return middleware.WithBearerToken(c.AuthController, authRealm)(streamable)
}

// NewServer builds an MCP server whose tools act on behalf of u.
func NewServer(c *Config, u *model.User, cache *mcp.SchemaCache) *mcp.Server {
	s := mcp.NewServer(&mcp.Implementation{
		Name:    serverName,
		Title:   serverTitle,
		Version: serverVersion,
	}, &mcp.ServerOptions{
		Instructions: instructions,
		SchemaCache:  cache,
	})

	t := &tools{Config: c, user: u}
	t.register(s)

	return s
}
