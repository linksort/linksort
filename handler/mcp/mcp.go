// Package mcp exposes the Linksort API as a Model Context Protocol (MCP)
// server so that AI agents and MCP clients can work with a user's links and
// folders.
//
// The server speaks the Streamable HTTP transport on a single endpoint,
// POST /api/mcp, and authenticates with the same API bearer token as the REST
// API. It is stateless: every request is answered with a single JSON object,
// there are no sessions, and no SSE streams are opened.
//
// Two protocol eras are served on the same endpoint:
//
//   - "Modern" clients (protocol version 2026-07-28) send no handshake. Every
//     request carries its protocol version and client capabilities in
//     params._meta, mirrored in the MCP-Protocol-Version, Mcp-Method and
//     Mcp-Name headers.
//   - "Legacy" clients (2025-03-26 through 2025-11-25) open with an
//     initialize request. Because the server keeps no state, the handshake is
//     answered but nothing is remembered from it.
//
// See https://modelcontextprotocol.io/specification for the protocol itself.
package mcp

import (
	"bytes"
	"context"
	"encoding/base64"
	"encoding/json"
	"io"
	"mime"
	"net/http"
	"net/url"
	"strings"
	"unicode/utf8"

	"github.com/gorilla/mux"

	"github.com/linksort/linksort/errors"
	"github.com/linksort/linksort/handler/folder"
	"github.com/linksort/linksort/handler/link"
	"github.com/linksort/linksort/handler/middleware"
	"github.com/linksort/linksort/log"
	"github.com/linksort/linksort/model"
	"github.com/linksort/linksort/payload"
)

const (
	// Path is where the MCP endpoint is served.
	Path = "/api/mcp"

	_serverName    = "linksort"
	_serverTitle   = "Linksort"
	_serverVersion = "1.0.0"

	// _modernVersion is the protocol revision that introduced stateless,
	// per-request metadata. _latestLegacyVersion is the newest revision that
	// is negotiated through the initialize handshake, and
	// _assumedLegacyVersion is what the spec says to assume when a legacy
	// client sends no MCP-Protocol-Version header.
	_modernVersion        = "2026-07-28"
	_latestLegacyVersion  = "2025-11-25"
	_assumedLegacyVersion = "2025-03-26"

	_metaProtocolVersion    = "io.modelcontextprotocol/protocolVersion"
	_metaClientCapabilities = "io.modelcontextprotocol/clientCapabilities"
	_metaServerInfo         = "io.modelcontextprotocol/serverInfo"

	_headerProtocolVersion = "MCP-Protocol-Version"
	_headerMethod          = "Mcp-Method"
	_headerName            = "Mcp-Name"

	// The request body is capped a little above the largest payload the REST
	// API accepts (a link corpus of 500,000 characters).
	_maxBodyBytes = 4 << 20

	// How long clients may cache the tool list and discovery result. Both
	// only change when a new version of the server is deployed.
	_cacheTTLMs = 5 * 60 * 1000

	_instructions = "Linksort is the user's personal library of saved links: bookmarks and articles, " +
		"organized with folders and tags and annotated with notes and highlights. " +
		"Call get_user to see the folder tree and the tags in use, get_links to search and filter the " +
		"library, and get_link to read one link in full, including the article text, the user's note " +
		"('annotation') and their highlights. Link IDs are 24-character hex strings; folder and highlight " +
		"IDs are UUIDs. To file a link in a folder, call update_link with 'folderId' (use \"root\" to take " +
		"it out of its folder)."
)

// JSON-RPC and MCP error codes.
const (
	_codeParseError         = -32700
	_codeInvalidRequest     = -32600
	_codeMethodNotFound     = -32601
	_codeInvalidParams      = -32602
	_codeHeaderMismatch     = -32020
	_codeUnsupportedVersion = -32022
)

// nolint
var (
	_modernVersions = []string{_modernVersion}
	_legacyVersions = []string{_latestLegacyVersion, "2025-06-18", _assumedLegacyVersion}
	// _supportedVersions lists every supported version, newest first.
	_supportedVersions = append(append([]string{}, _modernVersions...), _legacyVersions...)

	// AllowedHeaders lists the request headers that MCP clients send. It is
	// used to answer CORS preflight requests.
	AllowedHeaders = []string{
		"Accept",
		"Authorization",
		"Content-Type",
		"Last-Event-ID",
		_headerProtocolVersion,
		_headerMethod,
		_headerName,
		"Mcp-Session-Id",
	}
)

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
	tools     []*tool
	toolIndex map[string]*tool
}

