package mcp

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"html"
	"net/http"
	"reflect"
	"sort"
	"strings"

	sdk "github.com/modelcontextprotocol/go-sdk/mcp"

	"github.com/linksort/linksort/errors"
	"github.com/linksort/linksort/handler/folder"
	"github.com/linksort/linksort/handler/link"
	"github.com/linksort/linksort/model"
	"github.com/linksort/linksort/payload"
)

const (
	_maxPageSize = 100

	// Far more pages than a library has, and small enough that the offset
	// computed from it cannot overflow.
	_maxPage = 100000

	// A link's corpus can run to 500,000 characters, which is more than most
	// MCP clients will accept in a single tool result, so get_link returns it
	// one window at a time.
	_defaultCorpusLimit = 30000
	_maxCorpusLimit     = 100000

	_rootFolderID = "root"

	// Patterns for the IDs that tools take. Folder and highlight IDs are
	// UUIDs in the form that the validator's "uuid" rule accepts.
	_linkIDPattern     = "^[0-9a-f]{24}$"
	_uuidPattern       = "^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$"
	_uuidOrRootPattern = "^(root|[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})$"
)

// tool is an MCP tool definition together with its implementation. Each tool
// corresponds to one operation of the REST API and goes through the same
// controllers, with its arguments validated by the same rules.
type tool struct {
	*sdk.Tool

	call func(ctx context.Context, s *config, u *model.User, args json.RawMessage) (interface{}, error)
}

type hint int

const (
	// _reads marks tools that change nothing.
	_reads hint = iota
	// _adds marks tools that only ever add something new.
	_adds
	// _changes marks tools that overwrite or remove existing data. Calling
	// one again with the same arguments has no further effect.
	_changes
)

func newTool(
	name, title, description string,
	h hint,
	inputSchema map[string]interface{},
	call func(context.Context, *config, *model.User, json.RawMessage) (interface{}, error),
) *tool {
	destructive := h == _changes
	// Tools work on the user's library only, unless they say otherwise.
	openWorld := false

	return &tool{
		Tool: &sdk.Tool{
			Name:        name,
			Title:       title,
			Description: description,
			InputSchema: inputSchema,
			// These are hints that clients use to decide, for example,
			// whether to ask the user for confirmation before a call.
			Annotations: &sdk.ToolAnnotations{
				Title:           title,
				ReadOnlyHint:    h == _reads,
				DestructiveHint: &destructive,
				IdempotentHint:  h != _adds,
				OpenWorldHint:   &openWorld,
			},
		},
		call: call,
	}
}

