package billing

import (
	"context"
	"errors"
	"sort"
	"time"

	"github.com/linksort/linksort/model"
)

// ErrCustomerMissing means a session or subscription lookup named a
// customer that doesn't exist or was deleted.
var ErrCustomerMissing = errors.New("billing customer missing")

// Provider is the payment provider. Stripe implements it for real, Fake for
// development and tests.
type Provider interface {
	// CreateCustomer creates a customer for the user and returns its ID.
	CreateCustomer(ctx context.Context, p *CustomerParams) (string, error)
	// CreateCheckoutSession returns the URL of a hosted checkout page.
	CreateCheckoutSession(ctx context.Context, p *CheckoutParams) (string, error)
	// ExpireCheckouts closes the customer's open checkout pages, so that they
	// can't be paid anymore.
	ExpireCheckouts(ctx context.Context, customerID string) error
	// CreatePortalSession returns the URL of the hosted customer portal.
	CreatePortalSession(ctx context.Context, customerID, returnURL string) (string, error)
	// ListSubscriptions returns all of the customer's subscriptions, in
	// any status, as the provider currently sees them.
	ListSubscriptions(ctx context.Context, customerID string) ([]*Subscription, error)
	// DeleteCustomer deletes the customer, which cancels her subscriptions
	// immediately. Deleting a customer that is already gone is not an
	// error.
	DeleteCustomer(ctx context.Context, customerID string) error
	// GetPrice returns the price.
	GetPrice(ctx context.Context, priceID string) (*model.Price, error)
}

type CustomerParams struct {
	UserID   string
	Email    string
	Name     string
	Replaces string
}

func (p *CustomerParams) idempotencyKey() string {
	key := "linksort-customer-" + p.UserID
	if p.Replaces != "" {
		// Don't replay the creation of the customer that just disappeared.
		key += "-replace-" + p.Replaces
	}

	return key
}

type CheckoutParams struct {
	CustomerID string
	PriceID    string
	UserID     string
	SuccessURL string
	CancelURL  string
	// IdempotencyKey makes repeated requests with the same key return the
	// same session (Stripe keeps keys for at least 24 hours).
	IdempotencyKey string
}

// Subscription is the provider's subscription, reduced to what Linksort
// needs.
type Subscription struct {
	ID         string
	CustomerID string
	Status     string
	PriceID    string
	// CurrentPeriodEnd is when access paid for so far ends. When the
	// subscription is scheduled to cancel before then, it is that date.
	CurrentPeriodEnd  time.Time
	CancelAtPeriodEnd bool
	Created           time.Time
}

// statusRank orders subscription statuses by how much they matter when a
// customer has more than one subscription: one that grants or may soon
// grant access wins over a finished one.
var statusRank = map[string]int{
	"active":             0,
	"trialing":           1,
	"past_due":           2,
	"unpaid":             3,
	"paused":             4,
	"incomplete":         5,
	"canceled":           6,
	"incomplete_expired": 7,
}

func rank(status string) int {
	if r, ok := statusRank[status]; ok {
		return r
	}

	return len(statusRank)
}

// Current picks the subscription that determines the customer's state: the
// one with the best status, and among those the newest. It returns nil when
// there are none.
func Current(subs []*Subscription) *Subscription {
	if len(subs) == 0 {
		return nil
	}

	sorted := append([]*Subscription(nil), subs...)
	sort.SliceStable(sorted, func(i, j int) bool {
		if ri, rj := rank(sorted[i].Status), rank(sorted[j].Status); ri != rj {
			return ri < rj
		}

		return sorted[i].Created.After(sorted[j].Created)
	})

	return sorted[0]
}

// IsOngoing reports whether a subscription in this status still exists in a
// way that a new checkout would duplicate (the user should use the portal
// instead).
func IsOngoing(status string) bool {
	switch status {
	case "active", "trialing", "past_due", "unpaid", "paused":
		return true
	default:
		return false
	}
}