func Handler(c *Config) *mux.Router {
	cc := &config{Config: c, tools: newTools(), toolIndex: make(map[string]*tool)}
	for _, t := range cc.tools {
		cc.toolIndex[t.Name] = t
	}

	r := mux.NewRouter()

	r.Use(withAllowedOrigin)
	r.Use(middleware.WithBearerToken(c.AuthController))

	r.HandleFunc(Path, cc.ServeMCP).Methods("POST")
	// The server offers no SSE stream to GET and has no session to DELETE.
	r.HandleFunc(Path, methodNotAllowed)

	return r
}

// message is an incoming JSON-RPC message: a request, a notification or,
// from legacy clients, a response.
type message struct {
	JSONRPC string          `json:"jsonrpc"`
	ID      json.RawMessage `json:"id"`
	Method  *string         `json:"method"`
	Params  json.RawMessage `json:"params"`
	Result  json.RawMessage `json:"result"`
	Error   json.RawMessage `json:"error"`
}

type resultResponse struct {
	JSONRPC string          `json:"jsonrpc"`
	ID      json.RawMessage `json:"id"`
	Result  interface{}     `json:"result"`
}

type errorResponse struct {
	JSONRPC string          `json:"jsonrpc"`
	ID      json.RawMessage `json:"id,omitempty"`
	Error   *rpcError       `json:"error"`
}

type rpcError struct {
	Code    int         `json:"code"`
	Message string      `json:"message"`
	Data    interface{} `json:"data,omitempty"`
}

type implementation struct {
	Name    string `json:"name"`
	Title   string `json:"title"`
	Version string `json:"version"`
}

// request is a parsed JSON-RPC request.
type request struct {
	id     json.RawMessage
	method string
	params map[string]json.RawMessage
	meta   map[string]json.RawMessage
	// modern is true when the request carries per-request protocol metadata
	// rather than relying on an initialize handshake.
	modern bool
}

// ServeMCP handles every JSON-RPC message that is POSTed to the MCP endpoint.
func (s *config) ServeMCP(w http.ResponseWriter, r *http.Request) {
	mediaType, _, err := mime.ParseMediaType(r.Header.Get("Content-Type"))
	if err != nil || mediaType != "application/json" {
		writeError(w, r, http.StatusUnsupportedMediaType, nil, &rpcError{
			Code:    _codeInvalidRequest,
			Message: "Content-Type must be application/json",
		})

		return
	}

	body, err := io.ReadAll(http.MaxBytesReader(w, r.Body, _maxBodyBytes))
	if err != nil {
		status := http.StatusBadRequest

		var tooLarge *http.MaxBytesError
		if errors.As(err, &tooLarge) {
			status = http.StatusRequestEntityTooLarge
		}

		writeError(w, r, status, nil, &rpcError{
			Code:    _codeInvalidRequest,
			Message: "Could not read request body",
		})

		return
	}

	body = bytes.TrimSpace(body)
	if len(body) > 0 && body[0] == '[' {
		writeError(w, r, http.StatusBadRequest, nil, &rpcError{
			Code:    _codeInvalidRequest,
			Message: "JSON-RPC batches are not supported; send one message per request",
		})

		return
	}

	msg := new(message)
	if err := json.Unmarshal(body, msg); err != nil {
		writeError(w, r, http.StatusBadRequest, nil, &rpcError{
			Code:    _codeParseError,
			Message: "Parse error",
		})

		return
	}

	// Errors about the message itself echo its ID when it has a usable one.
	var id json.RawMessage
	if isValidID(msg.ID) {
		id = msg.ID
	}

	if msg.JSONRPC != "2.0" {
		writeError(w, r, http.StatusBadRequest, id, &rpcError{
			Code:    _codeInvalidRequest,
			Message: `Invalid request: "jsonrpc" must be "2.0"`,
		})

		return
	}

	// A version header that names a protocol version this server does not
	// speak is rejected whatever the message is, notifications included.
	headerVersion := r.Header.Get(_headerProtocolVersion)
	if headerVersion != "" && !contains(_supportedVersions, headerVersion) {
		writeError(w, r, http.StatusBadRequest, id, unsupportedVersion(headerVersion))

		return
	}

	if msg.Method == nil {
		// A response to a server-initiated request. This server never sends
		// requests to clients, so there is nothing to correlate it with, but
		// legacy clients are entitled to a 202. Clients of the stateless
		// protocol are not allowed to send responses at all.
		if msg.ID != nil && (msg.Result != nil || msg.Error != nil) && !contains(_modernVersions, headerVersion) {
			w.WriteHeader(http.StatusAccepted)

			return
		}

		writeError(w, r, http.StatusBadRequest, id, &rpcError{
			Code:    _codeInvalidRequest,
			Message: `Invalid request: "method" is required`,
		})

		return
	}

	if msg.ID == nil {
		// A notification, such as notifications/initialized or
		// notifications/cancelled. There is no state to update: acknowledge
		// it and move on.
		w.WriteHeader(http.StatusAccepted)

		return
	}

	if !isValidID(msg.ID) {
		writeError(w, r, http.StatusBadRequest, nil, &rpcError{
			Code:    _codeInvalidRequest,
			Message: `Invalid request: "id" must be a string or an integer`,
		})

		return
	}

	req := &request{id: msg.ID, method: *msg.Method}
	log.UpdateContext(r.Context(), "MCPMethod", req.method)

	if !isJSONNull(msg.Params) {
		if err := json.Unmarshal(msg.Params, &req.params); err != nil {
			writeError(w, r, http.StatusBadRequest, req.id, &rpcError{
				Code:    _codeInvalidParams,
				Message: `Invalid params: "params" must be an object`,
			})

			return
		}
	}

	if raw, ok := req.params["_meta"]; ok && !isJSONNull(raw) {
		if err := json.Unmarshal(raw, &req.meta); err != nil {
			writeError(w, r, http.StatusBadRequest, req.id, &rpcError{
				Code:    _codeInvalidParams,
				Message: `Invalid params: "_meta" must be an object`,
			})

			return
		}
	}

	_, hasMetaVersion := req.meta[_metaProtocolVersion]

	switch {
	case req.method == "initialize":
		// The handshake always selects legacy semantics.
		s.initialize(w, r, req)
	case hasMetaVersion:
		req.modern = true
		s.serveModern(w, r, req)
	default:
		s.serveLegacy(w, r, req)
	}
}

