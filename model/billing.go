package model

import (
	"context"
	"time"

	"go.mongodb.org/mongo-driver/bson/primitive"
)

// Plan is a Linksort subscription plan.
type Plan string

const (
	PlanFree Plan = "free"
	PlanPlus Plan = "plus"
)

// Feature is a capability that may be reserved for a paid plan. The mapping
// from features to plans lives in billing.FeaturePlans.
type Feature string

const (
	FeatureAssistant Feature = "assistant"
	FeatureAutoTags  Feature = "autoTags"
	FeatureSummaries Feature = "summaries"
)

// BillingStatus is the subscription status reported to clients.
type BillingStatus string

const (
	BillingStatusNone          BillingStatus = "none"
	BillingStatusActive        BillingStatus = "active"
	BillingStatusTrialing      BillingStatus = "trialing"
	BillingStatusPastDue       BillingStatus = "past_due"
	BillingStatusCanceled      BillingStatus = "canceled"
	BillingStatusGrandfathered BillingStatus = "grandfathered"
)

// BillingState is the user's billing state as last synced from the payment
// provider. It is server-managed: it is only ever written by the billing
// controller (UserStore.SetBillingCustomerID and UpdateUserBilling), never
// by UpdateUser, and it is not part of the user's JSON. A nil BillingState,
// which is what every user document created before billing existed decodes
// to, means "no subscription".
type BillingState struct {
	CustomerID     string `bson:"customerId,omitempty"`
	SubscriptionID string `bson:"subscriptionId,omitempty"`
	// Status is the provider's raw subscription status (for Stripe one of
	// incomplete, incomplete_expired, trialing, active, past_due, canceled,
	// unpaid or paused), or empty when the customer has no subscription.
	Status            string    `bson:"status,omitempty"`
	PriceID           string    `bson:"priceId,omitempty"`
	CurrentPeriodEnd  time.Time `bson:"currentPeriodEnd,omitempty"`
	CancelAtPeriodEnd bool      `bson:"cancelAtPeriodEnd"`
	SyncedAt          time.Time `bson:"syncedAt,omitempty"`
}

// AppStoreStatus is the status of an auto-renewable subscription, with the
// values of Apple's App Store Server API:
// https://developer.apple.com/documentation/appstoreserverapi/status
type AppStoreStatus int32

const (
	AppStoreStatusActive       AppStoreStatus = 1
	AppStoreStatusExpired      AppStoreStatus = 2
	AppStoreStatusBillingRetry AppStoreStatus = 3
	AppStoreStatusGracePeriod  AppStoreStatus = 4
	AppStoreStatusRevoked      AppStoreStatus = 5
)

// The values of AppStoreState.Environment that a production server can store.
const (
	AppStoreProduction = "Production"
	AppStoreSandbox    = "Sandbox"
)

// AppStoreState is the user's App Store subscription as last synced from
// Apple. Like BillingState it is server-managed: UpdateUser never writes it
// and it is not part of the user's JSON. Nil means the user has never started
// an App Store purchase.
type AppStoreState struct {
	// AccountToken is the random UUID that ties a purchase to this user
	// (Apple's appAccountToken). It exists before the first purchase.
	AccountToken          string         `bson:"accountToken,omitempty"`
	OriginalTransactionID string         `bson:"originalTransactionId,omitempty"`
	ProductID             string         `bson:"productId,omitempty"`
	Status                AppStoreStatus `bson:"status,omitempty"`
	ExpiresAt             time.Time      `bson:"expiresAt,omitempty"`
	GraceExpiresAt        time.Time      `bson:"graceExpiresAt,omitempty"`
	AutoRenew             bool           `bson:"autoRenew"`
	// RevokedAt records when Apple refunded or revoked the purchase. Status,
	// not RevokedAt, decides access.
	RevokedAt        time.Time `bson:"revokedAt,omitempty"`
	Environment      string    `bson:"environment,omitempty"`
	FirstPurchasedAt time.Time `bson:"firstPurchasedAt,omitempty"`
	SyncedAt         time.Time `bson:"syncedAt,omitempty"`
}

