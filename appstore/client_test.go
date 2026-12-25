package appstore_test

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"strings"
	"testing"
	"time"

	"github.com/linksort/linksort/appstore"
	"github.com/linksort/linksort/appstore/appstoretest"
)

const token = "7e3fb204-2d7d-4f0e-a5b1-3c2e8f1f8f11"

func newClient(t *testing.T, store *appstoretest.Store, env appstore.Environment) *appstore.Client {
	t.Helper()
	c, err := appstore.NewClient(store.ClientConfig(env), newVerifier(t, store.VerifierConfig()))
	if err != nil {
		t.Fatal(err)
	}

	return c
}

func TestClientSubscriptions(t *testing.T) {
	for _, env := range []appstore.Environment{appstore.Production, appstore.Sandbox} {
		store := appstoretest.New(t)
		sub := appstoretest.NewSubscription(env, "1000")
		sub.Status = appstore.StatusGracePeriod
		store.SetSubscription(sub)

		got, err := newClient(t, store, env).Subscriptions(t.Context(), "1000")
		if err != nil {
			t.Fatalf("%s: %v", env, err)
		}
		if len(got) != 1 || got[0].Status != appstore.StatusGracePeriod ||
			got[0].Transaction.Environment != env || got[0].RenewalInfo.OriginalTransactionID != "1000" {
			t.Errorf("%s: subscriptions = %+v", env, got)
		}
	}
}

func TestClientSubscriptionsRefuses(t *testing.T) {
	store := appstoretest.New(t)
	client := newClient(t, store, appstore.Production)

	store.SetSubscription(appstoretest.NewSubscription(appstore.Sandbox, "1"))
	_, err := client.Subscriptions(t.Context(), "1")
	checkErr(t, err, appstore.ErrWrongEnvironment, "")

	sub := appstoretest.NewSubscription(appstore.Production, "2")
	sub.Transaction.BundleID = "com.example.other"
	store.SetSubscription(sub)
	_, err = client.Subscriptions(t.Context(), "2")
	checkErr(t, err, appstore.ErrWrongApp, "")

	respond := func(appAppleID int, items string) {
		store.FailWith(func(w http.ResponseWriter, _ *http.Request) {
			fmt.Fprintf(w, `{"bundleId":%q,"appAppleId":%d,"environment":"Production","data":[{"lastTransactions":[%s]}]}`,
				appstoretest.BundleID, appAppleID, items)
		})
	}
	good := appstoretest.NewSubscription(appstore.Production, "3")
	item := func(id string) string {
		return fmt.Sprintf(`{"originalTransactionId":%q,"status":1,"signedTransactionInfo":%q,"signedRenewalInfo":%q}`,
			id, store.Chain.Sign(good.Transaction), store.Chain.Sign(good.RenewalInfo))
	}
	respond(1, "")
	_, err = client.Subscriptions(t.Context(), "3")
	checkErr(t, err, appstore.ErrWrongApp, "")
	respond(appstoretest.AppAppleID, item("4"))
	_, err = client.Subscriptions(t.Context(), "3")
	checkErr(t, err, appstore.ErrInvalidSignedData, "different subscription")
	respond(appstoretest.AppAppleID, `{"originalTransactionId":"3","status":1}`)
	_, err = client.Subscriptions(t.Context(), "3")
	checkErr(t, err, appstore.ErrInvalidSignedData, "no transaction")
	respond(appstoretest.AppAppleID, item("3"))
	if _, err = client.Subscriptions(t.Context(), "3"); err != nil {
		t.Errorf("good response: %v", err)
	}
}