// initialize answers the legacy handshake. If the client asks for a version
// that is not supported, the server counters with the latest version it does
// support and leaves it to the client to accept or disconnect.
func (s *config) initialize(w http.ResponseWriter, r *http.Request, req *request) {
	version := _latestLegacyVersion

	var requested string
	if err := json.Unmarshal(req.params["protocolVersion"], &requested); err == nil &&
		contains(_legacyVersions, requested) {
		version = requested
	}

	writeResult(w, r, req, map[string]interface{}{
		"protocolVersion": version,
		"capabilities":    capabilities(),
		"serverInfo":      serverInfo(),
		"instructions":    _instructions,
	})
}

// serveLegacy handles requests from clients that negotiated their protocol
// version with an initialize request.
func (s *config) serveLegacy(w http.ResponseWriter, r *http.Request, req *request) {
	// Legacy clients older than 2025-06-18 send no version header, which is
	// fine. A header that names the stateless protocol on a request without
	// that protocol's metadata is not.
	if version := r.Header.Get(_headerProtocolVersion); contains(_modernVersions, version) {
		writeError(w, r, http.StatusBadRequest, req.id, &rpcError{
			Code: _codeInvalidParams,
			Message: "Invalid params: protocol version " + version +
				` requires "` + _metaProtocolVersion + `" in params._meta`,
		})

		return
	}

	switch req.method {
	case "ping":
		writeResult(w, r, req, map[string]interface{}{})
	case "tools/list":
		s.listTools(w, r, req)
	case "tools/call":
		s.callTool(w, r, req)
	default:
		writeError(w, r, http.StatusOK, req.id, &rpcError{
			Code:    _codeMethodNotFound,
			Message: "Method not found: " + req.method,
		})
	}
}

