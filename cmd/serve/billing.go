package main

import (
	"context"
	"fmt"
	"strings"
	"time"

	"go.mongodb.org/mongo-driver/mongo"

	"github.com/linksort/linksort/billing"
	"github.com/linksort/linksort/db"
	"github.com/linksort/linksort/handler"
)

// billingConfig reads the billing environment variables:
//
//	BILLING_PROVIDER            stripe, fake, or unset (stripe if STRIPE_SECRET_KEY is set, else off)
//	STRIPE_SECRET_KEY           Stripe secret (or restricted) API key
//	STRIPE_WEBHOOK_SECRET       signing secret of the webhook endpoint (whsec_...)
//	STRIPE_PRICE_ID             the recurring Price of Linksort Plus (price_...)
//	STRIPE_MANAGED_PAYMENTS     true or false: sell through Stripe Managed Payments
//	BILLING_GRANDFATHER_BEFORE  RFC 3339 instant; accounts created before it keep every feature
//	BILLING_TRIAL_FROM          RFC 3339 instant; accounts created from then on get a free trial
//	APP_URL                     where Stripe redirects back to (default https://linksort.com,
//	                            or http://localhost:$PORT in development)
//
// It returns the zero config (billing off) when no provider is configured
// and an error for any inconsistent setting, so that a typo stops the
// server instead of silently giving away or taking away features.
func billingConfig(getenv func(string, string) string, isProd bool, port string, uc *db.UserStore, client *mongo.Client) (handler.BillingConfig, error) {
	var cfg handler.BillingConfig

	provider := strings.ToLower(strings.TrimSpace(getenv("BILLING_PROVIDER", "")))
	secretKey := getenv("STRIPE_SECRET_KEY", "")
	webhookSecret := getenv("STRIPE_WEBHOOK_SECRET", "")
	priceID := getenv("STRIPE_PRICE_ID", "")
	managedPayments := strings.ToLower(strings.TrimSpace(getenv("STRIPE_MANAGED_PAYMENTS", "")))

	if provider == "" && secretKey != "" {
		provider = "stripe"
	}

	appStore, err := appStoreConfig(getenv, isProd)
	if err != nil {
		return cfg, err
	}

	switch provider {
	case "":
		if appStore != nil {
			return cfg, fmt.Errorf("billing: App Store purchases need a BILLING_PROVIDER")
		}

		return cfg, nil
	case "stripe":
		var missing []string
		for _, v := range [][2]string{
			{"STRIPE_SECRET_KEY", secretKey},
			{"STRIPE_WEBHOOK_SECRET", webhookSecret},
			{"STRIPE_PRICE_ID", priceID},
			{"STRIPE_MANAGED_PAYMENTS", managedPayments},
		} {
			if v[1] == "" {
				missing = append(missing, v[0])
			}
		}

		if len(missing) > 0 {
			return cfg, fmt.Errorf("billing: BILLING_PROVIDER=stripe needs %s", strings.Join(missing, ", "))
		}

		if managedPayments != "true" && managedPayments != "false" {
			return cfg, fmt.Errorf("billing: STRIPE_MANAGED_PAYMENTS must be true or false, got %q", managedPayments)
		}

		cfg.Provider = billing.NewStripe(secretKey, managedPayments == "true")
	case "fake":
		if isProd {
			return cfg, fmt.Errorf("billing: BILLING_PROVIDER=fake is not allowed when PRODUCTION=1")
		}

		fake := billing.NewFake()
		if webhookSecret != "" {
			fake.WebhookSecret = webhookSecret
		}

		webhookSecret = fake.WebhookSecret

		if priceID == "" {
			priceID = billing.FakePriceID
		}

		cfg.Provider = fake
	default:
		return cfg, fmt.Errorf("billing: unknown BILLING_PROVIDER %q (want stripe, fake or nothing)", provider)
	}

	for _, v := range []struct {
		name string
		to   *time.Time
	}{
		{"BILLING_GRANDFATHER_BEFORE", &cfg.GrandfatherBefore},
		{"BILLING_TRIAL_FROM", &cfg.TrialFrom},
	} {
		s := getenv(v.name, "")
		if s == "" {
			continue
		}

		t, err := time.Parse(time.RFC3339, s)
		if err != nil {
			return handler.BillingConfig{}, fmt.Errorf("billing: %s must be RFC 3339, e.g. 2026-12-01T00:00:00Z: %w", v.name, err)
		}

		*v.to = t
	}

	appURL := "https://linksort.com"
	if !isProd {
		appURL = "http://localhost:" + port
	}

	cfg.AppURL = strings.TrimRight(getenv("APP_URL", appURL), "/")
	cfg.PriceID = priceID
	cfg.WebhookSecret = webhookSecret
	cfg.UserStore = uc
	cfg.EventStore = db.NewBillingEventStore(client)
	cfg.AppStore = appStore

	prices := &billing.PriceCache{Provider: cfg.Provider, PriceID: priceID}
	prices.Warm(context.Background())
	cfg.Prices = prices

	return cfg, nil
}
