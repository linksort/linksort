package main

import (
	"strings"
	"testing"
)

func envOf(m map[string]string) func(string, string) string {
	return func(name, fallback string) string {
		if v, ok := m[name]; ok {
			return v
		}

		return fallback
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