// serveModern handles requests that carry their own protocol metadata, as
// introduced by protocol version 2026-07-28.
func (s *config) serveModern(w http.ResponseWriter, r *http.Request, req *request) {
	var version string
	if err := json.Unmarshal(req.meta[_metaProtocolVersion], &version); err != nil {
		writeError(w, r, http.StatusBadRequest, req.id, &rpcError{
			Code:    _codeInvalidParams,
			Message: `Invalid params: "` + _metaProtocolVersion + `" must be a string`,
		})

		return
	}

	// The headers mirror the body so that intermediaries can route on them;
	// requests where the two disagree must be rejected.
	if rpcErr := matchHeader(r, _headerProtocolVersion, version); rpcErr != nil {
		writeError(w, r, http.StatusBadRequest, req.id, rpcErr)

		return
	}

	if !contains(_modernVersions, version) {
		writeError(w, r, http.StatusBadRequest, req.id, unsupportedVersion(version))

		return
	}

	if rpcErr := matchHeader(r, _headerMethod, req.method); rpcErr != nil {
		writeError(w, r, http.StatusBadRequest, req.id, rpcErr)

		return
	}

	var clientCapabilities map[string]json.RawMessage
	if raw, ok := req.meta[_metaClientCapabilities]; !ok || isJSONNull(raw) ||
		json.Unmarshal(raw, &clientCapabilities) != nil {
		writeError(w, r, http.StatusBadRequest, req.id, &rpcError{
			Code:    _codeInvalidParams,
			Message: `Invalid params: "` + _metaClientCapabilities + `" is required in params._meta and must be an object`,
		})

		return
	}

	switch req.method {
	case "server/discover":
		writeResult(w, r, req, map[string]interface{}{
			"supportedVersions": _supportedVersions,
			"capabilities":      capabilities(),
			"instructions":      _instructions,
			"ttlMs":             _cacheTTLMs,
			"cacheScope":        "public",
		})
	case "tools/list":
		s.listTools(w, r, req)
	case "tools/call":
		s.callTool(w, r, req)
	default:
		writeError(w, r, http.StatusNotFound, req.id, &rpcError{
			Code:    _codeMethodNotFound,
			Message: "Method not found: " + req.method,
		})
	}
}

func (s *config) listTools(w http.ResponseWriter, r *http.Request, req *request) {
	// The whole list fits in one page, so the server never hands out a
	// cursor and any cursor it is given is invalid.
	if !isJSONNull(req.params["cursor"]) {
		writeError(w, r, http.StatusOK, req.id, &rpcError{
			Code:    _codeInvalidParams,
			Message: "Invalid params: unknown cursor",
		})

		return
	}

	result := map[string]interface{}{"tools": s.tools}

	if req.modern {
		// The tool list is the same for every user.
		result["ttlMs"] = _cacheTTLMs
		result["cacheScope"] = "public"
	}

	writeResult(w, r, req, result)
}

func (s *config) callTool(w http.ResponseWriter, r *http.Request, req *request) {
	ctx := r.Context()

	if req.modern && r.Header.Get(_headerName) == "" {
		writeError(w, r, http.StatusBadRequest, req.id, matchHeader(r, _headerName, ""))

		return
	}

	var name string
	if err := json.Unmarshal(req.params["name"], &name); err != nil || name == "" {
		writeError(w, r, http.StatusOK, req.id, &rpcError{
			Code:    _codeInvalidParams,
			Message: `Invalid params: tools/call requires the tool's "name"`,
		})

		return
	}

	if req.modern {
		if rpcErr := matchHeader(r, _headerName, name); rpcErr != nil {
			writeError(w, r, http.StatusBadRequest, req.id, rpcErr)

			return
		}
	}

	args := req.params["arguments"]
	if !isJSONNull(args) && bytes.TrimSpace(args)[0] != '{' {
		writeError(w, r, http.StatusOK, req.id, &rpcError{
			Code:    _codeInvalidParams,
			Message: `Invalid params: "arguments" must be an object`,
		})

		return
	}

	t, ok := s.toolIndex[name]
	if !ok {
		writeError(w, r, http.StatusOK, req.id, &rpcError{
			Code:    _codeInvalidParams,
			Message: "Unknown tool: " + name,
		})

		return
	}

	log.UpdateContext(ctx, "MCPTool", name)

	// Failures from here on are reported inside a successful result with
	// isError set, rather than as protocol errors, so that the model sees
	// them and gets a chance to correct itself.
	out, err := t.call(ctx, s, middleware.UserFromContext(ctx), args)
	if err != nil {
		writeResult(w, r, req, toolErrorResult(ctx, errors.E(errors.Opf("mcp.callTool(%q)", name), err)))

		return
	}

	text, err := marshal(out)
	if err != nil {
		writeResult(w, r, req, toolErrorResult(ctx, errors.E(errors.Opf("mcp.callTool(%q)", name), err)))

		return
	}

	writeResult(w, r, req, map[string]interface{}{
		"content": []textContent{{Type: "text", Text: string(text)}},
		"isError": false,
	})
}

type textContent struct {
	Type string `json:"type"`
	Text string `json:"text"`
}

// toolErrorResult turns an error into a tool result. As in the REST API,
// client errors carry their user-facing messages while server errors are
// logged, alarmed on, and replaced with a generic message.
func toolErrorResult(ctx context.Context, err error) map[string]interface{} {
	text := "Something has gone wrong on the Linksort server. Please try again later."

	// nolint
	if cr, ok := err.(payload.ClientReporter); ok && cr.Status() < http.StatusInternalServerError {
		log.FromContext(ctx).Print(cr.Error())

		text = describeMessages(cr.Message())
	} else {
		log.AlarmWithContext(ctx, err)
	}

	return map[string]interface{}{
		"content": []textContent{{Type: "text", Text: text}},
		"isError": true,
	}
}