func TestClientSetAppAccountToken(t *testing.T) {
	store := appstoretest.New(t)
	client := newClient(t, store, appstore.Production)
	store.SetSubscription(appstoretest.NewSubscription(appstore.Production, "1000"))

	if err := client.SetAppAccountToken(t.Context(), "1000", token); err != nil {
		t.Fatal(err)
	}
	if got := store.AppAccountToken("1000"); got != token {
		t.Errorf("token = %q, want %q", got, token)
	}
	if err := client.SetAppAccountToken(t.Context(), "1000", "not-a-uuid"); err == nil {
		t.Error("a token that isn't a UUID was accepted")
	}
}

func TestClientNotificationHistory(t *testing.T) {
	store := appstoretest.New(t)
	client := newClient(t, store, appstore.Production)
	verifier := newVerifier(t, store.VerifierConfig())
	sub := appstoretest.NewSubscription(appstore.Production, "1000")
	const total = 25
	for i := range total {
		store.Notify(fmt.Sprint("uuid-", i), "DID_RENEW", sub)
	}

	q := appstore.NotificationHistoryQuery{Start: time.Now().Add(-time.Hour), End: time.Now(), TransactionID: "1000"}
	seen, pages, next := 0, 0, ""
	for {
		page, err := client.NotificationHistory(t.Context(), q, next)
		if err != nil {
			t.Fatal(err)
		}
		pages++
		for _, signed := range page.SignedPayloads {
			n, err := verifier.Notification(signed)
			if err != nil {
				t.Fatal(err)
			}
			if want := fmt.Sprint("uuid-", seen); n.UUID != want {
				t.Errorf("UUID = %q, want %q", n.UUID, want)
			}
			seen++
		}
		if next = page.NextPage; next == "" {
			break
		}
	}
	if seen != total || pages != 2 {
		t.Errorf("got %d notifications on %d pages, want %d on 2", seen, pages, total)
	}

	store.FailWith(func(w http.ResponseWriter, _ *http.Request) { fmt.Fprint(w, `{"hasMore":true}`) })
	if _, err := client.NotificationHistory(t.Context(), q, ""); err == nil {
		t.Error("hasMore without a next page was accepted")
	}
}

func TestClientErrors(t *testing.T) {
	store := appstoretest.New(t)
	client := newClient(t, store, appstore.Production)
	retryAt := time.UnixMilli(1893456000000)

	tests := []struct {
		name                string
		respond             http.HandlerFunc
		want                appstore.APIError
		retryable, notFound bool
	}{
		{"unknown transaction", nil,
			appstore.APIError{HTTPStatus: 404, Code: 4040010, Message: "Transaction id not found."}, false, true},
		{"unknown for now",
			func(w http.ResponseWriter, _ *http.Request) { appstoretest.WriteError(w, 4040006, "Try again.") },
			appstore.APIError{HTTPStatus: 404, Code: 4040006, Message: "Try again."}, true, false},
		{"bad request",
			func(w http.ResponseWriter, _ *http.Request) { appstoretest.WriteError(w, 4000006, "Invalid.") },
			appstore.APIError{HTTPStatus: 400, Code: 4000006, Message: "Invalid."}, false, false},
		{"unauthorized",
			func(w http.ResponseWriter, _ *http.Request) { w.WriteHeader(401); fmt.Fprint(w, "Unauthenticated") },
			appstore.APIError{HTTPStatus: 401}, false, false},
		{"rate limited",
			func(w http.ResponseWriter, _ *http.Request) {
				w.Header().Set("Retry-After", "1893456000000")
				appstoretest.WriteError(w, 4290000, "Rate limit exceeded.")
			},
			appstore.APIError{HTTPStatus: 429, Code: 4290000, Message: "Rate limit exceeded.", RetryAfter: retryAt}, true, false},
		{"server error, not JSON",
			func(w http.ResponseWriter, _ *http.Request) { w.WriteHeader(503); fmt.Fprint(w, "<html>") },
			appstore.APIError{HTTPStatus: 503}, true, false},
		{"redirect",
			func(w http.ResponseWriter, r *http.Request) { http.Redirect(w, r, "/elsewhere", http.StatusFound) },
			appstore.APIError{HTTPStatus: 302}, false, false},
		{"long message",
			func(w http.ResponseWriter, _ *http.Request) {
				appstoretest.WriteError(w, 4000000, strings.Repeat("x", 5000))
			},
			appstore.APIError{HTTPStatus: 400, Code: 4000000, Message: strings.Repeat("x", 200)}, false, false},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			store.FailWith(tt.respond)
			_, err := client.Subscriptions(t.Context(), "404")
			var got *appstore.APIError
			if !errors.As(err, &got) {
				t.Fatalf("err = %v, want an APIError", err)
			}
			if *got != tt.want {
				t.Errorf("got %+v, want %+v", *got, tt.want)
			}
			if got.Retryable() != tt.retryable || got.NotFound() != tt.notFound {
				t.Errorf("Retryable = %t, NotFound = %t", got.Retryable(), got.NotFound())
			}
		})
	}
}

