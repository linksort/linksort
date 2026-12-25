// Package appstoretest is a fake App Store for tests. It signs data with its
// own certificates, which look like Apple's, and serves the parts of the App
// Store Server API that package appstore uses.
package appstoretest

import (
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/sha256"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/asn1"
	"encoding/base64"
	"encoding/json"
	"encoding/pem"
	"math/big"
	"net/http"
	"net/http/httptest"
	"slices"
	"strconv"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/linksort/linksort/appstore"
)

// The app that the fake App Store sells for.
const (
	BundleID   = "com.example.app"
	AppAppleID = 1234567890
	ProductID  = "com.example.app.yearly"

	issuerID = "test-issuer"
	keyID    = "TESTKEY"
	pageSize = 20
)

// Store is a fake App Store. It is safe for concurrent use.
type Store struct {
	// Chain signs everything the store sends.
	Chain *Chain
	// URL is where the fake API is served, for both environments.
	URL string

	t      testing.TB
	apiKey *ecdsa.PrivateKey

	mu            sync.Mutex
	subscriptions map[string]appstore.Subscription   // by original transaction ID
	transactions  map[string][]*appstore.Transaction // likewise, oldest first
	notifications []string
	fail          http.HandlerFunc
}

// New starts a fake App Store that is shut down when the test ends.
func New(t testing.TB) *Store {
	t.Helper()
	s := &Store{
		Chain:         NewChain(t, nil),
		t:             t,
		apiKey:        newKey(t, elliptic.P256()),
		subscriptions: map[string]appstore.Subscription{},
		transactions:  map[string][]*appstore.Transaction{},
	}

	mux := http.NewServeMux()
	mux.HandleFunc("GET /inApps/v1/subscriptions/{id}", s.getSubscriptions)
	mux.HandleFunc("GET /inApps/v2/history/{id}", s.getHistory)
	mux.HandleFunc("PUT /inApps/v1/transactions/{id}/appAccountToken", s.putAppAccountToken)
	mux.HandleFunc("POST /inApps/v1/notifications/history", s.postNotificationHistory)
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		s.mu.Lock()
		fail := s.fail
		s.mu.Unlock()
		switch {
		case fail != nil:
			fail(w, r)
		case !s.authorized(r):
			w.WriteHeader(http.StatusUnauthorized) // Apple sends no JSON here
		default:
			mux.ServeHTTP(w, r)
		}
	}))
	t.Cleanup(srv.Close)
	s.URL = srv.URL

	return s
}

// VerifierConfig accepts what this store signs, in both environments.
func (s *Store) VerifierConfig() appstore.VerifierConfig {
	return appstore.VerifierConfig{
		BundleID:         BundleID,
		AppAppleID:       AppAppleID,
		ProductIDs:       []string{ProductID},
		Environments:     []appstore.Environment{appstore.Production, appstore.Sandbox},
		NonProduction:    true,
		TestCertificates: []*x509.Certificate{s.Chain.Root()},
	}
}

// ClientConfig connects to this store.
func (s *Store) ClientConfig(env appstore.Environment) appstore.ClientConfig {
	der, err := x509.MarshalPKCS8PrivateKey(s.apiKey)
	if err != nil {
		s.t.Fatal(err)
	}

	return appstore.ClientConfig{
		Environment: env,
		IssuerID:    issuerID,
		KeyID:       keyID,
		PrivateKey:  pem.EncodeToMemory(&pem.Block{Type: "PRIVATE KEY", Bytes: der}),
		BaseURL:     s.URL,
	}
}

// NewSubscription returns an active subscription that renews in a year. Change
// it as needed and pass it to SetSubscription.
func NewSubscription(env appstore.Environment, originalTransactionID string) appstore.Subscription {
	now := time.Now().Truncate(time.Millisecond)
	end := appstore.Time{Time: now.AddDate(1, 0, 0)}
	start := appstore.Time{Time: now.Add(-time.Minute)}

	return appstore.Subscription{
		Status: appstore.StatusActive,
		Transaction: &appstore.Transaction{
			TransactionID:         originalTransactionID,
			OriginalTransactionID: originalTransactionID,
			BundleID:              BundleID,
			ProductID:             ProductID,
			Environment:           env,
			OwnershipType:         "PURCHASED",
			Reason:                "PURCHASE",
			PurchaseDate:          start,
			OriginalPurchaseDate:  start,
			ExpiresDate:           end,
			SignedDate:            appstore.Time{Time: now},
		},
		RenewalInfo: &appstore.RenewalInfo{
			OriginalTransactionID: originalTransactionID,
			ProductID:             ProductID,
			AutoRenewProductID:    ProductID,
			Environment:           env,
			AutoRenewStatus:       1,
			RenewalDate:           end,
			SignedDate:            appstore.Time{Time: now},
		},
	}
}

