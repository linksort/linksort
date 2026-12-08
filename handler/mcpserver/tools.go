package mcpserver

import (
	"context"
	"fmt"
	"html"
	"net/http"
	"sort"
	"strings"
	"time"

	"github.com/google/jsonschema-go/jsonschema"
	"github.com/modelcontextprotocol/go-sdk/mcp"

	"github.com/linksort/linksort/errors"
	"github.com/linksort/linksort/handler/folder"
	"github.com/linksort/linksort/handler/link"
	"github.com/linksort/linksort/log"
	"github.com/linksort/linksort/model"
	"github.com/linksort/linksort/payload"
)

const (
	linkIDPattern   = "^[0-9a-f]{24}$"
	folderIDPattern = "^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$"
	// Folder IDs in update_link/update_folder may also be "root" (top level).
	folderIDOrRootPattern = "^(root|[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})$"
	highlightIDPattern    = "^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$"

	getLinksDefaultSize = 18
	getLinksMaxSize     = 100

	// Same cap the in-app assistant applies to get_link.
	corpusMaxChars = 75000
)

type tools struct {
	*Config
	user *model.User
}

func boolPtr(b bool) *bool { return &b }

func (t *tools) register(s *mcp.Server) {
	readOnly := &mcp.ToolAnnotations{ReadOnlyHint: true, IdempotentHint: true, OpenWorldHint: boolPtr(false)}

	mcp.AddTool(s, &mcp.Tool{
		Name:        "get_user",
		Title:       "Get user",
		Description: "Returns the authenticated user's profile, folder tree (folder IDs and names; the top level is 'root'), auto-generated tag tree, and the user's own tags with link counts. Call this to discover folder IDs and tags before filtering or organizing links.",
		InputSchema: getUserSchema,
		Annotations: readOnly,
	}, t.getUser)

	mcp.AddTool(s, &mcp.Tool{
		Name:        "get_links",
		Title:       "List links",
		Description: "Queries and filters the user's saved links. Supports full-text search (over titles, notes, highlights, descriptions, and article text), sorting, filtering by favorites/notes & highlights/folder/tag/user tag, and pagination. Returns basic link information (including the user's note as 'annotation' and highlights with their 'exact' text and 'note') but not the article text - use get_link for full details.",
		InputSchema: getLinksSchema,
		Annotations: readOnly,
	}, t.getLinks)

	mcp.AddTool(s, &mcp.Tool{
		Name:        "get_link",
		Title:       "Get link",
		Description: "Retrieves all information about a link: the extracted article text ('corpus', truncated to 75,000 characters), the user's own note ('annotation'), their highlights ('highlights': each with the highlighted 'exact' text and an optional 'note'), tags, folder, and, when available, an AI-generated summary.",
		InputSchema: linkIDSchema,
		Annotations: readOnly,
	}, t.getLink)

	mcp.AddTool(s, &mcp.Tool{
		Name:        "create_link",
		Title:       "Save link",
		Description: "Saves a new link for the user. Only 'url' is required; Linksort fetches the page to fill in the title, description, image, and tags. Returns the new link.",
		InputSchema: createLinkSchema,
		Annotations: &mcp.ToolAnnotations{DestructiveHint: boolPtr(false), OpenWorldHint: boolPtr(true)},
	}, t.createLink)

	mcp.AddTool(s, &mcp.Tool{
		Name:        "update_link",
		Title:       "Update link",
		Description: "Updates fields of a link. Only the fields given are changed. Use 'annotation' to set the user's free-form note on the link (an empty string clears it), 'isFavorite' to favorite/unfavorite, 'folderId' to move the link to a folder ('root' removes it from any folder), and 'userTags' to replace the link's user tags. Returns the updated link.",
		InputSchema: updateLinkSchema,
		Annotations: &mcp.ToolAnnotations{DestructiveHint: boolPtr(false), IdempotentHint: true, OpenWorldHint: boolPtr(false)},
	}, t.updateLink)

	mcp.AddTool(s, &mcp.Tool{
		Name:        "delete_link",
		Title:       "Delete link",
		Description: "Permanently deletes a link, including its note and highlights. This cannot be undone.",
		InputSchema: linkIDSchema,
		Annotations: &mcp.ToolAnnotations{DestructiveHint: boolPtr(true), IdempotentHint: true, OpenWorldHint: boolPtr(false)},
	}, t.deleteLink)

	mcp.AddTool(s, &mcp.Tool{
		Name:        "summarize_link",
		Title:       "Summarize link",
		Description: "Generates an AI summary for a link and stores it on the link. Only works on article links that have content. If the link is already summarized, returns the existing summary.",
		InputSchema: linkIDSchema,
		Annotations: &mcp.ToolAnnotations{DestructiveHint: boolPtr(false), IdempotentHint: true, OpenWorldHint: boolPtr(false)},
	}, t.summarizeLink)

	mcp.AddTool(s, &mcp.Tool{
		Name:        "add_link_to_folder",
		Title:       "Add link to folder",
		Description: "Moves a link into a folder. A link is in at most one folder at a time.",
		InputSchema: addLinkToFolderSchema,
		Annotations: &mcp.ToolAnnotations{DestructiveHint: boolPtr(false), IdempotentHint: true, OpenWorldHint: boolPtr(false)},
	}, t.addLinkToFolder)

	mcp.AddTool(s, &mcp.Tool{
		Name:        "remove_link_from_folder",
		Title:       "Remove link from folder",
		Description: "Removes a link from its current folder (the link itself is kept).",
		InputSchema: linkIDSchema,
		Annotations: &mcp.ToolAnnotations{DestructiveHint: boolPtr(false), IdempotentHint: true, OpenWorldHint: boolPtr(false)},
	}, t.removeLinkFromFolder)

	mcp.AddTool(s, &mcp.Tool{
		Name:        "create_highlight",
		Title:       "Add highlight",
		Description: "Adds a highlight to a link: a quoted passage of the link's article text ('exact') with an optional note. 'prefix' and 'suffix' (up to 64 characters of text immediately before and after the passage) help the reader view anchor it when the passage occurs more than once. Returns the updated link.",
		InputSchema: createHighlightSchema,
		Annotations: &mcp.ToolAnnotations{DestructiveHint: boolPtr(false), OpenWorldHint: boolPtr(false)},
	}, t.createHighlight)

	mcp.AddTool(s, &mcp.Tool{
		Name:        "update_highlight",
		Title:       "Update highlight note",
		Description: "Sets the note on an existing highlight (an empty string clears it). Returns the updated link.",
		InputSchema: updateHighlightSchema,
		Annotations: &mcp.ToolAnnotations{DestructiveHint: boolPtr(false), IdempotentHint: true, OpenWorldHint: boolPtr(false)},
	}, t.updateHighlight)

	mcp.AddTool(s, &mcp.Tool{
		Name:        "delete_highlight",
		Title:       "Delete highlight",
		Description: "Permanently deletes a highlight and its note from a link. This cannot be undone. Returns the updated link.",
		InputSchema: highlightRefSchema,
		Annotations: &mcp.ToolAnnotations{DestructiveHint: boolPtr(true), IdempotentHint: true, OpenWorldHint: boolPtr(false)},
	}, t.deleteHighlight)

	mcp.AddTool(s, &mcp.Tool{
		Name:        "create_folder",
		Title:       "Create folder",
		Description: "Creates a new folder, optionally nested inside another folder. Returns the new folder and the updated folder tree.",
		InputSchema: createFolderSchema,
		Annotations: &mcp.ToolAnnotations{DestructiveHint: boolPtr(false), OpenWorldHint: boolPtr(false)},
	}, t.createFolder)

	mcp.AddTool(s, &mcp.Tool{
		Name:        "update_folder",
		Title:       "Rename or move folder",
		Description: "Renames a folder and, if 'parentId' is given, moves it under that folder ('root' moves it to the top level). Returns the updated folder tree.",
		InputSchema: updateFolderSchema,
		Annotations: &mcp.ToolAnnotations{DestructiveHint: boolPtr(false), IdempotentHint: true, OpenWorldHint: boolPtr(false)},
	}, t.updateFolder)

	mcp.AddTool(s, &mcp.Tool{
		Name:        "delete_folder",
		Title:       "Delete folder",
		Description: "Permanently deletes a folder and its subfolders. This cannot be undone. Returns the updated folder tree.",
		InputSchema: folderIDSchema,
		Annotations: &mcp.ToolAnnotations{DestructiveHint: boolPtr(true), IdempotentHint: true, OpenWorldHint: boolPtr(false)},
	}, t.deleteFolder)
}

