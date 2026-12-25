package appstore

import (
	"bytes"
	"context"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/sha256"
	"crypto/x509"
	"encoding/base64"
	"encoding/json"
	"encoding/pem"
	"errors"
	"fmt"
	"io"
	"maps"
	"net/http"
	"net/url"
	"regexp"
	"slices"
	"strconv"
	"time"
)

const (
	productionURL = "https://api.storekit.apple.com"
	sandboxURL    = "https://api.storekit-sandbox.apple.com"

	defaultTimeout = 10 * time.Second
	// tokenLifetime is how long a request token is valid. Apple allows an hour,
	// but each request gets its own.
	tokenLifetime = 5 * time.Minute
	// maxResponseBytes fits the largest response, 20 notifications.
	maxResponseBytes = 8 << 20
	maxErrorMessage  = 200
)

var (
	transactionIDPattern = regexp.MustCompile(`^[0-9]{1,64}$`)
	uuidPattern          = regexp.MustCompile(`^[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}$`)
)

// ClientConfig configures a Client.
type ClientConfig struct {
	// Environment is Production or Sandbox. Each has its own server, which knows
	// only its own purchases, so a server that accepts both needs two clients.
	Environment Environment
	// IssuerID, KeyID and PrivateKey are an In-App Purchase key from App Store
	// Connect. PrivateKey is the contents of the .p8 file.
	IssuerID   string
	KeyID      string
	PrivateKey []byte
	// Timeout bounds each call. The default is 10 seconds.
	Timeout time.Duration
	// BaseURL overrides Apple's server, for tests.
	BaseURL string
}

// Client calls the App Store Server API. It doesn't retry; see
// APIError.Retryable.
type Client struct {
	cfg      ClientConfig
	key      *ecdsa.PrivateKey
	verifier *Verifier
	http     *http.Client
}

// NewClient returns a client for the app that verifier accepts data for.
func NewClient(cfg ClientConfig, verifier *Verifier) (*Client, error) {
	baseURL := ""
	switch cfg.Environment {
	case Production:
		baseURL = productionURL
	case Sandbox:
		baseURL = sandboxURL
	default:
		return nil, fmt.Errorf("appstore: there is no server for environment %q", cfg.Environment)
	}
	if !slices.Contains(verifier.cfg.Environments, cfg.Environment) {
		return nil, fmt.Errorf("appstore: the verifier doesn't accept %s", cfg.Environment)
	}
	if cfg.IssuerID == "" || cfg.KeyID == "" {
		return nil, errors.New("appstore: IssuerID and KeyID are required")
	}
	key, err := parsePrivateKey(cfg.PrivateKey)
	if err != nil {
		return nil, err
	}
	cfg.PrivateKey = nil
	if cfg.BaseURL == "" {
		cfg.BaseURL = baseURL
	}
	if cfg.Timeout <= 0 {
		cfg.Timeout = defaultTimeout
	}

	return &Client{
		cfg:      cfg,
		key:      key,
		verifier: verifier,
		http: &http.Client{
			// Apple doesn't redirect, and the token is for Apple only.
			CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse },
		},
	}, nil
}

func parsePrivateKey(p8 []byte) (*ecdsa.PrivateKey, error) {
	block, _ := pem.Decode(p8)
	if block == nil {
		return nil, errors.New("appstore: PrivateKey isn't PEM")
	}
	parsed, err := x509.ParsePKCS8PrivateKey(block.Bytes)
	if err != nil {
		return nil, errors.New("appstore: PrivateKey isn't a PKCS #8 key")
	}
	key, ok := parsed.(*ecdsa.PrivateKey)
	if !ok || key.Curve != elliptic.P256() {
		return nil, errors.New("appstore: PrivateKey isn't a P-256 key")
	}

	return key, nil
}