// SetSubscription adds or replaces a subscription. If its transaction has a new
// ID, the ones before stay in the history.
func (s *Store) SetSubscription(sub appstore.Subscription) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.set(sub)
}

func (s *Store) set(sub appstore.Subscription) {
	t := sub.Transaction
	id := t.OriginalTransactionID
	s.subscriptions[id] = sub
	s.transactions[id] = append(slices.DeleteFunc(s.transactions[id], func(old *appstore.Transaction) bool {
		return old.TransactionID == t.TransactionID
	}), t)
}

// AppAccountToken returns the token on a subscription.
func (s *Store) AppAccountToken(originalTransactionID string) string {
	s.mu.Lock()
	defer s.mu.Unlock()
	if sub, ok := s.subscriptions[originalTransactionID]; ok {
		return sub.Transaction.AppAccountToken
	}

	return ""
}

// Notify returns the signedPayload of a notification about a subscription, and
// adds it to the history.
func (s *Store) Notify(uuid, kind string, sub appstore.Subscription) string {
	data := map[string]any{
		"bundleId":              sub.Transaction.BundleID,
		"environment":           sub.Transaction.Environment,
		"status":                sub.Status,
		"signedTransactionInfo": s.Chain.Sign(sub.Transaction),
		"signedRenewalInfo":     s.Chain.Sign(sub.RenewalInfo),
	}
	if sub.Transaction.Environment == appstore.Production {
		data["appAppleId"] = AppAppleID
	}
	signed := s.Chain.Sign(map[string]any{
		"notificationUUID": uuid,
		"notificationType": kind,
		"version":          "2.0",
		"signedDate":       time.Now().UnixMilli(),
		"data":             data,
	})

	s.mu.Lock()
	defer s.mu.Unlock()
	s.notifications = append(s.notifications, signed)

	return signed
}

// FailWith answers every request with h until it is called with nil.
func (s *Store) FailWith(h http.HandlerFunc) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.fail = h
}

// WriteError answers with an error in Apple's format.
func WriteError(w http.ResponseWriter, code int, message string) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(code / 10000) // Apple's codes start with the HTTP status.
	_ = json.NewEncoder(w).Encode(map[string]any{"errorCode": code, "errorMessage": message})
}

func (s *Store) getSubscriptions(w http.ResponseWriter, r *http.Request) {
	s.mu.Lock()
	defer s.mu.Unlock()
	sub, ok := s.subscriptions[r.PathValue("id")]
	if !ok {
		WriteError(w, 4040010, "Transaction id not found.")
		return
	}
	res := map[string]any{
		"bundleId":    sub.Transaction.BundleID,
		"environment": sub.Transaction.Environment,
		"data": []any{map[string]any{
			"subscriptionGroupIdentifier": "1",
			"lastTransactions": []any{map[string]any{
				"originalTransactionId": sub.Transaction.OriginalTransactionID,
				"status":                sub.Status,
				"signedTransactionInfo": s.Chain.Sign(sub.Transaction),
				"signedRenewalInfo":     s.Chain.Sign(sub.RenewalInfo),
			}},
		}},
	}
	if sub.Transaction.Environment == appstore.Production {
		res["appAppleId"] = AppAppleID
	}
	_ = json.NewEncoder(w).Encode(res)
}