// ---------------------------------------------------------------------------
// Inputs and schemas
//
// Schemas are inferred from the input structs once at package init and then
// tightened (patterns, enums, bounds). Because the *jsonschema.Schema
// pointers are stable, the SDK's SchemaCache resolves each one only once even
// though a new mcp.Server is built per request.
// ---------------------------------------------------------------------------

type getUserInput struct{}

type getLinksInput struct {
	Search    string `json:"search,omitempty" jsonschema:"Full-text search across titles, notes, highlights, descriptions, sites, and article text. Results are ordered by relevance when set."`
	Sort      string `json:"sort,omitempty" jsonschema:"Sort by creation date: 'newest' (default) or 'oldest'. Ignored when 'search' is set."`
	Favorites bool   `json:"favorites,omitempty" jsonschema:"Only return favorited links."`
	Annotated bool   `json:"annotated,omitempty" jsonschema:"Only return links the user has written on: links with a note or at least one highlight."`
	FolderID  string `json:"folderId,omitempty" jsonschema:"Only return links in this folder (see get_user for folder IDs)."`
	TagPath   string `json:"tagPath,omitempty" jsonschema:"Only return links with this auto-generated tag path, e.g. '/Science/Computer Science'."`
	UserTag   string `json:"userTag,omitempty" jsonschema:"Only return links with this user tag."`
	Page      int    `json:"page,omitempty" jsonschema:"Page number, 0-based."`
	Size      int    `json:"size,omitempty" jsonschema:"Page size (default 18, max 100)."`
}