// newTools returns every tool the server offers, in the order they are
// listed to clients.
func newTools() []*tool {
	linkID := str("The ID of the link: a 24-character hex string, as returned by get_links.", "pattern", _linkIDPattern)
	highlightID := str("The ID of the highlight, as found in the link's 'highlights'.", "pattern", _uuidPattern)
	folderID := str("The ID of the folder, as found in the 'folderTree' returned by get_user.", "pattern", _uuidPattern)

	createLink := newTool("create_link", "Save a link",
		"Save a new link to the user's library. Linksort fetches the page and fills in the title, "+
			"description, image and article text itself. Returns the new link. To file it in a folder, "+
			"tag it, add a note or correct its title or description, follow up with update_link.",
		_adds,
		object([]string{"url"}, props{
			"url": str("The URL to save. Must start with http:// or https://.", "maxLength", 2048),
		}),
		createLink)
	// Saving a link makes Linksort fetch a URL from the open web.
	*createLink.Annotations.OpenWorldHint = true

	summarizeLink := newTool("summarize_link", "Summarize a link",
		"Generate an AI summary of a link's article text and save it on the link. Only links that are "+
			"articles with text can be summarized. If the link already has a summary, the existing one is "+
			"returned. Returns the link with its 'summary'.",
		_adds,
		object([]string{"linkId"}, props{"linkId": linkID}),
		summarizeLink)
	// A link is only ever summarized once.
	summarizeLink.Annotations.IdempotentHint = true

	return []*tool{
		newTool("get_user", "Get user, folders and tags",
			"Get the authenticated user's profile together with everything that organizes their library: "+
				"'folderTree' (nested folders, each with an 'id' and 'name'; the top-level node has the ID "+
				"\"root\"), 'tagTree' (the automatically assigned topic tags, each with a 'path' and the number "+
				"of links it holds) and 'userTags' (the user's own tags mapped to the number of links they are "+
				"on). Call this to find the folder IDs and tags that get_links can filter by.",
			_reads,
			object(nil, props{}),
			getUser),

		newTool("get_links", "Search and list links",
			"Query the user's saved links. Supports full-text search, filtering by favorites, annotations, "+
				"folder and tags, sorting, and pagination; all filters are optional and combine with AND. "+
				"Returns basic information about each link, including the user's note ('annotation') and "+
				"their highlights ('exact' text and 'note'). Use get_link for the article text and summary. "+
				"If a page comes back with 'size' links, there may be more on the next page.",
			_reads,
			object(nil, props{
				"search": str("Full-text search query, matched against titles, descriptions, site names, article "+
					"text and the user's notes and highlights. Results are ordered by relevance, and 'sort' "+
					"is ignored.", "maxLength", 512),
				"sort": str("Order by the time the link was saved. Defaults to \"newest\".",
					"enum", []string{"newest", "oldest"}),
				"favorite":  boolean("Set to true to return only links the user marked as favorites."),
				"annotated": boolean("Set to true to return only links that have a note or highlights."),
				"folderId": str("Return only links in the folder with this ID. Folder IDs are found in the "+
					"'folderTree' returned by get_user.", "pattern", _uuidPattern),
				"tagPath": str("Return only links with this automatically assigned topic tag, given as a "+
					"path from the 'tagTree' returned by get_user, such as \"Science/Computer Science\".",
					"maxLength", 512),
				"userTag": str("Return only links with this user-defined tag, such as \"to-read\".", "maxLength", 64),
				"page":    integer("Zero-based page number. Defaults to 0.", "minimum", 0, "maximum", _maxPage),
				"size": integer("Number of links per page. Defaults to 18.",
					"minimum", 1, "maximum", _maxPageSize),
			}),
			getLinks),

		newTool("get_link", "Get a link",
			"Get everything about one link: its metadata, the user's note ('annotation'), their highlights "+
				"(each with the highlighted 'exact' text and an optional 'note'), the AI-generated 'summary' "+
				"if there is one, and the content of the page itself as simplified HTML ('corpus'). Long "+
				"pages are returned one window at a time: if 'corpus.hasMore' is true, call again with "+
				"'corpusOffset' set to "+
				"'corpus.nextOffset' to keep reading.",
			_reads,
			object([]string{"linkId"}, props{
				"linkId": linkID,
				"corpusOffset": integer("Where in the page text to start reading, in characters. Defaults to 0.",
					"minimum", 0),
				"corpusLimit": integer(fmt.Sprintf("The most characters of page text to return. Defaults to %d. "+
					"Set to 0 to leave the text out.", _defaultCorpusLimit),
					"minimum", 0, "maximum", _maxCorpusLimit),
			}),
			getLink),

		createLink,

		newTool("update_link", "Update a link",
			"Update a saved link. Only the fields that are given are changed. Use this to edit a link's "+
				"metadata, mark it as a favorite, move it into a folder ('folderId'), replace its tags "+
				"('userTags') or write the user's note on it ('annotation'). Returns the updated link.",
			_changes,
			object([]string{"linkId"}, props{
				"linkId":      linkID,
				"title":       str("A new title.", "maxLength", 512),
				"url":         str("A new URL.", "maxLength", 2048),
				"description": str("A new description.", "maxLength", 2048),
				"favicon":     str("A new favicon URL.", "maxLength", 512),
				"image":       str("A new preview image URL.", "maxLength", 512),
				"site":        str("A new site name.", "maxLength", 512),
				"isFavorite":  boolean("Whether the link is one of the user's favorites."),
				"folderId": str("The ID of the folder to move the link into, or \"root\" to take the link "+
					"out of its folder. A link is in at most one folder.", "pattern", _uuidOrRootPattern),
				"annotation": str("The user's note on the link. Replaces the existing note; pass an empty " +
					"string to clear it."),
				"userTags": map[string]interface{}{
					"type": "array",
					"description": "The link's user-defined tags. Replaces the existing tags, so include the " +
						"ones to keep; pass an empty array to remove them all.",
					"items": str("A tag made of lowercase letters and digits, with single dashes as "+
						"separators, such as \"to-read\".", "pattern", "^[a-z0-9]+(-[a-z0-9]+)*$", "maxLength", 64),
				},
			}),
			updateLink),

		newTool("delete_link", "Delete a link",
			"Permanently delete a link from the user's library, along with its note and highlights. "+
				"This cannot be undone.",
			_changes,
			object([]string{"linkId"}, props{"linkId": linkID}),
			deleteLink),

		summarizeLink,

		newTool("add_link_to_folder", "Add a link to a folder",
			"Move a link into a folder. A link is in at most one folder at a time, so this takes it out of "+
				"the folder it was in before. Returns the updated link.",
			_changes,
			object([]string{"linkId", "folderId"}, props{"linkId": linkID, "folderId": folderID}),
			addLinkToFolder),

		newTool("remove_link_from_folder", "Remove a link from its folder",
			"Take a link out of the folder it is in. The link itself is kept. Returns the updated link.",
			_changes,
			object([]string{"linkId"}, props{"linkId": linkID}),
			removeLinkFromFolder),

		newTool("create_highlight", "Highlight a passage",
			"Highlight a passage of a link's article text on the user's behalf, optionally with a note "+
				"attached. Returns the new highlight and the updated link.",
			_adds,
			object([]string{"linkId", "exact"}, props{
				"linkId": linkID,
				"exact": str("The passage to highlight, copied exactly from the link's text ('corpus').",
					"minLength", 1, "maxLength", model.HighlightMaxExactLen),
				"prefix": str("Up to 64 characters of the text right before the passage. Helps to anchor the "+
					"highlight when the passage occurs more than once.", "maxLength", model.HighlightMaxAffixLen),
				"suffix": str("Up to 64 characters of the text right after the passage.",
					"maxLength", model.HighlightMaxAffixLen),
				"start": integer("Optional hint: the character offset of the start of the passage in the "+
					"page's whitespace-normalized text.", "minimum", 0),
				"end":  integer("Optional hint: the character offset of the end of the passage.", "minimum", 0),
				"note": str("A note to attach to the highlight.", "maxLength", model.HighlightMaxNoteLen),
			}),
			createHighlight),

		newTool("update_highlight", "Update a highlight's note",
			"Replace the note attached to one of a link's highlights. Returns the updated link.",
			_changes,
			object([]string{"linkId", "highlightId", "note"}, props{
				"linkId":      linkID,
				"highlightId": highlightID,
				"note": str("The new note. Pass an empty string to clear it.",
					"maxLength", model.HighlightMaxNoteLen),
			}),
			updateHighlight),

		newTool("delete_highlight", "Delete a highlight",
			"Remove a highlight, and the note attached to it, from a link. Returns the updated link.",
			_changes,
			object([]string{"linkId", "highlightId"}, props{
				"linkId":      linkID,
				"highlightId": highlightID,
			}),
			deleteHighlight),

		newTool("create_folder", "Create a folder",
			"Create a new folder for organizing links. Returns the new folder and the updated folder tree. "+
				"To put links into the folder, call add_link_to_folder with its ID.",
			_adds,
			object([]string{"name"}, props{
				"name": str("The name of the folder.", "minLength", 1, "maxLength", 128),
				"parentId": str("The ID of an existing folder to nest the new folder under. Leave out to "+
					"create the folder at the top level.", "pattern", _uuidPattern),
			}),
			createFolder),

		newTool("update_folder", "Rename or move a folder",
			"Rename a folder, move it under a different parent folder, or both. Give 'name', 'parentId', "+
				"or both. Returns the updated folder and folder tree.",
			_changes,
			object([]string{"folderId"}, props{
				"folderId": folderID,
				"name":     str("A new name for the folder.", "minLength", 1, "maxLength", 128),
				"parentId": str("The ID of the folder to move this folder under, or \"root\" to move it to "+
					"the top level.", "pattern", _uuidOrRootPattern),
			}),
			updateFolder),

		newTool("delete_folder", "Delete a folder",
			"Delete a folder and the folders nested inside it. The links that were in them are not deleted. "+
				"Returns the updated folder tree.",
			_changes,
			object([]string{"folderId"}, props{"folderId": folderID}),
			deleteFolder),
	}
}