func (s *Store) putAppAccountToken(w http.ResponseWriter, r *http.Request) {
	var body struct {
		AppAccountToken string `json:"appAccountToken"`
	}
	if json.NewDecoder(r.Body).Decode(&body) != nil || body.AppAccountToken == "" {
		WriteError(w, 4000183, "Invalid app account token.")
		return
	}

	s.mu.Lock()
	defer s.mu.Unlock()
	sub, ok := s.subscriptions[r.PathValue("id")]
	if !ok {
		WriteError(w, 4040010, "Transaction id not found.")
		return
	}
	t := *sub.Transaction
	t.AppAccountToken = body.AppAccountToken
	sub.Transaction = &t
	s.set(sub)
}

func (s *Store) getHistory(w http.ResponseWriter, r *http.Request) {
	s.mu.Lock()
	defer s.mu.Unlock()
	all := s.transactions[r.PathValue("id")]
	if len(all) == 0 {
		WriteError(w, 4040010, "Transaction id not found.")
		return
	}
	start := 0
	if revision := r.URL.Query().Get("revision"); revision != "" {
		var err error
		if start, err = strconv.Atoi(revision); err != nil || start < 0 || start > len(all) {
			WriteError(w, 4000005, "Invalid request revision.")
			return
		}
	}
	end := min(start+pageSize, len(all))
	signed := []string{}
	for _, t := range all[start:end] {
		signed = append(signed, s.Chain.Sign(t))
	}
	res := map[string]any{
		"bundleId":           all[0].BundleID,
		"environment":        all[0].Environment,
		"signedTransactions": signed,
		"hasMore":            end < len(all),
		"revision":           strconv.Itoa(end),
	}
	if all[0].Environment == appstore.Production {
		res["appAppleId"] = AppAppleID
	}
	_ = json.NewEncoder(w).Encode(res)
}

// postNotificationHistory ignores the filters in the request, except that the
// dates must be there.
func (s *Store) postNotificationHistory(w http.ResponseWriter, r *http.Request) {
	var body struct {
		StartDate int64 `json:"startDate"`
		EndDate   int64 `json:"endDate"`
	}
	if json.NewDecoder(r.Body).Decode(&body) != nil || body.StartDate <= 0 {
		WriteError(w, 4000015, "Invalid start date.")
		return
	}
	if body.EndDate <= body.StartDate {
		WriteError(w, 4000013, "Start date is after end date.")
		return
	}

	s.mu.Lock()
	defer s.mu.Unlock()
	start := 0
	if token := r.URL.Query().Get("paginationToken"); token != "" {
		var err error
		if start, err = strconv.Atoi(token); err != nil || start < 0 || start > len(s.notifications) {
			WriteError(w, 4000014, "Invalid pagination token.")
			return
		}
	}
	end := min(start+pageSize, len(s.notifications))
	items := []any{}
	for _, signed := range s.notifications[start:end] {
		items = append(items, map[string]any{"signedPayload": signed})
	}
	_ = json.NewEncoder(w).Encode(map[string]any{
		"notificationHistory": items,
		"hasMore":             end < len(s.notifications),
		"paginationToken":     strconv.Itoa(end),
	})
}

// authorized checks the request's token the way Apple documents it.
func (s *Store) authorized(r *http.Request) bool {
	token, ok := strings.CutPrefix(r.Header.Get("Authorization"), "Bearer ")
	parts := strings.Split(token, ".")
	if !ok || len(parts) != 3 {
		return false
	}
	var raw [3][]byte
	for i, part := range parts {
		var err error
		if raw[i], err = base64.RawURLEncoding.DecodeString(part); err != nil {
			return false
		}
	}
	var header struct{ Alg, Kid, Typ string }
	var claims struct {
		Iss, Aud, Bid string
		Iat, Exp      int64
	}
	if json.Unmarshal(raw[0], &header) != nil || json.Unmarshal(raw[1], &claims) != nil || len(raw[2]) != 64 {
		return false
	}
	hash := sha256.Sum256([]byte(parts[0] + "." + parts[1]))
	now := time.Now().Unix()

	return header.Alg == "ES256" && header.Kid == keyID && header.Typ == "JWT" &&
		claims.Iss == issuerID && claims.Aud == "appstoreconnect-v1" && claims.Bid == BundleID &&
		claims.Iat <= now && claims.Exp > now && claims.Exp-claims.Iat <= 3600 &&
		ecdsa.Verify(&s.apiKey.PublicKey, hash[:], new(big.Int).SetBytes(raw[2][:32]), new(big.Int).SetBytes(raw[2][32:]))
}