type linkIDInput struct {
	LinkID string `json:"linkId" jsonschema:"The link's ID."`
}

type createLinkInput struct {
	URL         string `json:"url" jsonschema:"The URL to save. Must start with http:// or https://."`
	Title       string `json:"title,omitempty" jsonschema:"Optional title. Defaults to the page's title."`
	Description string `json:"description,omitempty" jsonschema:"Optional description. Defaults to the page's description."`
}

type updateLinkInput struct {
	LinkID      string    `json:"linkId" jsonschema:"The link's ID."`
	Title       *string   `json:"title,omitempty" jsonschema:"New title."`
	URL         *string   `json:"url,omitempty" jsonschema:"New URL."`
	Description *string   `json:"description,omitempty" jsonschema:"New description."`
	IsFavorite  *bool     `json:"isFavorite,omitempty" jsonschema:"Favorite (true) or unfavorite (false) the link."`
	FolderID    *string   `json:"folderId,omitempty" jsonschema:"Move the link to this folder. 'root' removes it from any folder."`
	Annotation  *string   `json:"annotation,omitempty" jsonschema:"The user's free-form note on the link. Replaces the existing note; an empty string clears it."`
	UserTags    *[]string `json:"userTags,omitempty" jsonschema:"Replaces the link's user tags. Tags are lowercase letters and digits separated by single dashes, e.g. 'to-read'."`
}

