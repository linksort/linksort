package controller

import (
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"strings"
	"time"

	"github.com/stripe/stripe-go/v87/webhook"

	"github.com/linksort/linksort/billing"
	"github.com/linksort/linksort/db"
	"github.com/linksort/linksort/errors"
	"github.com/linksort/linksort/log"
	"github.com/linksort/linksort/model"
)

// Return paths after the hosted checkout and portal pages, relative to
// Billing.AppURL.
const (
	BillingSuccessPath = "/account?billing=success"
	BillingCancelPath  = "/account?billing=canceled"
	BillingReturnPath  = "/account"
)

// Billing runs checkout, the customer portal, webhooks and the clean-up of
// deleted accounts. A Billing without a Provider means billing is off: its
// endpoints answer 404 and the clean-up does nothing.
type Billing struct {
	Store        model.BillingUserStore
	EventStore   model.BillingEventStore
	Provider     billing.Provider
	Entitlements *billing.Entitlements
	PriceID      string
	// WebhookSecret verifies the Stripe-Signature header of webhooks.
	WebhookSecret string
	// AppURL is the scheme and host that Stripe redirects back to, e.g.
	// https://linksort.com. Empty means relative URLs (fake provider).
	AppURL string
	// AppStore is nil unless App Store purchases are on, which takes a Provider.
	AppStore *AppStore
}

func (b *Billing) enabled() bool {
	return b != nil && b.Provider != nil
}

func errBillingOff(op errors.Op) error {
	return errors.E(op, errors.Str("billing is not enabled"), http.StatusNotFound,
		errors.M{"message": "Billing is not enabled on this server."})
}

// Checkout starts a hosted checkout for the paid plan and returns its URL.
func (b *Billing) Checkout(ctx context.Context, u *model.User) (string, error) {
	op := errors.Op("controller.Billing.Checkout")

	if !b.enabled() {
		return "", errBillingOff(op)
	}

	if err := b.refuseGrandfathered(u); err != nil {
		return "", errors.E(op, err)
	}
	if err := b.refuseAppStorePlus(ctx, u); err != nil {
		return "", errors.E(op, err)
	}

	url, err := b.checkout(ctx, u)
	if errors.Is(err, billing.ErrCustomerMissing) && u.BillingState != nil && u.BillingState.CustomerID != "" {
		// Retry once, using the replacement or a concurrent request's winner.
		if err := b.createCustomer(ctx, u, u.BillingState.CustomerID); err != nil {
			return "", errors.E(op, err)
		}
		url, err = b.checkout(ctx, u)
	}
	if err != nil {
		return "", errors.E(op, err)
	}

	if b.appStoreEnabled() {
		// She may have bought in the App Store while we made this page. Either
		// we see that here, or that request sees the page and expires it.
		fresh, err := b.Store.GetUserByBillingCustomerID(ctx, u.BillingState.CustomerID)
		if err != nil {
			return "", errors.E(op, err)
		}
		if b.Entitlements.AppStoreActive(fresh.AppStore) {
			if err := b.Provider.ExpireCheckouts(ctx, u.BillingState.CustomerID); err != nil {
				return "", errors.E(op, err)
			}

			return "", errors.E(op, errAppStorePlus)
		}
	}

	return url, nil
}

func (b *Billing) refuseGrandfathered(u *model.User) error {
	if status, _ := b.Entitlements.Status(u); status != model.BillingStatusGrandfathered {
		return nil
	}

	return errors.E("controller.Billing.refuseGrandfathered", errors.Str("grandfathered"), http.StatusConflict,
		errors.M{"message": "Your account already includes " + billing.PlusDisplayName + " at no charge."})
}