// writeResult writes a successful JSON-RPC response.
func writeResult(w http.ResponseWriter, r *http.Request, req *request, result map[string]interface{}) {
	if req.modern {
		result["resultType"] = "complete"
		result["_meta"] = map[string]interface{}{_metaServerInfo: serverInfo()}
	}

	write(w, r, http.StatusOK, &resultResponse{JSONRPC: "2.0", ID: req.id, Result: result})
}

// writeError writes a JSON-RPC error response. The ID is left out when the
// request was too malformed to have one.
func writeError(w http.ResponseWriter, r *http.Request, status int, id json.RawMessage, rpcErr *rpcError) {
	log.FromRequest(r).Printf("mcp: error %d: %s", rpcErr.Code, rpcErr.Message)

	write(w, r, status, &errorResponse{JSONRPC: "2.0", ID: id, Error: rpcErr})
}

func write(w http.ResponseWriter, r *http.Request, status int, v interface{}) {
	encoded, err := marshal(v)
	if err != nil {
		payload.WriteError(w, r, errors.E(errors.Op("mcp.write"), err))

		return
	}

	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(status)

	if _, err := w.Write(encoded); err != nil && !errors.Is(err, io.ErrClosedPipe) {
		panic(errors.E(errors.Op("mcp.write"), err))
	}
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

func methodNotAllowed(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Allow", "POST")
	payload.Write(w, r, map[string]string{"message": "Method not allowed"}, http.StatusMethodNotAllowed)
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

// matchHeader checks that a request header mirrors the corresponding value
// from the request body.
func matchHeader(r *http.Request, header, want string) *rpcError {
	got := r.Header.Get(header)
	if got == "" {
		return &rpcError{
			Code:    _codeHeaderMismatch,
			Message: "Header mismatch: the " + header + " header is required",
		}
	}

	if header == _headerName {
		decoded, ok := decodeHeaderValue(got)
		if !ok {
			return &rpcError{
				Code:    _codeHeaderMismatch,
				Message: "Header mismatch: the " + header + " header is malformed",
			}
		}

		got = decoded
	}

	if got != want {
		return &rpcError{
			Code:    _codeHeaderMismatch,
			Message: "Header mismatch: the " + header + " header does not match the request body",
		}
	}

	return nil
}

// decodeHeaderValue decodes a header value that may use the Base64 sentinel
// encoding, =?base64?...?=, which clients use for values that are not safe
// to send as plain ASCII.
func decodeHeaderValue(v string) (string, bool) {
	const prefix, suffix = "=?base64?", "?="

	if len(v) < len(prefix)+len(suffix) || !strings.HasPrefix(v, prefix) || !strings.HasSuffix(v, suffix) {
		return v, true
	}

	encoded := v[len(prefix) : len(v)-len(suffix)]

	decoded, err := base64.StdEncoding.DecodeString(encoded)
	if err != nil {
		decoded, err = base64.RawStdEncoding.DecodeString(encoded)
	}

	if err != nil || !utf8.Valid(decoded) {
		return "", false
	}

	return string(decoded), true
}

func unsupportedVersion(requested string) *rpcError {
	return &rpcError{
		Code:    _codeUnsupportedVersion,
		Message: "Unsupported protocol version",
		Data: map[string]interface{}{
			"supported": _supportedVersions,
			"requested": requested,
		},
	}
}

func capabilities() map[string]interface{} {
	return map[string]interface{}{"tools": map[string]interface{}{}}
}

func serverInfo() *implementation {
	return &implementation{Name: _serverName, Title: _serverTitle, Version: _serverVersion}
}

// isValidID reports whether the given raw JSON is a string or an integer,
// the only types MCP allows for request IDs.
func isValidID(raw json.RawMessage) bool {
	if isJSONNull(raw) {
		return false
	}

	var str string
	if json.Unmarshal(raw, &str) == nil {
		return true
	}

	var num json.Number
	if raw[0] == '"' || json.Unmarshal(raw, &num) != nil {
		return false
	}

	_, err := num.Int64()

	return err == nil
}

func isJSONNull(raw json.RawMessage) bool {
	trimmed := bytes.TrimSpace(raw)

	return len(trimmed) == 0 || string(trimmed) == "null"
}

func contains(list []string, s string) bool {
	for _, item := range list {
		if item == s {
			return true
		}
	}

	return false
}