type addLinkToFolderInput struct {
	LinkID   string `json:"linkId" jsonschema:"The link's ID."`
	FolderID string `json:"folderId" jsonschema:"The destination folder's ID (see get_user)."`
}

type createHighlightInput struct {
	LinkID string `json:"linkId" jsonschema:"The link's ID."`
	Exact  string `json:"exact" jsonschema:"The highlighted passage, quoted exactly from the link's article text."`
	Prefix string `json:"prefix,omitempty" jsonschema:"Up to 64 characters of text immediately before the passage."`
	Suffix string `json:"suffix,omitempty" jsonschema:"Up to 64 characters of text immediately after the passage."`
	Note   string `json:"note,omitempty" jsonschema:"Optional note about the passage."`
}

type highlightRefInput struct {
	LinkID      string `json:"linkId" jsonschema:"The link's ID."`
	HighlightID string `json:"highlightId" jsonschema:"The highlight's ID."`
}

type updateHighlightInput struct {
	LinkID      string `json:"linkId" jsonschema:"The link's ID."`
	HighlightID string `json:"highlightId" jsonschema:"The highlight's ID."`
	Note        string `json:"note" jsonschema:"The highlight's new note. An empty string clears it."`
}

type createFolderInput struct {
	Name     string `json:"name" jsonschema:"The folder's name."`
	ParentID string `json:"parentId,omitempty" jsonschema:"Optional ID of the folder to nest the new folder in. Defaults to the top level."`
}

type updateFolderInput struct {
	FolderID string `json:"folderId" jsonschema:"The folder's ID."`
	Name     string `json:"name" jsonschema:"The folder's new name. Pass the current name to only move it."`
	ParentID string `json:"parentId,omitempty" jsonschema:"Optional ID of the folder to move this folder under. 'root' moves it to the top level."`
}

type folderIDInput struct {
	FolderID string `json:"folderId" jsonschema:"The folder's ID."`
}

var (
	getUserSchema  = inputSchema[getUserInput](nil)
	getLinksSchema = inputSchema[getLinksInput](func(p props) {
		p["sort"].Enum = []any{"newest", "oldest"}
		p["page"].Minimum = jsonschema.Ptr(0.0)
		p["size"].Minimum = jsonschema.Ptr(1.0)
		p["size"].Maximum = jsonschema.Ptr(float64(getLinksMaxSize))
		p["folderId"].Pattern = folderIDPattern
	})
	linkIDSchema = inputSchema[linkIDInput](func(p props) {
		p["linkId"].Pattern = linkIDPattern
	})
	createLinkSchema = inputSchema[createLinkInput](func(p props) {
		p["url"].Format = "uri"
		p["url"].MaxLength = jsonschema.Ptr(2048)
		p["title"].MaxLength = jsonschema.Ptr(512)
		p["description"].MaxLength = jsonschema.Ptr(2048)
	})
	updateLinkSchema = inputSchema[updateLinkInput](func(p props) {
		p["linkId"].Pattern = linkIDPattern
		p["title"].MaxLength = jsonschema.Ptr(512)
		p["url"].Format = "uri"
		p["url"].MaxLength = jsonschema.Ptr(2048)
		p["description"].MaxLength = jsonschema.Ptr(2048)
		p["folderId"].Pattern = folderIDOrRootPattern
		p["userTags"].Items.Pattern = "^[a-z0-9]+(-[a-z0-9]+)*$"
		p["userTags"].Items.MaxLength = jsonschema.Ptr(64)
	})
	addLinkToFolderSchema = inputSchema[addLinkToFolderInput](func(p props) {
		p["linkId"].Pattern = linkIDPattern
		p["folderId"].Pattern = folderIDPattern
	})
	createHighlightSchema = inputSchema[createHighlightInput](func(p props) {
		p["linkId"].Pattern = linkIDPattern
		p["exact"].MinLength = jsonschema.Ptr(1)
		p["exact"].MaxLength = jsonschema.Ptr(model.HighlightMaxExactLen)
		p["prefix"].MaxLength = jsonschema.Ptr(model.HighlightMaxAffixLen)
		p["suffix"].MaxLength = jsonschema.Ptr(model.HighlightMaxAffixLen)
		p["note"].MaxLength = jsonschema.Ptr(model.HighlightMaxNoteLen)
	})
	highlightRefSchema = inputSchema[highlightRefInput](func(p props) {
		p["linkId"].Pattern = linkIDPattern
		p["highlightId"].Pattern = highlightIDPattern
	})
	updateHighlightSchema = inputSchema[updateHighlightInput](func(p props) {
		p["linkId"].Pattern = linkIDPattern
		p["highlightId"].Pattern = highlightIDPattern
		p["note"].MaxLength = jsonschema.Ptr(model.HighlightMaxNoteLen)
	})
	createFolderSchema = inputSchema[createFolderInput](func(p props) {
		p["name"].MinLength = jsonschema.Ptr(1)
		p["name"].MaxLength = jsonschema.Ptr(128)
		p["parentId"].Pattern = folderIDPattern
	})
	updateFolderSchema = inputSchema[updateFolderInput](func(p props) {
		p["folderId"].Pattern = folderIDPattern
		p["name"].MinLength = jsonschema.Ptr(1)
		p["name"].MaxLength = jsonschema.Ptr(128)
		p["parentId"].Pattern = folderIDOrRootPattern
	})
	folderIDSchema = inputSchema[folderIDInput](func(p props) {
		p["folderId"].Pattern = folderIDPattern
	})
)

