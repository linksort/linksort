// Package appstore verifies data signed by the App Store and talks to the App
// Store Server API.
//
// It keeps no state and logs nothing. Its errors never contain signed payloads
// or keys, so callers can log them.
package appstore

import (
	"encoding/json"
	"errors"
	"math"
	"time"
)

// Environment says which App Store a purchase was made in. Callers must look at
// it: sandbox purchases are free, but they are signed by the same certificates
// as real ones.
type Environment string

const (
	Production Environment = "Production"
	Sandbox    Environment = "Sandbox"
	// Xcode marks purchases signed by a developer's own Mac.
	Xcode Environment = "Xcode"
)

// Reasons to refuse signed data. Test for them with errors.Is.
var (
	// ErrInvalidSignedData means the data is malformed or isn't signed by the
	// App Store.
	ErrInvalidSignedData = errors.New("appstore: invalid signed data")
	// The rest mean that the signature is good, but the data isn't for us.
	ErrWrongApp         = errors.New("appstore: signed data is for another app")
	ErrWrongEnvironment = errors.New("appstore: signed data is from an environment that isn't accepted")
	ErrWrongProduct     = errors.New("appstore: signed data is for an unknown product")
)

// Status is the state of a subscription, with Apple's numbering:
// https://developer.apple.com/documentation/appstoreserverapi/status
type Status int

const (
	StatusActive       Status = 1
	StatusExpired      Status = 2
	StatusBillingRetry Status = 3
	StatusGracePeriod  Status = 4
	StatusRevoked      Status = 5
)

// Time is a moment that Apple writes as milliseconds since 1970. The zero Time
// means that the field was absent.
type Time struct{ time.Time }

func (t *Time) UnmarshalJSON(b []byte) error {
	// Xcode writes fractions of a millisecond.
	var ms *float64
	if err := json.Unmarshal(b, &ms); err != nil {
		return err
	}
	if ms == nil {
		return nil
	}
	if math.Abs(*ms) > 1<<53 {
		return errors.New("appstore: time out of range")
	}
	t.Time = time.UnixMilli(int64(*ms)).UTC()

	return nil
}

func (t Time) MarshalJSON() ([]byte, error) {
	return json.Marshal(t.UnixMilli())
}

// Transaction holds the fields we use of Apple's JWSTransactionDecodedPayload:
// https://developer.apple.com/documentation/appstoreserverapi/jwstransactiondecodedpayload
type Transaction struct {
	TransactionID         string      `json:"transactionId"`
	OriginalTransactionID string      `json:"originalTransactionId"`
	BundleID              string      `json:"bundleId"`
	ProductID             string      `json:"productId"`
	Environment           Environment `json:"environment"`
	// AppAccountToken is the UUID the app attached to the purchase, if any.
	AppAccountToken string `json:"appAccountToken,omitempty"`
	// OwnershipType is PURCHASED or FAMILY_SHARED.
	OwnershipType string `json:"inAppOwnershipType,omitempty"`
	// Reason is PURCHASE, or RENEWAL if the App Store renewed a subscription.
	Reason               string `json:"transactionReason,omitempty"`
	IsUpgraded           bool   `json:"isUpgraded,omitempty"`
	PurchaseDate         Time   `json:"purchaseDate,omitzero"`
	OriginalPurchaseDate Time   `json:"originalPurchaseDate,omitzero"`
	ExpiresDate          Time   `json:"expiresDate,omitzero"`
	RevocationDate       Time   `json:"revocationDate,omitzero"`
	SignedDate           Time   `json:"signedDate,omitzero"`
}

// RenewalInfo holds the fields we use of Apple's JWSRenewalInfoDecodedPayload:
// https://developer.apple.com/documentation/appstoreserverapi/jwsrenewalinfodecodedpayload
type RenewalInfo struct {
	OriginalTransactionID string      `json:"originalTransactionId"`
	ProductID             string      `json:"productId"`
	Environment           Environment `json:"environment"`
	AutoRenewProductID    string      `json:"autoRenewProductId,omitempty"`
	// AutoRenewStatus is 1 when the subscription will renew.
	AutoRenewStatus        int  `json:"autoRenewStatus"`
	IsInBillingRetryPeriod bool `json:"isInBillingRetryPeriod,omitempty"`
	GracePeriodExpiresDate Time `json:"gracePeriodExpiresDate,omitzero"`
	RenewalDate            Time `json:"renewalDate,omitzero"`
	SignedDate             Time `json:"signedDate,omitzero"`
}

// Subscription is the verified latest state of one subscription.
type Subscription struct {
	Status      Status
	Transaction *Transaction
	RenewalInfo *RenewalInfo
}

// Notification is a verified App Store Server Notification (version 2).
type Notification struct {
	UUID        string
	Type        string
	Subtype     string
	Environment Environment
	SignedDate  time.Time
	// Transaction and RenewalInfo are nil when the notification isn't about one
	// subscription, as with TEST.
	Transaction *Transaction
	RenewalInfo *RenewalInfo
}