// Schema helpers.

type props map[string]interface{}

func object(required []string, properties props) map[string]interface{} {
	schema := map[string]interface{}{
		"type":                 "object",
		"properties":           properties,
		"additionalProperties": false,
	}

	if len(required) > 0 {
		schema["required"] = required
	}

	return schema
}

// str describes a string property. Extra keywords, such as "maxLength", are
// given as key-value pairs.
func str(description string, keywords ...interface{}) map[string]interface{} {
	return property("string", description, keywords)
}

func integer(description string, keywords ...interface{}) map[string]interface{} {
	return property("integer", description, keywords)
}

func boolean(description string) map[string]interface{} {
	return property("boolean", description, nil)
}

func property(typ, description string, keywords []interface{}) map[string]interface{} {
	p := map[string]interface{}{"type": typ, "description": description}

	for i := 0; i+1 < len(keywords); i += 2 {
		p[keywords[i].(string)] = keywords[i+1]
	}

	return p
}

// Views. These shape what the tools return: no secrets, and no fields that
// would only spend the model's context.

// omitted is the type of a field that shadows a field of an embedded struct
// in order to leave it out of the JSON encoding.
type omitted *struct{}

// linkView is a link without its corpus, which is long enough that it is
// only returned by get_link, in windows.
type linkView struct {
	*model.Link
	Corpus omitted `json:"corpus,omitempty"`
}