type props = map[string]*jsonschema.Schema

// inputSchema infers the JSON schema for T and applies customize to its
// properties. Optional pointer fields are inferred as nullable ("null" |
// type); that is dropped so clients see plain types, since omitting a field
// is how "leave unchanged" is expressed.
func inputSchema[T any](customize func(props)) *jsonschema.Schema {
	s, err := jsonschema.For[T](nil)
	if err != nil {
		panic(fmt.Sprintf("mcpserver: inferring schema for %T: %v", *new(T), err))
	}

	if s.Properties == nil {
		s.Properties = props{}
	}

	for _, p := range s.Properties {
		dropNull(p)
	}

	if customize != nil {
		customize(s.Properties)
	}

	return s
}

func dropNull(s *jsonschema.Schema) {
	if s == nil || len(s.Types) == 0 {
		return
	}

	var kept []string
	for _, t := range s.Types {
		if t != "null" {
			kept = append(kept, t)
		}
	}

	if len(kept) == 1 {
		s.Type, s.Types = kept[0], nil
	} else {
		s.Types = kept
	}

	dropNull(s.Items)
}

// ---------------------------------------------------------------------------
// Outputs
// ---------------------------------------------------------------------------

// userView is model.User without the API token: the token is the credential
// the MCP client is already using and should not be echoed into model
// context.
type userView struct {
	ID         string         `json:"id"`
	Email      string         `json:"email"`
	FirstName  string         `json:"firstName"`
	LastName   string         `json:"lastName"`
	CreatedAt  time.Time      `json:"createdAt"`
	FolderTree *model.Folder  `json:"folderTree"`
	TagTree    *model.TagNode `json:"tagTree"`
	UserTags   model.UserTags `json:"userTags"`
}

func newUserView(u *model.User) *userView {
	return &userView{
		ID:         u.ID,
		Email:      u.Email,
		FirstName:  u.FirstName,
		LastName:   u.LastName,
		CreatedAt:  u.CreatedAt,
		FolderTree: u.FolderTree,
		TagTree:    u.TagTree,
		UserTags:   u.UserTags,
	}
}

type userOutput struct {
	User *userView `json:"user"`
}

type linkOutput struct {
	Link *model.Link `json:"link"`
}

