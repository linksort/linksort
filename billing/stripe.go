package billing

import (
	"context"
	"errors"
	"net/http"
	"time"

	"github.com/stripe/stripe-go/v87"

	"github.com/linksort/linksort/model"
)

// Stripe is the Provider backed by the official stripe-go SDK. Requests use
// the API version that the SDK pins (stripe.APIVersion).
type Stripe struct {
	client          *stripe.Client
	managedPayments bool
}

// NewStripe returns a Stripe provider using the given secret key.
// managedPayments says whether checkout sells through Stripe Managed
// Payments, where Link is the seller and handles sales tax.
func NewStripe(secretKey string, managedPayments bool) *Stripe {
	return &Stripe{client: stripe.NewClient(secretKey), managedPayments: managedPayments}
}

// NewStripeWithBackends is NewStripe with custom backends, for tests that
// point the SDK at a stub server.
func NewStripeWithBackends(secretKey string, managedPayments bool, b *stripe.Backends) *Stripe {
	return &Stripe{client: stripe.NewClient(secretKey, stripe.WithBackends(b)), managedPayments: managedPayments}
}

func (s *Stripe) CreateCustomer(ctx context.Context, p *CustomerParams) (string, error) {
	params := &stripe.CustomerCreateParams{
		Email:    stripe.String(p.Email),
		Name:     stripe.String(p.Name),
		Metadata: map[string]string{"linksortUserId": p.UserID},
	}
	// Two concurrent checkouts for the same user get the same customer.
	params.SetIdempotencyKey(p.idempotencyKey())

	c, err := s.client.V1Customers.Create(ctx, params)
	if err != nil {
		return "", err
	}

	return c.ID, nil
}

func (s *Stripe) customerError(ctx context.Context, customerID string, err error) error {
	var se *stripe.Error
	if !errors.As(err, &se) || se.Type != stripe.ErrorTypeInvalidRequest || se.Param != "customer" {
		return err
	}
	if se.Code == stripe.ErrorCodeResourceMissing {
		return ErrCustomerMissing
	}

	// A deleted customer can still be retrieved. Don't replace a live
	// customer just because Stripe rejected the customer parameter.
	if se.Code == "" {
		customer, lookupErr := s.client.V1Customers.Retrieve(ctx, customerID, nil)
		if lookupErr == nil && customer.Deleted {
			return ErrCustomerMissing
		}
	}

	return err
}

func (s *Stripe) CreateCheckoutSession(ctx context.Context, p *CheckoutParams) (string, error) {
	params := &stripe.CheckoutSessionCreateParams{
		Mode:              stripe.String(string(stripe.CheckoutSessionModeSubscription)),
		Customer:          stripe.String(p.CustomerID),
		ClientReferenceID: stripe.String(p.UserID),
		LineItems: []*stripe.CheckoutSessionCreateLineItemParams{
			{Price: stripe.String(p.PriceID), Quantity: stripe.Int64(1)},
		},
		SubscriptionData: &stripe.CheckoutSessionCreateSubscriptionDataParams{
			Metadata: map[string]string{"linksortUserId": p.UserID},
		},
		// Always sent: when it is left out, the Stripe account's default
		// decides who the seller is and whether tax is added.
		ManagedPayments: &stripe.CheckoutSessionCreateManagedPaymentsParams{
			Enabled: stripe.Bool(s.managedPayments),
		},
		SuccessURL: stripe.String(p.SuccessURL),
		CancelURL:  stripe.String(p.CancelURL),
	}
	if p.IdempotencyKey != "" {
		params.SetIdempotencyKey(p.IdempotencyKey)
	}

	sess, err := s.client.V1CheckoutSessions.Create(ctx, params)
	if err != nil {
		return "", s.customerError(ctx, p.CustomerID, err)
	}

	return sess.URL, nil
}

func (s *Stripe) ExpireCheckouts(ctx context.Context, customerID string) error {
	params := &stripe.CheckoutSessionListParams{
		Customer: stripe.String(customerID),
		Status:   stripe.String(string(stripe.CheckoutSessionStatusOpen)),
	}

	for sess, err := range s.client.V1CheckoutSessions.List(ctx, params).All(ctx) {
		if err != nil {
			if err = s.customerError(ctx, customerID, err); errors.Is(err, ErrCustomerMissing) {
				return nil
			}

			return err
		}

		if _, err := s.client.V1CheckoutSessions.Expire(ctx, sess.ID, nil); err != nil {
			return err
		}
	}

	return nil
}

func (s *Stripe) CreatePortalSession(ctx context.Context, customerID, returnURL string) (string, error) {
	sess, err := s.client.V1BillingPortalSessions.Create(ctx, &stripe.BillingPortalSessionCreateParams{
		Customer:  stripe.String(customerID),
		ReturnURL: stripe.String(returnURL),
	})
	if err != nil {
		return "", s.customerError(ctx, customerID, err)
	}

	return sess.URL, nil
}

func (s *Stripe) ListSubscriptions(ctx context.Context, customerID string) ([]*Subscription, error) {
	params := &stripe.SubscriptionListParams{
		Customer: stripe.String(customerID),
		Status:   stripe.String("all"),
	}
	params.Limit = stripe.Int64(100)

	out := make([]*Subscription, 0)

	for sub, err := range s.client.V1Subscriptions.List(ctx, params).All(ctx) {
		if err != nil {
			return nil, s.customerError(ctx, customerID, err)
		}

		out = append(out, fromStripeSubscription(sub))
	}

	return out, nil
}

func fromStripeSubscription(sub *stripe.Subscription) *Subscription {
	out := &Subscription{
		ID:                sub.ID,
		Status:            string(sub.Status),
		CancelAtPeriodEnd: sub.CancelAtPeriodEnd || sub.CancelAt != 0,
		Created:           time.Unix(sub.Created, 0),
	}

	if sub.Customer != nil {
		out.CustomerID = sub.Customer.ID
	}

	// Since API version 2025-03-31.basil the billing period lives on the
	// subscription items, not on the subscription.
	var periodEnd int64
	if sub.Items != nil {
		for _, item := range sub.Items.Data {
			if item.CurrentPeriodEnd > periodEnd {
				periodEnd = item.CurrentPeriodEnd
			}

			if out.PriceID == "" && item.Price != nil {
				out.PriceID = item.Price.ID
			}
		}
	}

	if sub.CancelAt != 0 && (periodEnd == 0 || sub.CancelAt < periodEnd) {
		periodEnd = sub.CancelAt
	}

	if periodEnd != 0 {
		out.CurrentPeriodEnd = time.Unix(periodEnd, 0).UTC()
	}

	return out
}

func (s *Stripe) DeleteCustomer(ctx context.Context, customerID string) error {
	_, err := s.client.V1Customers.Delete(ctx, customerID, nil)

	var serr *stripe.Error
	if errors.As(err, &serr) && (serr.HTTPStatusCode == http.StatusNotFound || serr.Code == stripe.ErrorCodeResourceMissing) {
		return nil
	}

	return err
}

func (s *Stripe) GetPrice(ctx context.Context, priceID string) (*model.Price, error) {
	p, err := s.client.V1Prices.Retrieve(ctx, priceID, nil)
	if err != nil {
		return nil, err
	}

	out := &model.Price{UnitAmount: p.UnitAmount, Currency: string(p.Currency)}
	if p.Recurring != nil {
		out.Interval = string(p.Recurring.Interval)
		out.IntervalCount = p.Recurring.IntervalCount
	}

	return out, nil
}