// Subscriptions returns the latest state of the customer's subscriptions, given
// the ID of any of their transactions. This is Apple's "Get All Subscription
// Statuses".
func (c *Client) Subscriptions(ctx context.Context, transactionID string) ([]Subscription, error) {
	if err := checkTransactionID(transactionID); err != nil {
		return nil, err
	}

	var res struct {
		appIdentity
		Data []struct {
			LastTransactions []struct {
				OriginalTransactionID string `json:"originalTransactionId"`
				Status                Status `json:"status"`
				SignedTransactionInfo string `json:"signedTransactionInfo"`
				SignedRenewalInfo     string `json:"signedRenewalInfo"`
			} `json:"lastTransactions"`
		} `json:"data"`
	}
	if err := c.do(ctx, http.MethodGet, "/inApps/v1/subscriptions/"+transactionID, nil, nil, &res); err != nil {
		return nil, err
	}
	if res.Environment != c.cfg.Environment {
		return nil, ErrWrongEnvironment
	}
	if err := c.verifier.checkApp(res.appIdentity, false); err != nil {
		return nil, err
	}

	var subs []Subscription
	for _, group := range res.Data {
		for _, last := range group.LastTransactions {
			t, r, err := c.verifier.pair(last.SignedTransactionInfo, last.SignedRenewalInfo, c.cfg.Environment)
			if err != nil {
				return nil, err
			}
			if t == nil || r == nil {
				return nil, invalid("a subscription has no transaction or renewal info")
			}
			if t.OriginalTransactionID != last.OriginalTransactionID {
				return nil, invalid("a status is for a different subscription than its transaction")
			}
			subs = append(subs, Subscription{Status: last.Status, Transaction: t, RenewalInfo: r})
		}
	}

	return subs, nil
}

// Transactions returns the purchase and the renewals of a subscription, latest
// first. This is Apple's "Get Transaction History", which is about everything
// that the customer bought.
func (c *Client) Transactions(ctx context.Context, originalTransactionID string) ([]*Transaction, error) {
	if err := checkTransactionID(originalTransactionID); err != nil {
		return nil, err
	}

	byID := map[string]*Transaction{}
	params := url.Values{"productType": {"AUTO_RENEWABLE"}}
	for {
		var res struct {
			appIdentity
			SignedTransactions []string `json:"signedTransactions"`
			HasMore            bool     `json:"hasMore"`
			Revision           string   `json:"revision"`
		}
		if err := c.do(ctx, http.MethodGet, "/inApps/v2/history/"+originalTransactionID, params, nil, &res); err != nil {
			return nil, err
		}
		if err := c.verifier.checkApp(res.appIdentity, false); err != nil {
			return nil, err
		}
		for _, signed := range res.SignedTransactions {
			t, _, err := c.verifier.pair(signed, "", c.cfg.Environment)
			if err != nil {
				return nil, err
			}
			// One that changes while we read comes again, on a later page.
			if t != nil && t.OriginalTransactionID == originalTransactionID {
				byID[t.TransactionID] = t
			}
		}
		if !res.HasMore {
			break
		}
		if res.Revision == "" || res.Revision == params.Get("revision") {
			return nil, errors.New("appstore: there are more transactions but no next page")
		}
		params.Set("revision", res.Revision)
	}

	return slices.SortedFunc(maps.Values(byID), func(a, b *Transaction) int {
		return b.PurchaseDate.Compare(a.PurchaseDate.Time)
	}), nil
}

// SetAppAccountToken replaces the UUID that ties a purchase to an account. It
// doesn't work on purchases that are shared by a family member.
func (c *Client) SetAppAccountToken(ctx context.Context, originalTransactionID, token string) error {
	if err := checkTransactionID(originalTransactionID); err != nil {
		return err
	}
	if !uuidPattern.MatchString(token) {
		return errors.New("appstore: the app account token isn't a UUID")
	}
	body := struct {
		AppAccountToken string `json:"appAccountToken"`
	}{token}

	return c.do(ctx, http.MethodPut, "/inApps/v1/transactions/"+originalTransactionID+"/appAccountToken", nil, body, nil)
}