func (b *Billing) checkout(ctx context.Context, u *model.User) (string, error) {
	op := errors.Op("controller.Billing.checkout")

	// Decide on the provider's current state, not on what the last webhook
	// left: a subscription bought in another tab may not have been
	// announced yet, and one that was set to cancel may have ended without
	// its deletion event having arrived.
	if st := u.BillingState; st != nil && st.CustomerID != "" {
		// A concurrent replacement can detach this ID during the sync.
		syncErr := b.SyncCustomer(ctx, st.CustomerID)
		if syncErr != nil && !errors.Is(syncErr, db.ErrNoDocuments) {
			return "", errors.E(op, syncErr)
		}

		fresh, err := b.Store.GetUserByID(ctx, u.ID)
		if err != nil {
			return "", errors.E(op, err)
		}

		u.BillingState = fresh.BillingState
		if syncErr != nil && u.BillingState != nil && u.BillingState.CustomerID == st.CustomerID {
			return "", errors.E(op, syncErr)
		}
	}

	if u.BillingState == nil || u.BillingState.CustomerID == "" {
		if err := b.createCustomer(ctx, u, ""); err != nil {
			return "", err
		}
	}

	if b.Entitlements.CanManage(u) {
		return "", errors.E(op, errors.Str("already subscribed"), http.StatusConflict,
			errors.M{"message": "You already have a subscription. Manage it from the billing portal."})
	}

	return b.Provider.CreateCheckoutSession(ctx, &billing.CheckoutParams{
		CustomerID:     u.BillingState.CustomerID,
		PriceID:        b.PriceID,
		UserID:         u.ID,
		SuccessURL:     b.AppURL + BillingSuccessPath,
		CancelURL:      b.AppURL + BillingCancelPath,
		IdempotencyKey: checkoutIdempotencyKey(u),
	})
}

// checkoutIdempotencyWindow is the length, in seconds, of the window in
// which checkout requests of one user share an idempotency key.
const checkoutIdempotencyWindow = 60

// checkoutIdempotencyKey is the same for checkout requests of one user in
// the same minute while her billing state does not change. Simultaneous
// clicks (two tabs, a double submit) so get the same session and cannot pay
// for two subscriptions, while a user whose subscription ended a moment ago
// does not get back the session she already completed.
func checkoutIdempotencyKey(u *model.User) string {
	st := u.BillingState

	return fmt.Sprintf("linksort-checkout-%s-%d-%s-%s-%s",
		u.ID, time.Now().Unix()/checkoutIdempotencyWindow, st.CustomerID, st.SubscriptionID, st.Status)
}

func (b *Billing) createCustomer(ctx context.Context, u *model.User, oldID string) error {
	op := errors.Op("controller.Billing.createCustomer")

	id, err := b.Provider.CreateCustomer(ctx, &billing.CustomerParams{
		UserID:   u.ID,
		Email:    u.Email,
		Name:     strings.TrimSpace(u.FirstName + " " + u.LastName),
		Replaces: oldID,
	})
	if err != nil {
		return errors.E(op, err)
	}

	stored, err := b.Store.SetBillingCustomerID(ctx, u.Key, oldID, id)
	if err != nil {
		return errors.E(op, err)
	}

	// A concurrent request may have attached a customer first; use that one.
	if stored.BillingState != nil && stored.BillingState.CustomerID != "" {
		if stored.BillingState.CustomerID != id {
			log.FromContext(ctx).Printf("billing: user %s already had customer %s; %s is unused",
				u.ID, stored.BillingState.CustomerID, id)
		}

		u.BillingState = stored.BillingState
		return nil
	}

	return errors.E(op, errors.Str("customer ID was not stored"))
}

// Portal returns the URL of the hosted customer portal.
func (b *Billing) Portal(ctx context.Context, u *model.User) (string, error) {
	op := errors.Opf("controller.Billing.Portal(%q)", u.ID)

	if !b.enabled() {
		return "", errBillingOff(op)
	}

	if u.BillingState == nil || u.BillingState.CustomerID == "" {
		return "", errors.E(op, errors.Str("no billing customer"), http.StatusConflict,
			errors.M{"message": "There is no billing account to manage yet."})
	}

	url, err := b.Provider.CreatePortalSession(ctx, u.BillingState.CustomerID, b.AppURL+BillingReturnPath)
	if errors.Is(err, billing.ErrCustomerMissing) {
		if err := b.createCustomer(ctx, u, u.BillingState.CustomerID); err != nil {
			return "", errors.E(op, err)
		}

		return "", errors.E(op, err, http.StatusConflict,
			errors.M{"message": "There is no subscription to manage."})
	}
	if err != nil {
		return "", errors.E(op, err)
	}

	return url, nil
}