// Price is a recurring price as shown to clients.
type Price struct {
	UnitAmount    int64  `json:"unitAmount"`
	Currency      string `json:"currency"`
	Interval      string `json:"interval"`
	IntervalCount int64  `json:"intervalCount"`
}

// BillingView is the "billing" object of the user's JSON.
type BillingView struct {
	Enabled           bool          `json:"enabled"`
	CanManage         bool          `json:"canManage"`
	Status            BillingStatus `json:"status"`
	CurrentPeriodEnd  *time.Time    `json:"currentPeriodEnd"`
	CancelAtPeriodEnd bool          `json:"cancelAtPeriodEnd"`
	Price             *Price        `json:"price"`
	// TrialEndsAt is there only while a trial is what gives the user the paid
	// plan, so buying the plan removes it.
	TrialEndsAt *time.Time `json:"trialEndsAt,omitempty"`
	// Sources lists what gives the user the paid plan. It and AppStore are left
	// out unless App Store purchases are configured.
	Sources  []PlanSource  `json:"sources,omitempty"`
	AppStore *AppStoreView `json:"appStore,omitempty"`
}

// PlanSource is something that gives a user the paid plan.
type PlanSource string

const (
	PlanSourceGrandfathered PlanSource = "grandfathered"
	PlanSourceStripe        PlanSource = "stripe"
	PlanSourceAppStore      PlanSource = "apple"
)

// AppStoreView describes the user's App Store subscription to clients. The other
// fields of BillingView are about Stripe.
type AppStoreView struct {
	// Status is active, grace_period, billing_retry, expired or revoked.
	Status string `json:"status"`
	// AutoRenew means that Apple will charge the user again. We can't stop
	// that, so clients must warn her before she deletes her account.
	AutoRenew bool       `json:"autoRenew"`
	ExpiresAt *time.Time `json:"expiresAt"`
	// Sandbox marks a test purchase, for which nobody paid.
	Sandbox bool `json:"sandbox"`
}

// BillingUserStore is the part of the user store that the billing
// controller needs on top of UserStore.
type BillingUserStore interface {
	GetUserByBillingCustomerID(ctx context.Context, customerID string) (*User, error)
	GetUserByID(ctx context.Context, id string) (*User, error)
	// SetBillingCustomerID replaces the billing state only if the current
	// customer matches oldID (empty for initial creation). Returns the stored user.
	SetBillingCustomerID(ctx context.Context, key primitive.ObjectID, oldID, customerID string) (*User, error)
	// UpdateUserBilling overwrites the subscription fields of the billing
	// state of the user with the given customer ID, leaving the customer ID
	// alone.
	UpdateUserBilling(ctx context.Context, customerID string, state *BillingState) error
	AppStoreUserStore
}

// AppStoreUserStore finds and writes App Store subscriptions.
type AppStoreUserStore interface {
	GetUserByAppStoreTransaction(ctx context.Context, originalTransactionID string) (*User, error)
	GetUserByAppStoreToken(ctx context.Context, token string) (*User, error)
	EnsureAppStoreToken(ctx context.Context, key primitive.ObjectID, token string) (string, error)
	SaveAppStore(ctx context.Context, key primitive.ObjectID, replaces string, state *AppStoreState) (before *User, err error)
	MoveAppStore(ctx context.Context, from, to primitive.ObjectID, replaces string, state *AppStoreState) (before *User, err error)
	ListAppStoreUsers(ctx context.Context, environments []string) ([]*User, error)
}

// BillingEventStore remembers which provider events have been processed.
type BillingEventStore interface {
	IsEventProcessed(ctx context.Context, id string) (bool, error)
	MarkEventProcessed(ctx context.Context, id, typ string) error
}