type linksOutput struct {
	Links []*model.Link `json:"links"`
	Page  int           `json:"page"`
	Size  int           `json:"size"`
}

type deletedOutput struct {
	Deleted string `json:"deleted"`
}

type folderTreeOutput struct {
	Folder     *model.Folder `json:"folder,omitempty"`
	FolderTree *model.Folder `json:"folderTree"`
}

// ---------------------------------------------------------------------------
// Handlers
// ---------------------------------------------------------------------------

func (t *tools) getUser(ctx context.Context, _ *mcp.CallToolRequest, _ getUserInput) (*mcp.CallToolResult, any, error) {
	return nil, &userOutput{newUserView(t.user)}, nil
}

func (t *tools) getLinks(ctx context.Context, _ *mcp.CallToolRequest, in getLinksInput) (*mcp.CallToolResult, any, error) {
	req := &link.GetLinksRequest{
		Search:     strings.TrimSpace(in.Search),
		FolderID:   in.FolderID,
		TagPath:    in.TagPath,
		UserTag:    in.UserTag,
		Pagination: &model.Pagination{Page: in.Page, Size: in.Size},
	}

	switch in.Sort {
	case "", "newest":
		req.Sort = "-1"
	case "oldest":
		req.Sort = "1"
	}

	if in.Favorites {
		req.Favorites = "1"
	}

	if in.Annotated {
		req.Annotations = "1"
	}

	if req.Pagination.Size <= 0 {
		req.Pagination.Size = getLinksDefaultSize
	}

	links, err := t.LinkController.GetLinks(ctx, t.user, req)
	if err != nil {
		return toolError(ctx, err)
	}

	if links == nil {
		links = []*model.Link{}
	}

	return nil, &linksOutput{Links: links, Page: req.Pagination.Page, Size: req.Pagination.Size}, nil
}

func (t *tools) getLink(ctx context.Context, _ *mcp.CallToolRequest, in linkIDInput) (*mcp.CallToolResult, any, error) {
	l, err := t.LinkController.GetLink(ctx, t.user, in.LinkID)
	if err != nil {
		return toolError(ctx, err)
	}

	if len(l.Corpus) > corpusMaxChars {
		l.Corpus = l.Corpus[:corpusMaxChars] + "\n\nTHIS CONTENT IS TOO LONG AND HAS BEEN TRUNCATED."
	}

	return nil, &linkOutput{l}, nil
}

func (t *tools) createLink(ctx context.Context, _ *mcp.CallToolRequest, in createLinkInput) (*mcp.CallToolResult, any, error) {
	req := &link.CreateLinkRequest{
		URL:         in.URL,
		Title:       in.Title,
		Description: in.Description,
	}
	if err := payload.Valid(req); err != nil {
		return toolError(ctx, err)
	}

	req.URL = html.UnescapeString(req.URL)

	l, _, err := t.LinkController.CreateLink(ctx, t.user, req)
	if err != nil {
		return toolError(ctx, err)
	}

	return nil, &linkOutput{l}, nil
}

func (t *tools) updateLink(ctx context.Context, _ *mcp.CallToolRequest, in updateLinkInput) (*mcp.CallToolResult, any, error) {
	req := &link.UpdateLinkRequest{
		ID:          in.LinkID,
		Title:       in.Title,
		URL:         in.URL,
		Description: in.Description,
		IsFavorite:  in.IsFavorite,
		FolderID:    in.FolderID,
		Annotation:  in.Annotation,
		UserTags:    in.UserTags,
	}
	if err := payload.Valid(req); err != nil {
		return toolError(ctx, err)
	}

	if req.UserTags != nil {
		for _, tag := range *req.UserTags {
			if !link.IsValidUserTag(tag) {
				return toolError(ctx, errors.E(
					errors.Op("mcpserver.updateLink"),
					errors.Str("invalid tag"),
					http.StatusBadRequest,
					errors.M{"message": fmt.Sprintf("Invalid tag %q.", tag)}))
			}
		}
	}

	l, _, err := t.LinkController.UpdateLink(ctx, t.user, req)
	if err != nil {
		return toolError(ctx, err)
	}

	return nil, &linkOutput{l}, nil
}