// webhookObject is the part of an event's data.object that Linksort reads.
// It is decoded from the raw JSON rather than through the SDK's types so
// that it does not depend on the event's API version.
type webhookObject struct {
	Object            string          `json:"object"`
	ID                string          `json:"id"`
	Customer          json.RawMessage `json:"customer"`
	ClientReferenceID string          `json:"client_reference_id"`
	Mode              string          `json:"mode"`
}

func (o *webhookObject) customerID() string {
	if len(o.Customer) == 0 {
		return ""
	}

	var id string
	if err := json.Unmarshal(o.Customer, &id); err == nil {
		return id
	}

	var expanded struct {
		ID string `json:"id"`
	}
	if err := json.Unmarshal(o.Customer, &expanded); err == nil {
		return expanded.ID
	}

	return ""
}

// webhookEvents are the event types that trigger a sync. Every one of them
// carries the customer on its object.
var webhookEvents = map[string]bool{
	"checkout.session.completed":               true,
	"checkout.session.async_payment_succeeded": true,
	"customer.subscription.created":            true,
	"customer.subscription.updated":            true,
	"customer.subscription.deleted":            true,
	"customer.subscription.paused":             true,
	"customer.subscription.resumed":            true,
	"invoice.paid":                             true,
	"invoice.payment_failed":                   true,
	"invoice.payment_action_required":          true,
}

// HandleWebhook verifies and processes a webhook event.
//
// The event is only used as a signal: for every relevant event the
// customer's subscriptions are read back from the provider and the user's
// billing state is replaced with what the provider says now. So the order
// in which events arrive does not matter, and a duplicate or a retry just
// syncs again. Events that were processed already (by ID) are skipped.
func (b *Billing) HandleWebhook(ctx context.Context, payload []byte, signature string) error {
	op := errors.Op("controller.Billing.HandleWebhook")

	if !b.enabled() {
		return errBillingOff(op)
	}

	if b.WebhookSecret == "" {
		// Never verify against an empty secret.
		return errors.E(op, errors.Str("webhook secret is not configured"))
	}

	// The SDK checks the signature and the timestamp (default tolerance of
	// five minutes). The API version check is skipped because only IDs are
	// read from the event; everything else comes from the API, whose
	// version the SDK pins.
	evt, err := webhook.ConstructEventWithOptions(payload, signature, b.WebhookSecret,
		webhook.ConstructEventOptions{IgnoreAPIVersionMismatch: true})
	if err != nil {
		return errors.E(op, err, http.StatusBadRequest,
			errors.M{"message": "Invalid webhook signature."})
	}

	logger := log.FromContext(ctx)
	evtType := string(evt.Type)

	if !webhookEvents[evtType] {
		logger.Printf("billing: ignoring event %s (%s)", evt.ID, evtType)

		return nil
	}

	done, err := b.EventStore.IsEventProcessed(ctx, evt.ID)
	if err != nil {
		return errors.E(op, err)
	}

	if done {
		logger.Printf("billing: event %s (%s) was processed already", evt.ID, evtType)

		return nil
	}

	var obj webhookObject
	if evt.Data == nil || json.Unmarshal(evt.Data.Raw, &obj) != nil {
		return errors.E(op, errors.Strf("event %s has no readable object", evt.ID), http.StatusBadRequest,
			errors.M{"message": "Unreadable event."})
	}

	customerID := obj.customerID()
	if customerID == "" {
		logger.Printf("billing: event %s (%s) has no customer", evt.ID, evtType)

		return b.EventStore.MarkEventProcessed(ctx, evt.ID, evtType)
	}

	if obj.Object == "checkout.session" && obj.ClientReferenceID != "" {
		if err := b.linkCustomer(ctx, customerID, obj.ClientReferenceID); err != nil {
			return errors.E(op, err)
		}
	}

	if err := b.SyncCustomer(ctx, customerID); err != nil {
		return errors.E(op, err)
	}

	logger.Printf("billing: processed event %s (%s) for customer %s", evt.ID, evtType, customerID)

	return b.EventStore.MarkEventProcessed(ctx, evt.ID, evtType)
}