// linkListItem is a link as returned by get_links. The store does not load
// the fields that are left out here when listing links.
type linkListItem struct {
	*model.Link
	UserID       omitted             `json:"userId,omitempty"`
	TagDetails   omitted             `json:"tagDetails,omitempty"`
	Corpus       omitted             `json:"corpus,omitempty"`
	Summary      omitted             `json:"summary,omitempty"`
	IsSummarized omitted             `json:"isSummarized,omitempty"`
	IsArticle    omitted             `json:"isArticle,omitempty"`
	Highlights   []highlightListItem `json:"highlights"`
}

type highlightListItem struct {
	ID    string `json:"id"`
	Exact string `json:"exact"`
	Note  string `json:"note"`
}

// corpusView is a window onto a link's corpus. Offsets and lengths are
// counted in characters, not bytes.
type corpusView struct {
	Text        string `json:"text"`
	Offset      int    `json:"offset"`
	Length      int    `json:"length"`
	TotalLength int    `json:"totalLength"`
	HasMore     bool   `json:"hasMore"`
	NextOffset  *int   `json:"nextOffset,omitempty"`
}

// userView is the user without her API token.
type userView struct {
	ID         string         `json:"id"`
	Email      string         `json:"email"`
	FirstName  string         `json:"firstName"`
	LastName   string         `json:"lastName"`
	FolderTree *model.Folder  `json:"folderTree"`
	TagTree    *model.TagNode `json:"tagTree"`
	UserTags   model.UserTags `json:"userTags"`
}

type folderView struct {
	ID       string `json:"id"`
	Name     string `json:"name"`
	ParentID string `json:"parentId"`
}

// Tool implementations.

func getUser(_ context.Context, _ *config, u *model.User, raw json.RawMessage) (interface{}, error) {
	if err := bind(raw, new(struct{})); err != nil {
		return nil, err
	}

	userTags := u.UserTags
	if userTags == nil {
		userTags = model.UserTags{}
	}

	return map[string]interface{}{"user": &userView{
		ID:         u.ID,
		Email:      u.Email,
		FirstName:  u.FirstName,
		LastName:   u.LastName,
		FolderTree: u.FolderTree,
		TagTree:    u.TagTree,
		UserTags:   userTags,
	}}, nil
}

type getLinksArgs struct {
	Search    string `json:"search" validate:"omitempty,max=512"`
	Sort      string `json:"sort" validate:"omitempty,eq=newest|eq=oldest"`
	Favorite  bool   `json:"favorite"`
	Annotated bool   `json:"annotated"`
	FolderID  string `json:"folderId" validate:"omitempty,uuid"`
	TagPath   string `json:"tagPath" validate:"omitempty,max=512"`
	UserTag   string `json:"userTag" validate:"omitempty,max=64"`
	Page      int    `json:"page" validate:"min=0,max=100000"`
	Size      int    `json:"size" validate:"min=0,max=100"`
}