// NotificationHistoryQuery selects past notifications. Apple keeps them for 180
// days, or 30 in the sandbox.
type NotificationHistoryQuery struct {
	Start, End time.Time
	// TransactionID limits the results to one customer. Optional.
	TransactionID string
	// OnlyFailures limits the results to notifications we haven't received.
	OnlyFailures bool
}

// NotificationPage is one page of past notifications.
type NotificationPage struct {
	// SignedPayloads haven't been verified: pass each to Verifier.Notification.
	// That way one that is refused doesn't hide the others.
	SignedPayloads []string
	// NextPage is empty on the last page.
	NextPage string
}

// NotificationHistory returns a page of past notifications. Pass an empty page
// for the first one, and then NextPage with the same query.
func (c *Client) NotificationHistory(ctx context.Context, q NotificationHistoryQuery, page string) (*NotificationPage, error) {
	if q.TransactionID != "" {
		if err := checkTransactionID(q.TransactionID); err != nil {
			return nil, err
		}
	}
	body := struct {
		StartDate     Time   `json:"startDate"`
		EndDate       Time   `json:"endDate"`
		TransactionID string `json:"transactionId,omitempty"`
		OnlyFailures  bool   `json:"onlyFailures,omitempty"`
	}{Time{q.Start}, Time{q.End}, q.TransactionID, q.OnlyFailures}
	params := url.Values{}
	if page != "" {
		params.Set("paginationToken", page)
	}

	var res struct {
		NotificationHistory []struct {
			SignedPayload string `json:"signedPayload"`
		} `json:"notificationHistory"`
		HasMore         bool   `json:"hasMore"`
		PaginationToken string `json:"paginationToken"`
	}
	if err := c.do(ctx, http.MethodPost, "/inApps/v1/notifications/history", params, body, &res); err != nil {
		return nil, err
	}

	p := new(NotificationPage)
	for _, item := range res.NotificationHistory {
		p.SignedPayloads = append(p.SignedPayloads, item.SignedPayload)
	}
	if res.HasMore {
		if res.PaginationToken == "" || res.PaginationToken == page {
			return nil, errors.New("appstore: there are more notifications but no next page")
		}
		p.NextPage = res.PaginationToken
	}

	return p, nil
}

// APIError is an error response from Apple.
type APIError struct {
	HTTPStatus int
	// Code is Apple's error code, or 0 if there was none:
	// https://developer.apple.com/documentation/appstoreserverapi/error-codes
	Code    int
	Message string
	// RetryAfter is when Apple will take requests again after a 429, if it said.
	RetryAfter time.Time
}

func (e *APIError) Error() string {
	return fmt.Sprintf("appstore: Apple answered %d (code %d, %q)", e.HTTPStatus, e.Code, e.Message)
}

// Retryable reports whether the same request may work later.
func (e *APIError) Retryable() bool {
	switch e.Code {
	case 4040002, 4040004, 4040006: // account, app or transaction not found, "try again"
		return true
	}

	return e.HTTPStatus == http.StatusTooManyRequests || e.HTTPStatus >= http.StatusInternalServerError
}

// NotFound reports whether Apple doesn't know the transaction, as when it was
// made in the other environment.
func (e *APIError) NotFound() bool {
	return e.Code == 4040005 || e.Code == 4040010
}

