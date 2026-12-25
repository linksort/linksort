// Package billing serves the billing endpoints: checkout, the customer
// portal, the payment provider's webhook and App Store purchases.
package billing

import (
	"context"
	"io"
	"net/http"
	"time"

	"github.com/gorilla/mux"

	"github.com/linksort/linksort/errors"
	"github.com/linksort/linksort/handler/middleware"
	"github.com/linksort/linksort/model"
	"github.com/linksort/linksort/payload"
)

// MaxWebhookBytes bounds the webhook body. Stripe's events are far smaller.
const MaxWebhookBytes = 1 << 20

type Config struct {
	BillingController interface {
		Checkout(context.Context, *model.User) (string, error)
		Portal(context.Context, *model.User) (string, error)
		HandleWebhook(ctx context.Context, payload []byte, signature string) error
		AppStoreStart(context.Context, *model.User) (productID, token string, err error)
		AppStoreTransaction(ctx context.Context, u *model.User, signed string) error
		HandleAppStoreNotification(ctx context.Context, signed string) error
	}
	AuthController interface {
		WithCookie(context.Context, string) (*model.User, error)
		WithToken(context.Context, string) (*model.User, error)
	}
	CSRF interface {
		VerifyUserCSRF(token string, sessionID string, expiry time.Duration) error
	}
	// FakeHandler serves the fake provider's checkout and portal pages
	// under /api/billing/fake/. Nil unless the fake provider is in use.
	FakeHandler http.Handler
}

type config struct{ *Config }

func Handler(c *Config) *mux.Router {
	cc := config{Config: c}
	r := mux.NewRouter()

	// The webhook is called by the payment provider, not by a browser: it
	// carries no session or CSRF token and is authenticated by its
	// signature alone.
	r.HandleFunc("/api/billing/webhook", cc.Webhook).Methods("POST")
	r.HandleFunc("/api/billing/apple/notifications", cc.AppStoreNotification).Methods("POST")

	if c.FakeHandler != nil {
		r.PathPrefix("/api/billing/fake/").Handler(c.FakeHandler).Methods("GET")
	}

	s := r.NewRoute().Subrouter()
	s.Use(middleware.WithUser(c.AuthController, c.CSRF))
	s.HandleFunc("/api/billing/checkout", cc.Checkout).Methods("POST")
	s.HandleFunc("/api/billing/portal", cc.Portal).Methods("POST")
	s.HandleFunc("/api/billing/apple/start", cc.AppStoreStart).Methods("POST")
	s.HandleFunc("/api/billing/apple/transactions", cc.AppStoreTransaction).Methods("POST")

	return r
}

type URLResponse struct {
	URL string `json:"url"`
}

// Checkout godoc
//
//	@Summary		Start a checkout for Linksort Plus
//	@Description	Returns the URL of a hosted checkout page. 409 if the user already has a subscription or is grandfathered; 404 if billing is off.
//	@Tags			billing
//	@Success		200	{object}	URLResponse
//	@Failure		401	{object}	payload.Error
//	@Failure		404	{object}	payload.Error
//	@Failure		409	{object}	payload.Error
//	@Failure		500	{object}	payload.Error
//	@Security		ApiKeyAuth
//	@Router			/billing/checkout	[post]
func (s *config) Checkout(w http.ResponseWriter, r *http.Request) {
	op := errors.Op("handler.Checkout")
	ctx := r.Context()
	u := middleware.UserFromContext(ctx)

	url, err := s.BillingController.Checkout(ctx, u)
	if err != nil {
		payload.WriteError(w, r, errors.E(op, err))

		return
	}

	payload.Write(w, r, &URLResponse{URL: url}, http.StatusOK)
}

// Portal godoc
//
//	@Summary		Open the billing portal
//	@Description	Returns the URL of the hosted customer portal, where the subscription can be canceled and the payment method changed. 409 if the user has no billing account; 404 if billing is off.
//	@Tags			billing
//	@Success		200	{object}	URLResponse
//	@Failure		401	{object}	payload.Error
//	@Failure		404	{object}	payload.Error
//	@Failure		409	{object}	payload.Error
//	@Failure		500	{object}	payload.Error
//	@Security		ApiKeyAuth
//	@Router			/billing/portal	[post]
func (s *config) Portal(w http.ResponseWriter, r *http.Request) {
	op := errors.Op("handler.Portal")
	ctx := r.Context()
	u := middleware.UserFromContext(ctx)

	url, err := s.BillingController.Portal(ctx, u)
	if err != nil {
		payload.WriteError(w, r, errors.E(op, err))

		return
	}

	payload.Write(w, r, &URLResponse{URL: url}, http.StatusOK)
}

// Webhook godoc
//
//	@Summary		Receive a Stripe webhook event
//	@Description	Called by Stripe. Authenticated by the Stripe-Signature header; 400 if it does not verify.
//	@Tags			billing
//	@Param			Stripe-Signature	header	string	true	"Stripe webhook signature"
//	@Success		204
//	@Failure		400	{object}	payload.Error
//	@Failure		500	{object}	payload.Error
//	@Router			/billing/webhook	[post]
func (s *config) Webhook(w http.ResponseWriter, r *http.Request) {
	op := errors.Op("handler.Webhook")
	ctx := r.Context()

	// The signature covers the exact bytes, so the body is read raw.
	body, err := io.ReadAll(http.MaxBytesReader(w, r.Body, MaxWebhookBytes))
	if err != nil {
		payload.WriteError(w, r, errors.E(op, err, http.StatusBadRequest,
			errors.M{"message": "Unreadable body."}))

		return
	}

	if err := s.BillingController.HandleWebhook(ctx, body, r.Header.Get("Stripe-Signature")); err != nil {
		payload.WriteError(w, r, errors.E(op, err))

		return
	}

	payload.Write(w, r, nil, http.StatusNoContent)
}