func getLinks(ctx context.Context, s *config, u *model.User, raw json.RawMessage) (interface{}, error) {
	args := new(getLinksArgs)
	if err := bind(raw, args); err != nil {
		return nil, err
	}

	req := &link.GetLinksRequest{
		Search:     args.Search,
		FolderID:   args.FolderID,
		TagPath:    args.TagPath,
		UserTag:    args.UserTag,
		Pagination: &model.Pagination{Page: args.Page, Size: args.Size},
	}

	if args.Sort == "oldest" {
		req.Sort = "1"
	}

	if args.Favorite {
		req.Favorites = "1"
	}

	if args.Annotated {
		req.Annotations = "1"
	}

	links, err := s.LinkController.GetLinks(ctx, u, req)
	if err != nil {
		return nil, err
	}

	items := make([]*linkListItem, len(links))

	for i, l := range links {
		highlights := make([]highlightListItem, len(l.Highlights))
		for j, h := range l.Highlights {
			highlights[j] = highlightListItem{ID: h.ID, Exact: h.Exact, Note: h.Note}
		}

		items[i] = &linkListItem{Link: l, Highlights: highlights}
	}

	return map[string]interface{}{
		"links": items,
		"page":  req.Pagination.Page,
		"size":  req.Pagination.Limit(),
	}, nil
}

type getLinkArgs struct {
	LinkID       string `json:"linkId" validate:"required"`
	CorpusOffset int    `json:"corpusOffset" validate:"min=0"`
	CorpusLimit  *int   `json:"corpusLimit" validate:"omitempty,min=0,max=100000"`
}

func getLink(ctx context.Context, s *config, u *model.User, raw json.RawMessage) (interface{}, error) {
	args := new(getLinkArgs)
	if err := bind(raw, args); err != nil {
		return nil, err
	}

	l, err := s.LinkController.GetLink(ctx, u, args.LinkID)
	if err != nil {
		return nil, err
	}

	limit := _defaultCorpusLimit
	if args.CorpusLimit != nil {
		limit = *args.CorpusLimit
	}

	return map[string]interface{}{
		"link":   &linkView{Link: l},
		"corpus": newCorpusView(l.Corpus, args.CorpusOffset, limit),
	}, nil
}

// newCorpusView returns the window of the corpus that starts at the given
// offset and is at most limit characters long.
func newCorpusView(corpus string, offset, limit int) *corpusView {
	runes := []rune(corpus)
	total := len(runes)

	if offset > total {
		offset = total
	}

	end := offset + limit
	if end > total {
		end = total
	}

	view := &corpusView{
		Text:        string(runes[offset:end]),
		Offset:      offset,
		Length:      end - offset,
		TotalLength: total,
		HasMore:     end < total,
	}

	if view.HasMore {
		view.NextOffset = &end
	}

	return view
}

type createLinkArgs struct {
	URL string `json:"url" validate:"required,url,startswith=http,max=2048"`
}

func createLink(ctx context.Context, s *config, u *model.User, raw json.RawMessage) (interface{}, error) {
	// The REST API also takes a title, description, favicon, image, site and
	// corpus here, but the analyzer derives all of those from the page and
	// ignores what it is given, so the tool does not offer them.
	args := new(createLinkArgs)
	if err := bind(raw, args); err != nil {
		return nil, err
	}

	req := &link.CreateLinkRequest{URL: html.UnescapeString(args.URL)}

	l, _, err := s.LinkController.CreateLink(ctx, u, req)
	if err != nil {
		return nil, err
	}

	return map[string]interface{}{"link": &linkView{Link: l}}, nil
}

type updateLinkArgs struct {
	LinkID string `json:"linkId" validate:"required"`
	link.UpdateLinkRequest
}

func updateLink(ctx context.Context, s *config, u *model.User, raw json.RawMessage) (interface{}, error) {
	args := new(updateLinkArgs)
	if err := bind(raw, args, &args.UpdateLinkRequest); err != nil {
		return nil, err
	}

	if args.UserTags != nil {
		for _, t := range *args.UserTags {
			if !link.IsValidUserTag(t) {
				return nil, errors.E(
					errors.Op("mcp.updateLink"),
					errors.Str("invalid tag"),
					http.StatusBadRequest,
					errors.M{"userTags": fmt.Sprintf(
						"%q is not a valid tag. Tags are made of lowercase letters and digits, "+
							"with single dashes as separators.", t)},
				)
			}
		}
	}

	req := &args.UpdateLinkRequest
	req.ID = args.LinkID

	l, _, err := s.LinkController.UpdateLink(ctx, u, req)
	if err != nil {
		return nil, err
	}

	return map[string]interface{}{"link": &linkView{Link: l}}, nil
}

