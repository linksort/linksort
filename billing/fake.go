package billing

import (
	"context"
	crand "crypto/rand"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"net/http"
	"strings"
	"sync"
	"time"

	"github.com/stripe/stripe-go/v87"
	"github.com/stripe/stripe-go/v87/webhook"

	"github.com/linksort/linksort/errors"
	"github.com/linksort/linksort/log"
	"github.com/linksort/linksort/model"
)

// FakeWebhookSecret signs the fake provider's webhook events unless
// STRIPE_WEBHOOK_SECRET says otherwise.
const FakeWebhookSecret = "whsec_linksort_fake"

// FakePathPrefix is where the fake's checkout and portal pages are served.
const FakePathPrefix = "/api/billing/fake/"

// FakePriceID is the price the fake provider offers when STRIPE_PRICE_ID is
// not set.
const FakePriceID = "price_fake_plus_monthly"

// Fake is an in-memory Provider for local development and tests. Checkout
// and portal URLs point at pages served by Handler (under FakePathPrefix)
// that change the fake subscription, deliver a signed webhook event through
// Deliver (the same code path as Stripe's webhooks) and redirect back to the
// app. It must never be used in production; the server refuses to start
// with it when PRODUCTION=1.
type Fake struct {
	// Price is what GetPrice returns for any price ID.
	Price model.Price
	// WebhookSecret signs the events that the fake sends.
	WebhookSecret string
	// Deliver receives the fake's signed webhook events. The app sets it
	// to the billing controller's webhook handler.
	Deliver func(ctx context.Context, payload []byte, signature string) error

	mu        sync.Mutex
	customers map[string]*fakeCustomer
	subs      map[string]*Subscription
	checkouts map[string]*fakeCheckout
	portals   map[string]*fakePortal
	// idempotent maps creation keys to customer or checkout session IDs.
	idempotent map[string]string
	failWith   error
}

type fakeCustomer struct {
	ID      string
	UserID  string
	Email   string
	Deleted bool
}

type fakeCheckout struct {
	ID string
	*CheckoutParams
	// Closed means paid or expired.
	Closed bool
}

type fakePortal struct {
	ID         string
	CustomerID string
	ReturnURL  string
}

// NewFake returns a fake provider with a $5/month price.
func NewFake() *Fake {
	return &Fake{
		Price:         model.Price{UnitAmount: 500, Currency: "usd", Interval: "month", IntervalCount: 1},
		WebhookSecret: FakeWebhookSecret,
		customers:     map[string]*fakeCustomer{},
		subs:          map[string]*Subscription{},
		checkouts:     map[string]*fakeCheckout{},
		portals:       map[string]*fakePortal{},
		idempotent:    map[string]string{},
	}
}

// FailWith makes every provider call fail with err until it is called
// again with nil. Tests use it to simulate an outage.
func (f *Fake) FailWith(err error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.failWith = err
}

func (f *Fake) CreateCustomer(ctx context.Context, p *CustomerParams) (string, error) {
	f.mu.Lock()
	defer f.mu.Unlock()

	if f.failWith != nil {
		return "", f.failWith
	}

	if id, ok := f.idempotent[p.idempotencyKey()]; ok {
		return id, nil
	}

	c := &fakeCustomer{ID: "cus_fake_" + fakeID(16), UserID: p.UserID, Email: p.Email}
	f.customers[c.ID] = c
	f.idempotent[p.idempotencyKey()] = c.ID

	return c.ID, nil
}

func (f *Fake) CreateCheckoutSession(ctx context.Context, p *CheckoutParams) (string, error) {
	f.mu.Lock()
	defer f.mu.Unlock()

	if f.failWith != nil {
		return "", f.failWith
	}

	if c, ok := f.customers[p.CustomerID]; !ok || c.Deleted {
		return "", ErrCustomerMissing
	}

	if id, ok := f.idempotent[p.IdempotencyKey]; ok && p.IdempotencyKey != "" {
		return FakePathPrefix + "checkout/" + id, nil
	}

	cp := *p
	s := &fakeCheckout{ID: "cs_fake_" + fakeID(24), CheckoutParams: &cp}
	f.checkouts[s.ID] = s

	if p.IdempotencyKey != "" {
		f.idempotent[p.IdempotencyKey] = s.ID
	}

	return FakePathPrefix + "checkout/" + s.ID, nil
}

func (f *Fake) ExpireCheckouts(ctx context.Context, customerID string) error {
	f.mu.Lock()
	defer f.mu.Unlock()

	if f.failWith != nil {
		return f.failWith
	}

	for _, s := range f.checkouts {
		if s.CustomerID == customerID {
			s.Closed = true
		}
	}

	return nil
}