func (t *tools) deleteLink(ctx context.Context, _ *mcp.CallToolRequest, in linkIDInput) (*mcp.CallToolResult, any, error) {
	if _, err := t.LinkController.DeleteLink(ctx, t.user, in.LinkID); err != nil {
		return toolError(ctx, err)
	}

	return nil, &deletedOutput{Deleted: in.LinkID}, nil
}

func (t *tools) summarizeLink(ctx context.Context, _ *mcp.CallToolRequest, in linkIDInput) (*mcp.CallToolResult, any, error) {
	l, err := t.LinkController.SummarizeLink(ctx, t.user, in.LinkID)
	if err != nil {
		return toolError(ctx, err)
	}

	// The summary is what was asked for; the article text would only add
	// tokens. get_link returns it when needed.
	l.Corpus = ""

	return nil, &linkOutput{l}, nil
}

func (t *tools) addLinkToFolder(ctx context.Context, _ *mcp.CallToolRequest, in addLinkToFolderInput) (*mcp.CallToolResult, any, error) {
	return t.setFolder(ctx, in.LinkID, in.FolderID)
}

func (t *tools) removeLinkFromFolder(ctx context.Context, _ *mcp.CallToolRequest, in linkIDInput) (*mcp.CallToolResult, any, error) {
	return t.setFolder(ctx, in.LinkID, "root")
}

func (t *tools) setFolder(ctx context.Context, linkID, folderID string) (*mcp.CallToolResult, any, error) {
	l, _, err := t.LinkController.UpdateLink(ctx, t.user, &link.UpdateLinkRequest{
		ID:       linkID,
		FolderID: &folderID,
	})
	if err != nil {
		return toolError(ctx, err)
	}

	return nil, &linkOutput{l}, nil
}

func (t *tools) createHighlight(ctx context.Context, _ *mcp.CallToolRequest, in createHighlightInput) (*mcp.CallToolResult, any, error) {
	req := &link.CreateHighlightRequest{
		LinkID: in.LinkID,
		Exact:  in.Exact,
		Prefix: in.Prefix,
		Suffix: in.Suffix,
		Note:   in.Note,
	}
	if err := payload.Valid(req); err != nil {
		return toolError(ctx, err)
	}

	l, err := t.LinkController.CreateHighlight(ctx, t.user, req)
	if err != nil {
		return toolError(ctx, err)
	}

	return nil, &linkOutput{withoutCorpus(l)}, nil
}

func (t *tools) updateHighlight(ctx context.Context, _ *mcp.CallToolRequest, in updateHighlightInput) (*mcp.CallToolResult, any, error) {
	note := in.Note
	req := &link.UpdateHighlightRequest{
		LinkID:      in.LinkID,
		HighlightID: in.HighlightID,
		Note:        &note,
	}
	if err := payload.Valid(req); err != nil {
		return toolError(ctx, err)
	}

	l, err := t.LinkController.UpdateHighlight(ctx, t.user, req)
	if err != nil {
		return toolError(ctx, err)
	}

	return nil, &linkOutput{withoutCorpus(l)}, nil
}

func (t *tools) deleteHighlight(ctx context.Context, _ *mcp.CallToolRequest, in highlightRefInput) (*mcp.CallToolResult, any, error) {
	l, err := t.LinkController.DeleteHighlight(ctx, t.user, in.LinkID, in.HighlightID)
	if err != nil {
		return toolError(ctx, err)
	}

	return nil, &linkOutput{withoutCorpus(l)}, nil
}