type linkArgs struct {
	LinkID string `json:"linkId" validate:"required"`
}

func deleteLink(ctx context.Context, s *config, u *model.User, raw json.RawMessage) (interface{}, error) {
	args := new(linkArgs)
	if err := bind(raw, args); err != nil {
		return nil, err
	}

	if _, err := s.LinkController.DeleteLink(ctx, u, args.LinkID); err != nil {
		return nil, err
	}

	return map[string]interface{}{"deleted": true, "linkId": args.LinkID}, nil
}

func summarizeLink(ctx context.Context, s *config, u *model.User, raw json.RawMessage) (interface{}, error) {
	args := new(linkArgs)
	if err := bind(raw, args); err != nil {
		return nil, err
	}

	l, err := s.LinkController.SummarizeLink(ctx, u, args.LinkID)
	if err != nil {
		return nil, err
	}

	return map[string]interface{}{"link": &linkView{Link: l}}, nil
}

type addLinkToFolderArgs struct {
	LinkID   string `json:"linkId" validate:"required"`
	FolderID string `json:"folderId" validate:"required,uuid"`
}

func addLinkToFolder(ctx context.Context, s *config, u *model.User, raw json.RawMessage) (interface{}, error) {
	args := new(addLinkToFolderArgs)
	if err := bind(raw, args); err != nil {
		return nil, err
	}

	return moveLink(ctx, s, u, args.LinkID, args.FolderID)
}

func removeLinkFromFolder(ctx context.Context, s *config, u *model.User, raw json.RawMessage) (interface{}, error) {
	args := new(linkArgs)
	if err := bind(raw, args); err != nil {
		return nil, err
	}

	return moveLink(ctx, s, u, args.LinkID, _rootFolderID)
}

// moveLink files a link in the given folder, which is "root" for links that
// are in no folder.
func moveLink(ctx context.Context, s *config, u *model.User, linkID, folderID string) (interface{}, error) {
	l, _, err := s.LinkController.UpdateLink(ctx, u, &link.UpdateLinkRequest{ID: linkID, FolderID: &folderID})
	if err != nil {
		return nil, err
	}

	return map[string]interface{}{"link": &linkView{Link: l}}, nil
}

type createHighlightArgs struct {
	LinkID string `json:"linkId" validate:"required"`
	link.CreateHighlightRequest
}

func createHighlight(ctx context.Context, s *config, u *model.User, raw json.RawMessage) (interface{}, error) {
	args := new(createHighlightArgs)
	if err := bind(raw, args, &args.CreateHighlightRequest); err != nil {
		return nil, err
	}

	req := &args.CreateHighlightRequest
	req.LinkID = args.LinkID

	l, err := s.LinkController.CreateHighlight(ctx, u, req)
	if err != nil {
		return nil, err
	}

	result := map[string]interface{}{"link": &linkView{Link: l}}

	// New highlights are appended, so the one just created is the last.
	if n := len(l.Highlights); n > 0 {
		result["highlight"] = l.Highlights[n-1]
	}

	return result, nil
}

type updateHighlightArgs struct {
	LinkID      string  `json:"linkId" validate:"required"`
	HighlightID string  `json:"highlightId" validate:"required"`
	Note        *string `json:"note" validate:"omitempty,max=10000"`
}

func updateHighlight(ctx context.Context, s *config, u *model.User, raw json.RawMessage) (interface{}, error) {
	args := new(updateHighlightArgs)
	if err := bind(raw, args); err != nil {
		return nil, err
	}

	if args.Note == nil {
		return nil, errors.E(
			errors.Op("mcp.updateHighlight"),
			errors.Str("missing note"),
			http.StatusBadRequest,
			errors.M{"note": "This field is required."})
	}

	l, err := s.LinkController.UpdateHighlight(ctx, u, &link.UpdateHighlightRequest{
		LinkID:      args.LinkID,
		HighlightID: args.HighlightID,
		Note:        args.Note,
	})
	if err != nil {
		return nil, err
	}

	return map[string]interface{}{"link": &linkView{Link: l}}, nil
}