func (f *Fake) CreatePortalSession(ctx context.Context, customerID, returnURL string) (string, error) {
	f.mu.Lock()
	defer f.mu.Unlock()

	if f.failWith != nil {
		return "", f.failWith
	}

	if c, ok := f.customers[customerID]; !ok || c.Deleted {
		return "", ErrCustomerMissing
	}

	p := &fakePortal{ID: "bps_fake_" + fakeID(24), CustomerID: customerID, ReturnURL: returnURL}
	f.portals[p.ID] = p

	return FakePathPrefix + "portal/" + p.ID, nil
}

func (f *Fake) ListSubscriptions(ctx context.Context, customerID string) ([]*Subscription, error) {
	f.mu.Lock()
	defer f.mu.Unlock()

	if f.failWith != nil {
		return nil, f.failWith
	}

	// Deleted customers retain their subscription history.
	if f.customers[customerID] == nil {
		return nil, ErrCustomerMissing
	}

	out := make([]*Subscription, 0)
	for _, s := range f.subs {
		if s.CustomerID == customerID {
			cp := *s
			out = append(out, &cp)
		}
	}

	return out, nil
}

func (f *Fake) DeleteCustomer(ctx context.Context, customerID string) error {
	f.mu.Lock()
	defer f.mu.Unlock()

	if f.failWith != nil {
		return f.failWith
	}

	c, ok := f.customers[customerID]
	if !ok {
		return nil
	}

	c.Deleted = true

	for _, s := range f.subs {
		if s.CustomerID == customerID && s.Status != "canceled" && s.Status != "incomplete_expired" {
			s.Status = "canceled"
		}
	}

	return nil
}

func (f *Fake) GetPrice(ctx context.Context, priceID string) (*model.Price, error) {
	f.mu.Lock()
	defer f.mu.Unlock()

	if f.failWith != nil {
		return nil, f.failWith
	}

	p := f.Price

	return &p, nil
}

// Test and development helpers.

// IsCustomerDeleted reports whether DeleteCustomer was called for the
// customer.
func (f *Fake) IsCustomerDeleted(customerID string) bool {
	f.mu.Lock()
	defer f.mu.Unlock()

	c, ok := f.customers[customerID]

	return ok && c.Deleted
}

// Subscription returns a copy of the subscription, or nil.
func (f *Fake) Subscription(id string) *Subscription {
	f.mu.Lock()
	defer f.mu.Unlock()

	if s, ok := f.subs[id]; ok {
		cp := *s

		return &cp
	}

	return nil
}

// UpdateSubscription changes a subscription in place, as if it had changed
// at the provider. No event is sent; see SubscriptionEvent.
func (f *Fake) UpdateSubscription(id string, change func(*Subscription)) {
	f.mu.Lock()
	defer f.mu.Unlock()

	if s, ok := f.subs[id]; ok {
		change(s)
	}
}

// CompleteCheckout does what paying on the checkout page does: it creates an
// active subscription for the session's customer and delivers
// checkout.session.completed and customer.subscription.created. It returns
// the session's success URL.
func (f *Fake) CompleteCheckout(ctx context.Context, sessionID string) (string, error) {
	f.mu.Lock()

	s, ok := f.checkouts[sessionID]
	if !ok || s.Closed {
		f.mu.Unlock()

		return "", errors.Strf("fake: no open checkout session %q", sessionID)
	}

	s.Closed = true
	now := time.Now().UTC()
	sub := &Subscription{
		ID:               "sub_fake_" + fakeID(16),
		CustomerID:       s.CustomerID,
		Status:           "active",
		PriceID:          s.PriceID,
		CurrentPeriodEnd: now.AddDate(0, 1, 0).Truncate(time.Second),
		Created:          now,
	}
	f.subs[sub.ID] = sub
	session := map[string]interface{}{
		"id":                  s.ID,
		"object":              "checkout.session",
		"mode":                "subscription",
		"status":              "complete",
		"customer":            s.CustomerID,
		"client_reference_id": s.UserID,
		"subscription":        sub.ID,
	}
	subObj := fakeSubscriptionObject(sub)
	f.mu.Unlock()

	if err := f.deliver(ctx, "checkout.session.completed", session); err != nil {
		return "", err
	}

	if err := f.deliver(ctx, "customer.subscription.created", subObj); err != nil {
		return "", err
	}

	return s.SuccessURL, nil
}

// SubscriptionEvent builds a signed customer.subscription.* (or any other)
// event whose object is the subscription as it currently is. It returns
// the payload and the Stripe-Signature header value.
func (f *Fake) SubscriptionEvent(eventType, subID string) ([]byte, string) {
	f.mu.Lock()
	obj := map[string]interface{}{"id": subID, "object": "subscription"}
	if s, ok := f.subs[subID]; ok {
		obj = fakeSubscriptionObject(s)
	}
	f.mu.Unlock()

	return f.Event(eventType, obj)
}

// Event builds a signed event with a fresh ID around the given object.
func (f *Fake) Event(eventType string, object map[string]interface{}) ([]byte, string) {
	return f.EventWithID("evt_fake_"+fakeID(24), eventType, object)
}