// Chain is a signing certificate, an intermediate and a root, with the key of
// the first.
type Chain struct {
	Certs []*x509.Certificate
	Key   *ecdsa.PrivateKey

	t testing.TB
}

// NewChain returns a chain like Apple's. If change isn't nil, it can alter the
// signing certificate and the intermediate before they are signed.
func NewChain(t testing.TB, change func(leaf, intermediate *x509.Certificate)) *Chain {
	t.Helper()
	now := time.Now()
	template := func(serial int64, name string) *x509.Certificate {
		return &x509.Certificate{
			SerialNumber:          big.NewInt(serial),
			Subject:               pkix.Name{CommonName: name},
			NotBefore:             now.AddDate(-1, 0, 0),
			NotAfter:              now.AddDate(1, 0, 0),
			BasicConstraintsValid: true,
		}
	}
	marker := func(last ...int) []pkix.Extension {
		return []pkix.Extension{{
			Id:    append(asn1.ObjectIdentifier{1, 2, 840, 113635, 100, 6}, last...),
			Value: asn1.NullBytes,
		}}
	}

	root := template(1, "Fake Apple Root CA")
	root.IsCA = true
	root.KeyUsage = x509.KeyUsageCertSign
	intermediate := template(2, "Fake Apple Intermediate CA")
	intermediate.IsCA = true
	intermediate.KeyUsage = x509.KeyUsageCertSign
	intermediate.ExtraExtensions = marker(2, 1)
	leaf := template(3, "Fake App Store Receipt Signing")
	leaf.KeyUsage = x509.KeyUsageDigitalSignature
	leaf.ExtraExtensions = marker(11, 1)
	if change != nil {
		change(leaf, intermediate)
	}

	rootKey, intermediateKey := newKey(t, elliptic.P384()), newKey(t, elliptic.P384())
	c := &Chain{Key: newKey(t, elliptic.P256()), t: t}
	root = createCert(t, root, root, &rootKey.PublicKey, rootKey)
	intermediate = createCert(t, intermediate, root, &intermediateKey.PublicKey, rootKey)
	leaf = createCert(t, leaf, intermediate, &c.Key.PublicKey, intermediateKey)
	c.Certs = []*x509.Certificate{leaf, intermediate, root}

	return c
}

// Root returns the root certificate.
func (c *Chain) Root() *x509.Certificate { return c.Certs[len(c.Certs)-1] }

// Sign signs payload, which is encoded as JSON, the way the App Store does.
func (c *Chain) Sign(payload any) string {
	return c.SignWithHeader(payload, nil)
}

// SignWithHeader is like Sign, but replaces or adds the given header fields.
func (c *Chain) SignWithHeader(payload any, fields map[string]any) string {
	header := map[string]any{"alg": "ES256", "x5c": EncodeCerts(c.Certs...)}
	for k, v := range fields {
		header[k] = v
	}
	signed, err := appstore.SignES256(c.Key, header, payload)
	if err != nil {
		// Not Fatal: this also runs in the fake API's goroutines.
		c.t.Errorf("appstoretest: %v", err)
	}

	return signed
}

// EncodeCerts returns the value of an x5c header.
func EncodeCerts(certs ...*x509.Certificate) []string {
	x5c := make([]string, len(certs))
	for i, cert := range certs {
		x5c[i] = base64.StdEncoding.EncodeToString(cert.Raw)
	}

	return x5c
}

func newKey(t testing.TB, curve elliptic.Curve) *ecdsa.PrivateKey {
	t.Helper()
	key, err := ecdsa.GenerateKey(curve, rand.Reader)
	if err != nil {
		t.Fatal(err)
	}

	return key
}

func createCert(t testing.TB, template, parent *x509.Certificate, pub *ecdsa.PublicKey, signer *ecdsa.PrivateKey) *x509.Certificate {
	t.Helper()
	der, err := x509.CreateCertificate(rand.Reader, template, parent, pub, signer)
	if err != nil {
		t.Fatal(err)
	}
	cert, err := x509.ParseCertificate(der)
	if err != nil {
		t.Fatal(err)
	}

	return cert
}