type deleteHighlightArgs struct {
	LinkID      string `json:"linkId" validate:"required"`
	HighlightID string `json:"highlightId" validate:"required"`
}

func deleteHighlight(ctx context.Context, s *config, u *model.User, raw json.RawMessage) (interface{}, error) {
	args := new(deleteHighlightArgs)
	if err := bind(raw, args); err != nil {
		return nil, err
	}

	l, err := s.LinkController.DeleteHighlight(ctx, u, args.LinkID, args.HighlightID)
	if err != nil {
		return nil, err
	}

	return map[string]interface{}{"link": &linkView{Link: l}}, nil
}

func createFolder(ctx context.Context, s *config, u *model.User, raw json.RawMessage) (interface{}, error) {
	req := new(folder.CreateFolderRequest)
	if err := bind(raw, req); err != nil {
		return nil, err
	}

	u, err := s.FolderController.CreateFolder(ctx, u, req)
	if err != nil {
		return nil, err
	}

	result := map[string]interface{}{"folderTree": u.FolderTree}

	parentID := req.ParentID
	if parentID == "" {
		parentID = _rootFolderID
	}

	// New folders are appended to their parent, so the one just created is
	// the parent's last child.
	if parent := u.FolderTree.BFS(parentID); parent != nil && len(parent.Children) > 0 {
		created := parent.Children[len(parent.Children)-1]
		result["folder"] = &folderView{ID: created.ID, Name: created.Name, ParentID: parent.ID}
	}

	return result, nil
}

type updateFolderArgs struct {
	FolderID string `json:"folderId" validate:"required,uuid"`
	Name     string `json:"name" validate:"omitempty,max=128"`
	ParentID string `json:"parentId" validate:"omitempty,uuid|eq=root"`
}

func updateFolder(ctx context.Context, s *config, u *model.User, raw json.RawMessage) (interface{}, error) {
	op := errors.Op("mcp.updateFolder")

	args := new(updateFolderArgs)
	if err := bind(raw, args); err != nil {
		return nil, err
	}

	if args.Name == "" && args.ParentID == "" {
		return nil, errors.E(op,
			errors.Str("nothing to update"),
			http.StatusBadRequest,
			errors.M{"message": "Give a new 'name', a new 'parentId', or both."})
	}

	// The REST API always takes a name, so when the folder is only being
	// moved, it keeps the name it has.
	if args.Name == "" {
		existing := u.FolderTree.BFS(args.FolderID)
		if existing == nil {
			return nil, errors.E(op,
				errors.Str("folder not found"),
				http.StatusBadRequest,
				errors.M{"message": "The given folder was not found."})
		}

		args.Name = existing.Name
	}

	u, err := s.FolderController.UpdateFolder(ctx, u, &folder.UpdateFolderRequest{
		ID:       args.FolderID,
		Name:     args.Name,
		ParentID: args.ParentID,
	})
	if err != nil {
		return nil, err
	}

	result := map[string]interface{}{"folderTree": u.FolderTree}

	u.FolderTree.Walk(func(parent, node *model.Folder) bool {
		if node.ID != args.FolderID {
			return true
		}

		result["folder"] = &folderView{ID: node.ID, Name: node.Name, ParentID: parent.ID}

		return false
	})

	return result, nil
}

type folderArgs struct {
	FolderID string `json:"folderId" validate:"required,uuid"`
}

func deleteFolder(ctx context.Context, s *config, u *model.User, raw json.RawMessage) (interface{}, error) {
	args := new(folderArgs)
	if err := bind(raw, args); err != nil {
		return nil, err
	}

	u, err := s.FolderController.DeleteFolder(ctx, u, args.FolderID)
	if err != nil {
		return nil, err
	}

	return map[string]interface{}{
		"deleted":    true,
		"folderId":   args.FolderID,
		"folderTree": u.FolderTree,
	}, nil
}

// Argument handling.