// EventWithID builds a signed event with the given ID.
func (f *Fake) EventWithID(id, eventType string, object map[string]interface{}) ([]byte, string) {
	payload, _ := json.Marshal(map[string]interface{}{
		"id":          id,
		"object":      "event",
		"api_version": stripe.APIVersion,
		"created":     time.Now().Unix(),
		"type":        eventType,
		"livemode":    false,
		"data":        map[string]interface{}{"object": object},
	})

	return payload, f.Sign(payload)
}

// Sign returns the Stripe-Signature header for the payload.
func (f *Fake) Sign(payload []byte) string {
	return webhook.GenerateTestSignedPayload(&webhook.UnsignedPayload{
		Payload: payload,
		Secret:  f.WebhookSecret,
	}).Header
}

func (f *Fake) deliver(ctx context.Context, eventType string, obj map[string]interface{}) error {
	if f.Deliver == nil {
		return nil
	}

	payload, sig := f.Event(eventType, obj)

	return f.Deliver(ctx, payload, sig)
}

func fakeSubscriptionObject(s *Subscription) map[string]interface{} {
	return map[string]interface{}{
		"id":                   s.ID,
		"object":               "subscription",
		"customer":             s.CustomerID,
		"status":               s.Status,
		"cancel_at_period_end": s.CancelAtPeriodEnd,
		"created":              s.Created.Unix(),
		"items": map[string]interface{}{
			"object": "list",
			"data": []interface{}{map[string]interface{}{
				"object":             "subscription_item",
				"current_period_end": s.CurrentPeriodEnd.Unix(),
				"price":              map[string]interface{}{"id": s.PriceID, "object": "price"},
			}},
		},
	}
}

// Handler serves the fake checkout and portal pages:
//
//	GET /api/billing/fake/checkout/{session}  pays and redirects to the success URL
//	GET /api/billing/fake/checkout/{session}?cancel=1  redirects to the cancel URL
//	GET /api/billing/fake/portal/{session}  cancels at period end, then redirects back
//	GET /api/billing/fake/portal/{session}?action=cancel_now|resume|past_due|unpaid
//
// The pages need no session cookie: the session ID in the path is the
// capability, as with Stripe's hosted pages.
func (f *Fake) Handler() http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		ctx := r.Context()
		rest := strings.TrimPrefix(r.URL.Path, FakePathPrefix)
		kind, id, _ := strings.Cut(rest, "/")

		if r.Method != http.MethodGet {
			http.Error(w, "method not allowed", http.StatusMethodNotAllowed)

			return
		}

		switch kind {
		case "checkout":
			if r.URL.Query().Get("cancel") != "" {
				f.mu.Lock()
				s, ok := f.checkouts[id]
				f.mu.Unlock()

				if !ok {
					http.NotFound(w, r)

					return
				}

				http.Redirect(w, r, s.CancelURL, http.StatusSeeOther)

				return
			}

			to, err := f.CompleteCheckout(ctx, id)
			if err != nil {
				log.FromContext(ctx).Print(err)
				http.NotFound(w, r)

				return
			}

			http.Redirect(w, r, to, http.StatusSeeOther)
		case "portal":
			to, err := f.portalAction(ctx, id, r.URL.Query().Get("action"))
			if err != nil {
				log.FromContext(ctx).Print(err)
				http.NotFound(w, r)

				return
			}

			http.Redirect(w, r, to, http.StatusSeeOther)
		default:
			http.NotFound(w, r)
		}
	})
}

func (f *Fake) portalAction(ctx context.Context, portalID, action string) (string, error) {
	f.mu.Lock()

	p, ok := f.portals[portalID]
	if !ok {
		f.mu.Unlock()

		return "", errors.Strf("fake: no portal session %q", portalID)
	}

	var sub *Subscription
	for _, s := range f.subs {
		if s.CustomerID == p.CustomerID && IsOngoing(s.Status) {
			sub = s
		}
	}

	if sub == nil {
		f.mu.Unlock()

		return p.ReturnURL, nil
	}

	eventType := "customer.subscription.updated"

	switch action {
	case "", "cancel":
		sub.CancelAtPeriodEnd = true
	case "cancel_now":
		sub.Status = "canceled"
		eventType = "customer.subscription.deleted"
	case "resume":
		sub.CancelAtPeriodEnd = false
	case "past_due", "unpaid":
		sub.Status = action
	default:
		f.mu.Unlock()

		return "", errors.Strf("fake: unknown portal action %q", action)
	}

	obj := fakeSubscriptionObject(sub)
	f.mu.Unlock()

	if err := f.deliver(ctx, eventType, obj); err != nil {
		return "", fmt.Errorf("fake: delivering %s: %w", eventType, err)
	}

	return p.ReturnURL, nil
}

// fakeID returns n random hex characters.
func fakeID(n int) string {
	b := make([]byte, (n+1)/2)
	if _, err := crand.Read(b); err != nil {
		panic(err)
	}

	return hex.EncodeToString(b)[:n]
}
