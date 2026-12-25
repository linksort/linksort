package main

import (
	"context"
	"encoding/pem"
	"maps"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"testing"

	"go.mongodb.org/mongo-driver/mongo"
	"go.mongodb.org/mongo-driver/mongo/options"

	"github.com/linksort/linksort/appstore"
	"github.com/linksort/linksort/appstore/appstoretest"
)

// appStoreEnv returns a complete setup for production, with changes. An empty
// value leaves a setting out.
func appStoreEnv(store *appstoretest.Store, changes map[string]string) map[string]string {
	client := store.ClientConfig(appstore.Production)
	env := stripeEnv("true")
	maps.Copy(env, map[string]string{
		"APPLE_BUNDLE_ID":       appstoretest.BundleID,
		"APPLE_APP_ID":          strconv.Itoa(appstoretest.AppAppleID),
		"APPLE_PRODUCT_IDS":     appstoretest.ProductID + ", com.example.app.former",
		"APPLE_IAP_ISSUER_ID":   client.IssuerID,
		"APPLE_IAP_KEY_ID":      client.KeyID,
		"APPLE_IAP_PRIVATE_KEY": strings.ReplaceAll(string(client.PrivateKey), "\n", `\n`),
		"APPLE_ACCEPT_SANDBOX":  "false",
	})
	maps.Copy(env, changes)

	return env
}

func TestAppStoreConfig(t *testing.T) {
	store := appstoretest.New(t)
	// Never connected: the config only takes a collection handle from it.
	client, err := mongo.NewClient(options.Client().ApplyURI("mongodb://127.0.0.1:1"))
	if err != nil {
		t.Fatal(err)
	}

	t.Run("off", func(t *testing.T) {
		cfg, err := billingConfig(envOf(stripeEnv("true")), true, "8080", nil, client)
		if err != nil || cfg.Provider == nil || cfg.AppStore != nil {
			t.Errorf("want billing on and the App Store off, got %+v, %v", cfg, err)
		}
	})

	certFile := filepath.Join(t.TempDir(), "root.pem")
	cert := pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: store.Chain.Root().Raw})
	if err := os.WriteFile(certFile, cert, 0o600); err != nil {
		t.Fatal(err)
	}
	test := map[string]string{"APPLE_TEST_CERTIFICATE_FILE": certFile, "APPLE_TEST_API_URL": store.URL}

	for _, sandbox := range []bool{false, true} {
		t.Run("sandbox "+strconv.FormatBool(sandbox), func(t *testing.T) {
			changes := map[string]string{"APPLE_ACCEPT_SANDBOX": strconv.FormatBool(sandbox)}
			sub := appstoretest.NewSubscription(appstore.Sandbox, "1")
			former := appstoretest.NewSubscription(appstore.Production, "2")
			former.Transaction.ProductID = "com.example.app.former"
			former.RenewalInfo.ProductID = "com.example.app.former"
			store.SetSubscription(former)

			cfg, err := billingConfig(envOf(appStoreEnv(store, changes)), true, "8080", nil, client)
			if err != nil {
				t.Fatal(err)
			}
			if cfg.AppStore.ProductID != appstoretest.ProductID {
				t.Errorf("the first product is on sale, got %q", cfg.AppStore.ProductID)
			}
			if _, ok := cfg.AppStore.Clients[appstore.Sandbox]; ok != sandbox {
				t.Errorf("sandbox client: got %t", ok)
			}
			// Production trusts Apple only.
			if _, err := cfg.AppStore.Verifier.Transaction(store.Chain.Sign(former.Transaction)); err == nil {
				t.Error("production accepted a test certificate")
			}

			maps.Copy(changes, test)
			cfg, err = billingConfig(envOf(appStoreEnv(store, changes)), false, "8080", nil, client)
			if err != nil {
				t.Fatal(err)
			}
			if _, err := cfg.AppStore.Verifier.Transaction(store.Chain.Sign(sub.Transaction)); (err == nil) != sandbox {
				t.Errorf("sandbox purchase: got error %v", err)
			}
			if _, err := cfg.AppStore.Clients[appstore.Production].Subscriptions(context.Background(), "2"); err != nil {
				t.Errorf("former product through the test server: %v", err)
			}
		})
	}
}

func TestAppStoreConfigErrors(t *testing.T) {
	store := appstoretest.New(t)

	for _, tt := range []struct {
		Name    string
		Changes map[string]string
		IsProd  bool
		Want    string
	}{
		{"partial", map[string]string{"APPLE_BUNDLE_ID": "", "APPLE_IAP_KEY_ID": " "}, true, "need APPLE_BUNDLE_ID, APPLE_IAP_KEY_ID"},
		{"sandbox not decided", map[string]string{"APPLE_ACCEPT_SANDBOX": ""}, true, "need APPLE_ACCEPT_SANDBOX"},
		{"sandbox unclear", map[string]string{"APPLE_ACCEPT_SANDBOX": "yes"}, true, "must be true or false"},
		{"app ID", map[string]string{"APPLE_APP_ID": "com.example.app"}, true, "must be a number"},
		{"negative app ID", map[string]string{"APPLE_APP_ID": "-1"}, true, "must be a number"},
		{"empty product", map[string]string{"APPLE_PRODUCT_IDS": "a,,b"}, true, "empty product ID"},
		{"key", map[string]string{"APPLE_IAP_PRIVATE_KEY": "SECRET"}, true, "APPLE_IAP_PRIVATE_KEY"},
		{"no provider", map[string]string{"STRIPE_SECRET_KEY": ""}, true, "need a BILLING_PROVIDER"},
		{"test certificate in production", map[string]string{"APPLE_TEST_CERTIFICATE_FILE": "x"}, true, "not allowed when PRODUCTION=1"},
		{"test server in production", map[string]string{"APPLE_TEST_API_URL": "http://x"}, true, "not allowed when PRODUCTION=1"},
		{"test certificate missing", map[string]string{"APPLE_TEST_CERTIFICATE_FILE": "/nonexistent"}, false, "APPLE_TEST_CERTIFICATE_FILE"},
	} {
		t.Run(tt.Name, func(t *testing.T) {
			cfg, err := billingConfig(envOf(appStoreEnv(store, tt.Changes)), tt.IsProd, "8080", nil, nil)
			if err == nil || !strings.Contains(err.Error(), tt.Want) {
				t.Fatalf("want error containing %q, got %v", tt.Want, err)
			}
			if strings.Contains(err.Error(), "SECRET") {
				t.Error("the error shows the key")
			}
			if cfg.Provider != nil || cfg.AppStore != nil {
				t.Error("nothing may be returned with an error")
			}
		})
	}
}