// do sends a request with an optional JSON body, and decodes the response into
// dst unless that is nil.
func (c *Client) do(ctx context.Context, method, path string, params url.Values, body, dst any) error {
	ctx, cancel := context.WithTimeout(ctx, c.cfg.Timeout)
	defer cancel()

	var reqBody io.Reader
	if body != nil {
		b, err := json.Marshal(body)
		if err != nil {
			return fmt.Errorf("appstore: encode request: %w", err)
		}
		reqBody = bytes.NewReader(b)
	}
	target := c.cfg.BaseURL + path
	if len(params) > 0 {
		target += "?" + params.Encode()
	}
	req, err := http.NewRequestWithContext(ctx, method, target, reqBody)
	if err != nil {
		return fmt.Errorf("appstore: build request: %w", err)
	}
	token, err := c.token()
	if err != nil {
		return err
	}
	req.Header.Set("Authorization", "Bearer "+token)
	req.Header.Set("Accept", "application/json")
	if body != nil {
		req.Header.Set("Content-Type", "application/json")
	}

	res, err := c.http.Do(req)
	if err != nil {
		// Leave out the URL, which has the customer's transaction ID.
		var uerr *url.Error
		if errors.As(err, &uerr) {
			err = uerr.Err
		}

		return fmt.Errorf("appstore: call Apple: %w", err)
	}
	defer res.Body.Close()

	raw, err := io.ReadAll(io.LimitReader(res.Body, maxResponseBytes+1))
	if res.StatusCode < 200 || res.StatusCode > 299 {
		// The status matters even if the body couldn't be read.
		return apiError(res, raw)
	}
	if err != nil {
		return fmt.Errorf("appstore: read response: %w", err)
	}
	if len(raw) > maxResponseBytes {
		return errors.New("appstore: the response is too large")
	}
	if dst != nil && json.Unmarshal(raw, dst) != nil {
		return errors.New("appstore: the response can't be decoded")
	}

	return nil
}

func apiError(res *http.Response, raw []byte) error {
	e := &APIError{HTTPStatus: res.StatusCode}
	var body struct {
		Code    int    `json:"errorCode"`
		Message string `json:"errorMessage"`
	}
	// The body isn't always JSON, for example when a proxy answers.
	if json.Unmarshal(raw, &body) == nil {
		e.Code = body.Code
		e.Message = body.Message[:min(len(body.Message), maxErrorMessage)]
	}
	// Apple sends a time in milliseconds, not the usual seconds to wait:
	// https://developer.apple.com/documentation/appstoreserverapi/identifying-rate-limits
	if ms, err := strconv.ParseInt(res.Header.Get("Retry-After"), 10, 64); err == nil {
		e.RetryAfter = time.UnixMilli(ms)
	}

	return e
}

// token returns a new token that authorizes one request:
// https://developer.apple.com/documentation/appstoreserverapi/generating-json-web-tokens-for-api-requests
func (c *Client) token() (string, error) {
	now := c.verifier.cfg.Now()
	header := map[string]string{"alg": "ES256", "kid": c.cfg.KeyID, "typ": "JWT"}
	claims := map[string]any{
		"iss": c.cfg.IssuerID,
		"iat": now.Unix(),
		"exp": now.Add(tokenLifetime).Unix(),
		"aud": "appstoreconnect-v1",
		"bid": c.verifier.cfg.BundleID,
	}

	return SignES256(c.key, header, claims)
}

// SignES256 returns a JWS in compact form.
func SignES256(key *ecdsa.PrivateKey, header, payload any) (string, error) {
	h, err := json.Marshal(header)
	if err != nil {
		return "", fmt.Errorf("appstore: encode header: %w", err)
	}
	p, err := json.Marshal(payload)
	if err != nil {
		return "", fmt.Errorf("appstore: encode payload: %w", err)
	}
	input := base64.RawURLEncoding.EncodeToString(h) + "." + base64.RawURLEncoding.EncodeToString(p)
	hash := sha256.Sum256([]byte(input))
	r, s, err := ecdsa.Sign(rand.Reader, key, hash[:])
	if err != nil {
		return "", fmt.Errorf("appstore: sign: %w", err)
	}
	sig := make([]byte, 64)
	r.FillBytes(sig[:32])
	s.FillBytes(sig[32:])

	return input + "." + base64.RawURLEncoding.EncodeToString(sig), nil
}

func checkTransactionID(id string) error {
	if !transactionIDPattern.MatchString(id) {
		return errors.New("appstore: not a transaction ID")
	}

	return nil
}
