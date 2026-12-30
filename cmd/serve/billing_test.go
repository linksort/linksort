package main

import (
	"context"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/stripe/stripe-go/v87"
	"go.mongodb.org/mongo-driver/mongo"
	"go.mongodb.org/mongo-driver/mongo/options"

	"github.com/linksort/linksort/billing"
)

func envOf(m map[string]string) func(string, string) string {
	return func(name, fallback string) string {
		if v, ok := m[name]; ok {
			return v
		}

		return fallback
	}
}

func stripeEnv(managedPayments string) map[string]string {
	return map[string]string{
		"STRIPE_SECRET_KEY": "sk_x", "STRIPE_WEBHOOK_SECRET": "whsec_x", "STRIPE_PRICE_ID": "price_x",
		"STRIPE_MANAGED_PAYMENTS": managedPayments,
	}
}

func TestBillingConfigOff(t *testing.T) {
	for _, env := range []map[string]string{
		{},
		{"STRIPE_WEBHOOK_SECRET": "whsec_x", "STRIPE_PRICE_ID": "price_x"},
		{"BILLING_GRANDFATHER_BEFORE": "2025-01-01T00:00:00Z"},
	} {
		cfg, err := billingConfig(envOf(env), true, "8080", nil, nil)
		if err != nil || cfg.Provider != nil {
			t.Errorf("%v: want billing off, got %v, %v", env, cfg.Provider, err)
		}
	}
}

func TestBillingConfigErrors(t *testing.T) {
	tests := []struct {
		Name   string
		Env    map[string]string
		IsProd bool
		Want   string
	}{
		{"fake in production", map[string]string{"BILLING_PROVIDER": "fake"}, true, "not allowed when PRODUCTION=1"},
		{"fake in production, any case", map[string]string{"BILLING_PROVIDER": " Fake "}, true, "not allowed when PRODUCTION=1"},
		{"unknown provider", map[string]string{"BILLING_PROVIDER": "paypal"}, false, "unknown BILLING_PROVIDER"},
		{"stripe without anything", map[string]string{"BILLING_PROVIDER": "stripe"}, true, "STRIPE_PRICE_ID"},
		{"secret key implies stripe", map[string]string{"STRIPE_SECRET_KEY": "sk_x"}, true, "STRIPE_WEBHOOK_SECRET"},
		{"stripe without managed payments", stripeEnv(""), true, "needs STRIPE_MANAGED_PAYMENTS"},
		{"bad managed payments", stripeEnv("yes"), true, "must be true or false"},
		{"bad trial date", map[string]string{"BILLING_PROVIDER": "fake", "BILLING_TRIAL_FROM": "2025-01-01"}, false, "BILLING_TRIAL_FROM must be RFC 3339"},
		{"bad grandfather date", map[string]string{"BILLING_PROVIDER": "fake", "BILLING_GRANDFATHER_BEFORE": "2025-01-01"}, false, "RFC 3339"},
	}

	for _, tt := range tests {
		t.Run(tt.Name, func(t *testing.T) {
			cfg, err := billingConfig(envOf(tt.Env), tt.IsProd, "8080", nil, nil)
			if err == nil || !strings.Contains(err.Error(), tt.Want) {
				t.Errorf("want error containing %q, got %v", tt.Want, err)
			}

			if cfg.Provider != nil {
				t.Error("no provider may be returned with an error")
			}
		})
	}
}

// unconnectedMongo never connects: the config only takes a collection handle
// from it.
func unconnectedMongo(t *testing.T) *mongo.Client {
	t.Helper()

	client, err := mongo.NewClient(options.Client().ApplyURI("mongodb://127.0.0.1:1"))
	if err != nil {
		t.Fatal(err)
	}

	return client
}

func TestBillingConfigDates(t *testing.T) {
	cfg, err := billingConfig(envOf(map[string]string{
		"BILLING_PROVIDER":           "fake",
		"BILLING_GRANDFATHER_BEFORE": "2025-01-01T00:00:00Z",
		"BILLING_TRIAL_FROM":         "2026-02-03T00:00:00Z",
	}), false, "8080", nil, unconnectedMongo(t))
	if err != nil {
		t.Fatal(err)
	}

	if got := cfg.GrandfatherBefore.Format(time.RFC3339); got != "2025-01-01T00:00:00Z" {
		t.Errorf("GrandfatherBefore = %s", got)
	}

	if got := cfg.TrialFrom.Format(time.RFC3339); got != "2026-02-03T00:00:00Z" {
		t.Errorf("TrialFrom = %s", got)
	}
}

// The setting decides who sells the subscription and whether tax is added,
// so follow it from the environment to the request that Stripe receives.
func TestBillingConfigManagedPayments(t *testing.T) {
	var body string
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		b, _ := io.ReadAll(r.Body)
		body = string(b)
		_, _ = w.Write([]byte(`{"id": "x", "url": "https://checkout.example.com"}`))
	}))
	defer srv.Close()

	old := stripe.GetBackend(stripe.APIBackend)
	defer stripe.SetBackend(stripe.APIBackend, old)
	stripe.SetBackend(stripe.APIBackend, stripe.GetBackendWithConfig(stripe.APIBackend, &stripe.BackendConfig{
		URL: stripe.String(srv.URL),
	}))

	client := unconnectedMongo(t)

	for env, want := range map[string]string{"true": "true", "false": "false", " True ": "true"} {
		cfg, err := billingConfig(envOf(stripeEnv(env)), true, "8080", nil, client)
		if err != nil {
			t.Fatal(err)
		}

		if _, err := cfg.Provider.CreateCheckoutSession(context.Background(), &billing.CheckoutParams{CustomerID: "cus_x"}); err != nil {
			t.Fatal(err)
		}

		if !strings.Contains(body, "managed_payments[enabled]="+want) {
			t.Errorf("%q: want %s in the request, got %s", env, want, body)
		}
	}
}