func (t *tools) createFolder(ctx context.Context, _ *mcp.CallToolRequest, in createFolderInput) (*mcp.CallToolResult, any, error) {
	req := &folder.CreateFolderRequest{Name: in.Name, ParentID: in.ParentID}
	if err := payload.Valid(req); err != nil {
		return toolError(ctx, err)
	}

	// CreateFolder mutates the user's tree in place, so record the existing
	// IDs first to find the new folder (names need not be unique).
	before := folderIDs(t.user.FolderTree)

	u, err := t.FolderController.CreateFolder(ctx, t.user, req)
	if err != nil {
		return toolError(ctx, err)
	}

	t.user = u

	var created *model.Folder
	u.FolderTree.Walk(func(_, node *model.Folder) bool {
		if _, ok := before[node.ID]; !ok {
			created = node
			return false
		}
		return true
	})

	return nil, &folderTreeOutput{Folder: created, FolderTree: u.FolderTree}, nil
}

func (t *tools) updateFolder(ctx context.Context, _ *mcp.CallToolRequest, in updateFolderInput) (*mcp.CallToolResult, any, error) {
	req := &folder.UpdateFolderRequest{ID: in.FolderID, Name: in.Name, ParentID: in.ParentID}
	if err := payload.Valid(req); err != nil {
		return toolError(ctx, err)
	}

	u, err := t.FolderController.UpdateFolder(ctx, t.user, req)
	if err != nil {
		return toolError(ctx, err)
	}

	t.user = u

	return nil, &folderTreeOutput{Folder: u.FolderTree.BFS(in.FolderID), FolderTree: u.FolderTree}, nil
}

func (t *tools) deleteFolder(ctx context.Context, _ *mcp.CallToolRequest, in folderIDInput) (*mcp.CallToolResult, any, error) {
	u, err := t.FolderController.DeleteFolder(ctx, t.user, in.FolderID)
	if err != nil {
		return toolError(ctx, err)
	}

	t.user = u

	return nil, &folderTreeOutput{FolderTree: u.FolderTree}, nil
}

// ---------------------------------------------------------------------------
// Helpers
// ---------------------------------------------------------------------------

// withoutCorpus drops the article text from highlight responses, which are
// about the user's own writing; get_link returns the full record.
func withoutCorpus(l *model.Link) *model.Link {
	if l == nil {
		return nil
	}

	c := *l
	c.Corpus = ""

	return &c
}

func folderIDs(root *model.Folder) map[string]struct{} {
	ids := make(map[string]struct{})
	if root == nil {
		return ids
	}

	root.Walk(func(_, node *model.Folder) bool {
		ids[node.ID] = struct{}{}
		return true
	})

	return ids
}

// toolError reports a controller error as an MCP tool execution error
// (isError: true) so that the model can see what went wrong and correct
// itself. Client errors (4xx) carry the same user-facing messages the REST
// API returns; server errors are logged and alarmed like the REST handlers do
// and reported with a generic message so internals do not leak.
func toolError(ctx context.Context, err error) (*mcp.CallToolResult, any, error) {
	var cr payload.ClientReporter
	if errors.As(err, &cr) && cr.Status() < http.StatusInternalServerError {
		log.FromContext(ctx).Print(err.Error())

		return nil, nil, errors.Str(formatMessages(cr.Message()))
	}

	log.AlarmWithContext(ctx, err)

	return nil, nil, errors.Str("Something went wrong")
}

func formatMessages(m map[string]string) string {
	if len(m) == 0 {
		return "The request was invalid"
	}

	if msg, ok := m["message"]; ok && len(m) == 1 {
		return msg
	}

	keys := make([]string, 0, len(m))
	for k := range m {
		keys = append(keys, k)
	}
	sort.Strings(keys)

	parts := make([]string, 0, len(keys))
	for _, k := range keys {
		if k == "message" {
			parts = append(parts, m[k])
		} else {
			parts = append(parts, fmt.Sprintf("%s: %s", k, m[k]))
		}
	}

	return strings.Join(parts, "; ")
}
