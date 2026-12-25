package billing

import (
	"encoding/json"
	"net/http"

	"github.com/linksort/linksort/errors"
	"github.com/linksort/linksort/handler/middleware"
	"github.com/linksort/linksort/payload"
)

type AppStoreStartResponse struct {
	ProductID string `json:"productId"`
	// AppAccountToken ties the purchase to the account. Pass it to StoreKit.
	AppAccountToken string `json:"appAccountToken"`
}

// AppStoreStart godoc
//
//	@Summary		Prepare an App Store purchase of Linksort Plus
//	@Description	Returns what to buy with StoreKit. 409 if the user has Linksort Plus already; 404 if App Store purchases are off.
//	@Tags			billing
//	@Success		200	{object}	AppStoreStartResponse
//	@Failure		401	{object}	payload.Error
//	@Failure		404	{object}	payload.Error
//	@Failure		409	{object}	payload.Error
//	@Failure		500	{object}	payload.Error
//	@Security		ApiKeyAuth
//	@Router			/billing/apple/start	[post]
func (s *config) AppStoreStart(w http.ResponseWriter, r *http.Request) {
	op := errors.Op("handler.AppStoreStart")
	ctx := r.Context()

	productID, token, err := s.BillingController.AppStoreStart(ctx, middleware.UserFromContext(ctx))
	if err != nil {
		payload.WriteError(w, r, errors.E(op, err))

		return
	}

	payload.Write(w, r, &AppStoreStartResponse{ProductID: productID, AppAccountToken: token}, http.StatusOK)
}

type AppStoreTransactionRequest struct {
	// SignedTransaction is StoreKit's jwsRepresentation of the transaction.
	SignedTransaction string `json:"signedTransaction"`
}

// AppStoreTransaction godoc
//
//	@Summary		Link an App Store purchase to the account
//	@Description	For a new purchase, a restored one or an update. After a 204, finish the transaction and reload the user: an expired subscription is accepted too. 400 if the purchase can't be verified; 409 if it can't be used on this account; 404 if App Store purchases are off.
//	@Tags			billing
//	@Param			AppStoreTransactionRequest	body	AppStoreTransactionRequest	true	"The signed transaction"
//	@Success		204
//	@Failure		400	{object}	payload.Error
//	@Failure		401	{object}	payload.Error
//	@Failure		404	{object}	payload.Error
//	@Failure		409	{object}	payload.Error
//	@Failure		500	{object}	payload.Error
//	@Security		ApiKeyAuth
//	@Router			/billing/apple/transactions	[post]
func (s *config) AppStoreTransaction(w http.ResponseWriter, r *http.Request) {
	op := errors.Op("handler.AppStoreTransaction")
	ctx := r.Context()

	var req AppStoreTransactionRequest
	r.Body = http.MaxBytesReader(w, r.Body, MaxWebhookBytes)
	if err := payload.Read(&req, r); err != nil {
		payload.WriteError(w, r, errors.E(op, err))

		return
	}

	if err := s.BillingController.AppStoreTransaction(ctx, middleware.UserFromContext(ctx), req.SignedTransaction); err != nil {
		payload.WriteError(w, r, errors.E(op, err))

		return
	}

	payload.Write(w, r, nil, http.StatusNoContent)
}

// AppStoreNotification godoc
//
//	@Summary		Receive an App Store Server Notification
//	@Description	Called by Apple, version 2 only. Authenticated by the signature on its payload; 400 if it does not verify.
//	@Tags			billing
//	@Success		204
//	@Failure		400	{object}	payload.Error
//	@Failure		404	{object}	payload.Error
//	@Failure		500	{object}	payload.Error
//	@Router			/billing/apple/notifications	[post]
func (s *config) AppStoreNotification(w http.ResponseWriter, r *http.Request) {
	op := errors.Op("handler.AppStoreNotification")

	// Not payload.Read: Apple may add fields.
	var body struct {
		SignedPayload string `json:"signedPayload"`
	}
	if err := json.NewDecoder(http.MaxBytesReader(w, r.Body, MaxWebhookBytes)).Decode(&body); err != nil {
		payload.WriteError(w, r, errors.E(op, err, http.StatusBadRequest,
			errors.M{"message": "Unreadable body."}))

		return
	}

	if err := s.BillingController.HandleAppStoreNotification(r.Context(), body.SignedPayload); err != nil {
		payload.WriteError(w, r, errors.E(op, err))

		return
	}

	payload.Write(w, r, nil, http.StatusNoContent)
}