func TestClientTimeout(t *testing.T) {
	store := appstoretest.New(t)
	cfg := store.ClientConfig(appstore.Production)
	cfg.Timeout = 50 * time.Millisecond
	client, err := appstore.NewClient(cfg, newVerifier(t, store.VerifierConfig()))
	if err != nil {
		t.Fatal(err)
	}
	for name, h := range map[string]http.HandlerFunc{
		"no answer": func(_ http.ResponseWriter, r *http.Request) { <-r.Context().Done() },
		"stalled body": func(w http.ResponseWriter, r *http.Request) {
			fmt.Fprint(w, `{"data":`)
			_ = http.NewResponseController(w).Flush()
			<-r.Context().Done()
		},
	} {
		store.FailWith(h)
		_, err := client.Subscriptions(t.Context(), "987654")
		if !errors.Is(err, context.DeadlineExceeded) {
			t.Errorf("%s: err = %v, want DeadlineExceeded", name, err)
		} else if strings.Contains(err.Error(), "987654") {
			t.Errorf("%s: err = %v, which has the transaction ID", name, err)
		}
	}
}

func TestClientBadResponses(t *testing.T) {
	store := appstoretest.New(t)
	client := newClient(t, store, appstore.Production)
	for reason, h := range map[string]http.HandlerFunc{
		"can't be decoded": func(w http.ResponseWriter, _ *http.Request) { fmt.Fprint(w, "<html>") },
		"too large":        func(w http.ResponseWriter, _ *http.Request) { _, _ = w.Write(make([]byte, 8<<20+1)) },
	} {
		store.FailWith(h)
		if _, err := client.Subscriptions(t.Context(), "1"); err == nil || !strings.Contains(err.Error(), reason) {
			t.Errorf("err = %v, want one with %q", err, reason)
		}
	}
}

func TestClientChecksIDsBeforeSending(t *testing.T) {
	store := appstoretest.New(t)
	client := newClient(t, store, appstore.Production)
	store.FailWith(func(http.ResponseWriter, *http.Request) { t.Error("a request was sent") })

	for _, id := range []string{"", "../x", "1/2", "1?a=b", strings.Repeat("1", 65)} {
		if _, err := client.Subscriptions(t.Context(), id); err == nil {
			t.Errorf("Subscriptions(%q) succeeded", id)
		}
		if err := client.SetAppAccountToken(t.Context(), id, token); err == nil {
			t.Errorf("SetAppAccountToken(%q) succeeded", id)
		}
	}
}