// bind decodes a tool's arguments into dst and validates them the way the
// REST API validates request bodies: unknown fields are rejected, strings
// are trimmed and sanitized, and the structs' validate tags are enforced.
//
// payload.Valid only sanitizes a struct's own string fields, so request
// structs that are embedded in dst must be passed as well in order to be
// sanitized before the whole is validated.
func bind(raw json.RawMessage, dst interface{}, embedded ...interface{}) error {
	op := errors.Op("mcp.bind")

	if isJSONNull(raw) {
		raw = json.RawMessage("{}")
	}

	decoder := json.NewDecoder(bytes.NewReader(raw))
	decoder.DisallowUnknownFields()

	if err := decoder.Decode(dst); err != nil {
		return errors.E(op, err, http.StatusBadRequest, errors.M{"message": describeDecodeError(err, dst)})
	}

	for _, e := range append(embedded, dst) {
		if err := payload.Valid(e); err != nil {
			return errors.E(op, err)
		}
	}

	return nil
}

// describeDecodeError explains to the model what was wrong with the
// arguments it sent, without exposing Go type names.
func describeDecodeError(err error, dst interface{}) string {
	var typeErr *json.UnmarshalTypeError
	if errors.As(err, &typeErr) {
		if typeErr.Field == "" {
			return "The arguments must be an object."
		}

		field, isSlice := argumentOf(dst, typeErr.Field)

		// For a mistyped array element the decoder reports the type of
		// the element, not of the array.
		if isSlice && typeErr.Type.Kind() != reflect.Slice {
			return fmt.Sprintf("Each item of the argument %q must be %s, not %s.",
				field, describeType(typeErr.Type), typeErr.Value)
		}

		return fmt.Sprintf("The argument %q must be %s, not %s.", field, describeType(typeErr.Type), typeErr.Value)
	}

	const unknownField = "json: unknown field "
	if msg := err.Error(); strings.HasPrefix(msg, unknownField) {
		return fmt.Sprintf("Unknown argument %s.", strings.TrimPrefix(msg, unknownField))
	}

	return "Could not decode the arguments."
}

// argumentOf finds the argument that a decoding error is about, given the
// path that json.UnmarshalTypeError reports in its Field, and tells whether
// that argument is an array.
//
// What the path looks like depends on the Go version. For an element of
// userTags, which update_link gets from an embedded struct, Go 1.25 and 1.26
// report "UpdateLinkRequest.userTags" and Go 1.27 reports "userTags.0". So
// rather than relying on the position of the name within the path, look for
// the last segment that names one of the arguments.
func argumentOf(dst interface{}, path string) (name string, isSlice bool) {
	t := reflect.TypeOf(dst)
	for t != nil && t.Kind() == reflect.Ptr {
		t = t.Elem()
	}

	segments := strings.Split(path, ".")

	if t != nil && t.Kind() == reflect.Struct {
		fields := reflect.VisibleFields(t)

		for i := len(segments) - 1; i >= 0; i-- {
			for _, f := range fields {
				if tag, _, _ := strings.Cut(f.Tag.Get("json"), ","); tag != segments[i] || f.Anonymous {
					continue
				}

				ft := f.Type
				for ft.Kind() == reflect.Ptr {
					ft = ft.Elem()
				}

				return segments[i], ft.Kind() == reflect.Slice
			}
		}
	}

	return segments[len(segments)-1], false
}

func describeType(t reflect.Type) string {
	for t.Kind() == reflect.Ptr {
		t = t.Elem()
	}

	switch t.Kind() {
	case reflect.String:
		return "a string"
	case reflect.Bool:
		return "a boolean"
	case reflect.Int, reflect.Int8, reflect.Int16, reflect.Int32, reflect.Int64,
		reflect.Uint, reflect.Uint8, reflect.Uint16, reflect.Uint32, reflect.Uint64:
		return "an integer"
	case reflect.Float32, reflect.Float64:
		return "a number"
	case reflect.Slice, reflect.Array:
		return "an array"
	default:
		return "an object"
	}
}

// describeMessages renders an error's user-facing messages, which are keyed
// by field name or by "message" for errors that are not about one field, as
// text for the model.
func describeMessages(messages map[string]string) string {
	lines := make([]string, 0, len(messages))

	if msg, ok := messages["message"]; ok {
		lines = append(lines, msg)
	}

	fields := make([]string, 0, len(messages))

	for field := range messages {
		if field != "message" {
			fields = append(fields, field)
		}
	}

	sort.Strings(fields)

	for _, field := range fields {
		lines = append(lines, field+": "+messages[field])
	}

	return strings.Join(lines, "\n")
}