// linkCustomer attaches the customer to the user named by a completed
// checkout's client_reference_id, in case the user has no customer ID on
// record. Checkout always creates the customer and stores its ID first, so
// this is only a fallback.
func (b *Billing) linkCustomer(ctx context.Context, customerID, userID string) error {
	op := errors.Op("controller.Billing.linkCustomer")

	if _, err := b.Store.GetUserByBillingCustomerID(ctx, customerID); err == nil {
		return nil
	} else if !errors.Is(err, db.ErrNoDocuments) {
		return errors.E(op, err)
	}

	u, err := b.Store.GetUserByID(ctx, userID)
	if err != nil {
		if errors.Is(err, db.ErrNoDocuments) {
			log.AlarmWithContext(ctx, errors.E(op, errors.Strf(
				"checkout for customer %s names user %s, who does not exist", customerID, userID)))

			return nil
		}

		return errors.E(op, err)
	}

	stored, err := b.Store.SetBillingCustomerID(ctx, u.Key, "", customerID)
	if err != nil {
		return errors.E(op, err)
	}

	if stored.BillingState == nil || stored.BillingState.CustomerID != customerID {
		log.AlarmWithContext(ctx, errors.E(op, errors.Strf(
			"checkout for customer %s names user %s, who has another customer", customerID, userID)))
	}

	return nil
}

// SyncCustomer replaces the billing state of the customer's user with the
// provider's current view of the customer's subscriptions.
func (b *Billing) SyncCustomer(ctx context.Context, customerID string) error {
	op := errors.Opf("controller.Billing.SyncCustomer(%q)", customerID)

	if _, err := b.Store.GetUserByBillingCustomerID(ctx, customerID); err != nil {
		if errors.Is(err, db.ErrNoDocuments) {
			// Not one of ours, or an account that was deleted (which deleted
			// the customer, too).
			log.FromContext(ctx).Printf("billing: no user for customer %s", customerID)

			return nil
		}

		return errors.E(op, err)
	}

	// Taken before reading, so that a concurrent sync that read later wins.
	startedAt := time.Now()

	subs, err := b.Provider.ListSubscriptions(ctx, customerID)
	if err != nil {
		return errors.E(op, err)
	}

	state := &model.BillingState{CustomerID: customerID, SyncedAt: startedAt}
	if sub := billing.Current(subs); sub != nil {
		state.SubscriptionID = sub.ID
		state.Status = sub.Status
		state.PriceID = sub.PriceID
		state.CurrentPeriodEnd = sub.CurrentPeriodEnd
		state.CancelAtPeriodEnd = sub.CancelAtPeriodEnd
	}

	if err := b.Store.UpdateUserBilling(ctx, customerID, state); err != nil {
		return errors.E(op, err)
	}

	if b.appStoreEnabled() && billing.IsOngoing(state.Status) {
		u, err := b.Store.GetUserByBillingCustomerID(ctx, customerID)
		if err != nil {
			return errors.E(op, err)
		}
		b.warnBothStores(ctx, u)
	}

	return nil
}

// DeleteCustomerOf deletes the user's customer at the provider, which
// cancels her subscription immediately, so that nobody keeps paying for a
// deleted account. It is called before the account is deleted; if it fails
// the account is kept so that the user can try again.
func (b *Billing) DeleteCustomerOf(ctx context.Context, u *model.User) error {
	op := errors.Opf("controller.Billing.DeleteCustomerOf(%q)", u.ID)

	if u.BillingState == nil || u.BillingState.CustomerID == "" {
		return nil
	}

	if !b.enabled() {
		log.AlarmWithContext(ctx, errors.E(op, errors.Strf(
			"billing is off; customer %s of deleted user %s must be canceled by hand",
			u.BillingState.CustomerID, u.ID)))

		return nil
	}

	if err := b.Provider.DeleteCustomer(ctx, u.BillingState.CustomerID); err != nil {
		// Reported to the client as a plain 500 (and an alarm); the
		// account is kept so that deleting it can be retried.
		return errors.E(op, err)
	}

	return nil
}