func TestNewClientRefuses(t *testing.T) {
	store := appstoretest.New(t)
	sandboxOnly := store.VerifierConfig()
	sandboxOnly.Environments = []appstore.Environment{appstore.Sandbox}

	tests := []struct {
		name     string
		change   func(*appstore.ClientConfig)
		verifier appstore.VerifierConfig
		reason   string
	}{
		{"Xcode", func(c *appstore.ClientConfig) { c.Environment = appstore.Xcode }, store.VerifierConfig(), "no server"},
		{"environment the verifier refuses", func(*appstore.ClientConfig) {}, sandboxOnly, "doesn't accept"},
		{"no issuer", func(c *appstore.ClientConfig) { c.IssuerID = "" }, store.VerifierConfig(), "IssuerID"},
		{"no key", func(c *appstore.ClientConfig) { c.PrivateKey = nil }, store.VerifierConfig(), "isn't PEM"},
		{"bad key", func(c *appstore.ClientConfig) {
			c.PrivateKey = []byte("-----BEGIN PRIVATE KEY-----\nAAAA\n-----END PRIVATE KEY-----\n")
		}, store.VerifierConfig(), "PKCS #8"},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			cfg := store.ClientConfig(appstore.Production)
			tt.change(&cfg)
			_, err := appstore.NewClient(cfg, newVerifier(t, tt.verifier))
			if err == nil || !strings.Contains(err.Error(), tt.reason) {
				t.Errorf("err = %v, want one with %q", err, tt.reason)
			}
		})
	}
}

func TestClientTransactions(t *testing.T) {
	store := appstoretest.New(t)
	client := newClient(t, store, appstore.Production)
	const total = 25
	for i := range total {
		sub := appstoretest.NewSubscription(appstore.Production, "1000")
		sub.Transaction.TransactionID = fmt.Sprint(2000 + i)
		sub.Transaction.PurchaseDate.Time = sub.Transaction.PurchaseDate.AddDate(i-total, 0, 0)
		store.SetSubscription(sub)
	}

	got, err := client.Transactions(t.Context(), "1000")
	if err != nil {
		t.Fatal(err)
	}
	if len(got) != total {
		t.Fatalf("got %d transactions, want %d", len(got), total)
	}
	for i, tx := range got {
		if want := fmt.Sprint(2000 + total - 1 - i); tx.TransactionID != want {
			t.Errorf("transaction %d = %s, want %s", i, tx.TransactionID, want)
		}
	}

	if _, err := client.Transactions(t.Context(), "../1"); err == nil {
		t.Error("a bad ID was accepted")
	}

	respond := func(more bool, revision string, txs ...*appstore.Transaction) {
		signed := []string{}
		for _, tx := range txs {
			signed = append(signed, store.Chain.Sign(tx))
		}
		store.FailWith(func(w http.ResponseWriter, r *http.Request) {
			_ = json.NewEncoder(w).Encode(map[string]any{
				"bundleId": appstoretest.BundleID, "appAppleId": appstoretest.AppAppleID, "environment": "Production",
				"signedTransactions": signed, "hasMore": more && r.URL.Query().Get("revision") != "last", "revision": revision,
			})
		})
	}
	mine, other := *got[0], *got[0]
	other.OriginalTransactionID, other.TransactionID = "3000", "3000"

	// The same one twice, and one of another subscription.
	respond(true, "last", &mine, &other)
	if got, err := client.Transactions(t.Context(), "1000"); err != nil || len(got) != 1 {
		t.Errorf("got %d transactions and %v, want 1", len(got), err)
	}
	respond(true, "", &mine)
	if _, err := client.Transactions(t.Context(), "1000"); err == nil {
		t.Error("hasMore without a next page was accepted")
	}
	respond(true, "same", &mine)
	if _, err := client.Transactions(t.Context(), "1000"); err == nil {
		t.Error("a page that leads to itself was accepted")
	}
	store.FailWith(func(w http.ResponseWriter, _ *http.Request) {
		fmt.Fprint(w, `{"bundleId":"com.example.other","environment":"Production"}`)
	})
	_, err = client.Transactions(t.Context(), "1000")
	checkErr(t, err, appstore.ErrWrongApp, "")
	mine.Environment = appstore.Sandbox
	respond(false, "", &mine)
	_, err = client.Transactions(t.Context(), "1000")
	checkErr(t, err, appstore.ErrWrongEnvironment, "")
}
