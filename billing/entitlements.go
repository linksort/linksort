// Package billing decides which features a user has and talks to the
// payment provider (Stripe, or a fake for development and tests).
package billing

import (
	"fmt"
	"net/http"
	"time"

	"github.com/linksort/linksort/errors"
	"github.com/linksort/linksort/model"
)

// PlusDisplayName is the name of the paid plan as shown to users. It is a
// placeholder that the owner may change here.
const PlusDisplayName = "Linksort Plus"

// FeaturePlans is the entitlements table: the cheapest plan that includes
// each feature. To move a feature between plans, change its line here.
// Every feature listed here is reported in the user's "features" object.
var FeaturePlans = map[model.Feature]model.Plan{
	model.FeatureAssistant: model.PlanPlus, // AI chat and link review
	model.FeatureAutoTags:  model.PlanPlus, // classification on save
	model.FeatureSummaries: model.PlanPlus, // AI summaries
}

// TrialLength is how long a new account has the paid plan for free.
const TrialLength = 7 * 24 * time.Hour

var featureNames = map[model.Feature]string{
	model.FeatureAssistant: "the AI assistant",
	model.FeatureAutoTags:  "automatic tagging",
	model.FeatureSummaries: "AI summaries",
}

// ErrCodeUpgradeRequired is the machine-readable code of the error returned
// when a user lacks a feature.
const ErrCodeUpgradeRequired = "upgrade_required"

// Entitlements answers whether a user has a feature. A nil *Entitlements,
// like one that is not Enabled, means billing is off and everyone has every
// feature, which is how Linksort behaved before billing existed.
type Entitlements struct {
	Enabled bool
	// GrandfatherBefore: users created before this instant have the paid
	// plan at no charge. Zero means nobody is grandfathered.
	GrandfatherBefore time.Time
	// TrialFrom: users created at or after this instant have the paid plan for
	// their first TrialLength. Zero means there are no trials.
	TrialFrom time.Time
	// Prices supplies the cached price shown to clients. Optional.
	Prices interface{ Price() *model.Price }
	// AppStore is set when App Store purchases are configured. Only then are
	// they described to clients.
	AppStore bool
	// RefuseSandbox stops sandbox purchases that were accepted before from
	// granting the paid plan.
	RefuseSandbox bool
	// Now is the clock; time.Now when nil.
	Now func() time.Time
}

func (e *Entitlements) now() time.Time {
	if e != nil && e.Now != nil {
		return e.Now()
	}

	return time.Now()
}

func (e *Entitlements) enabled() bool {
	return e != nil && e.Enabled
}

// Status returns the user's billing status and whether she has the paid plan.
// She has it if she is grandfathered, if either Stripe or the App Store
// grants it, or while she is on trial (see trialEnd). The status only ever
// describes grandfathering and the Stripe subscription, so it can be "none" or
// "canceled" for a user whose paid plan comes from the App Store (see
// AppStoreActive) or a trial. The rules, in order:
//
//   - Billing off: everyone has the paid plan.
//   - Created before GrandfatherBefore: "grandfathered", paid plan.
//   - active or trialing: paid plan. If the subscription is set to cancel at
//     the end of the period (cancel_at_period_end, or a cancel_at date) and
//     that moment has passed, it is reported as "canceled" without access,
//     in case the webhook announcing the end has not arrived yet.
//   - past_due: paid plan. Stripe is still retrying the renewal payment
//     (Smart Retries); access continues until Stripe gives up and moves the
//     subscription to canceled or unpaid according to the dashboard's
//     "manage failed payments" settings.
//   - unpaid or paused: reported as "past_due" (the user has to update their
//     payment method in the portal, not check out again) but without access.
//   - canceled: "canceled", no access. Stripe keeps a subscription
//     that is canceled at period end "active" until the period ends, so
//     access until the period end falls under the active rule above.
//   - incomplete, incomplete_expired, none: free.
func (e *Entitlements) Status(u *model.User) (model.BillingStatus, bool) {
	if !e.enabled() {
		return model.BillingStatusNone, true
	}

	status, owned := e.owned(u)

	return status, owned || !e.trialEnd(u).IsZero()
}

// owned is Status without the trial.
func (e *Entitlements) owned(u *model.User) (model.BillingStatus, bool) {
	createdAt := createdAt(u)
	if !e.GrandfatherBefore.IsZero() && !createdAt.IsZero() && createdAt.Before(e.GrandfatherBefore) {
		return model.BillingStatusGrandfathered, true
	}

	status, paid := e.subscriptionStatus(u.BillingState)

	return status, paid || e.AppStoreActive(u.AppStore)
}

// trialEnd returns when the user's trial ends, or zero if she isn't on one.
// It follows from the account's age, so nothing about it is stored.
func (e *Entitlements) trialEnd(u *model.User) time.Time {
	createdAt := createdAt(u)
	if e.TrialFrom.IsZero() || createdAt.IsZero() || createdAt.Before(e.TrialFrom) {
		return time.Time{}
	}

	end := createdAt.Add(TrialLength)
	if !e.now().Before(end) {
		return time.Time{}
	}

	return end
}

func createdAt(u *model.User) time.Time {
	if u.CreatedAt.IsZero() && !u.Key.IsZero() {
		// Very old documents may lack createdAt; the ObjectID has it.
		return u.Key.Timestamp()
	}

	return u.CreatedAt
}

// AppStoreActive reports whether the App Store subscription grants the paid
// plan: while Apple says it is active or in the billing grace period. As with
// Stripe, one that is due to renew keeps access past the end of its period,
// in case the news of the renewal is late, but one that won't renew does not.
// The grace period ends on time either way. Billing retry without a grace
// period, expired, revoked and unknown statuses grant nothing.
func (e *Entitlements) AppStoreActive(st *model.AppStoreState) bool {
	if st == nil || e.refused(st) {
		return false
	}

	switch st.Status {
	case model.AppStoreStatusActive:
		return st.AutoRenew || e.now().Before(st.ExpiresAt)
	case model.AppStoreStatusGracePeriod:
		return e.now().Before(st.GraceExpiresAt)
	default:
		return false
	}
}

func (e *Entitlements) refused(st *model.AppStoreState) bool {
	return e != nil && e.RefuseSandbox && st.Environment == model.AppStoreSandbox
}

// appStoreView returns nil if the user never bought in the App Store.
func (e *Entitlements) appStoreView(st *model.AppStoreState) *model.AppStoreView {
	if st == nil || st.OriginalTransactionID == "" || e.refused(st) {
		return nil
	}

	v := &model.AppStoreView{AutoRenew: st.AutoRenew, Sandbox: st.Environment == model.AppStoreSandbox}
	if !st.ExpiresAt.IsZero() {
		t := st.ExpiresAt.UTC()
		v.ExpiresAt = &t
	}

	switch active := e.AppStoreActive(st); {
	case st.Status == model.AppStoreStatusActive && active:
		v.Status = "active"
	case st.Status == model.AppStoreStatusGracePeriod && active:
		v.Status = "grace_period"
	case st.Status == model.AppStoreStatusGracePeriod, st.Status == model.AppStoreStatusBillingRetry:
		v.Status = "billing_retry"
	case st.Status == model.AppStoreStatusRevoked:
		v.Status, v.AutoRenew = "revoked", false
	default:
		v.Status, v.AutoRenew = "expired", false
	}

	return v
}

// sources returns what gives the user the paid plan.
func (e *Entitlements) sources(u *model.User, status model.BillingStatus) []model.PlanSource {
	var out []model.PlanSource
	if status == model.BillingStatusGrandfathered {
		out = append(out, model.PlanSourceGrandfathered)
	}
	if _, paid := e.subscriptionStatus(u.BillingState); paid {
		out = append(out, model.PlanSourceStripe)
	}
	if e.AppStoreActive(u.AppStore) {
		out = append(out, model.PlanSourceAppStore)
	}

	return out
}

func (e *Entitlements) subscriptionStatus(st *model.BillingState) (model.BillingStatus, bool) {
	if st == nil {
		return model.BillingStatusNone, false
	}

	switch st.Status {
	case "active", "trialing":
		if st.CancelAtPeriodEnd && !st.CurrentPeriodEnd.IsZero() && !e.now().Before(st.CurrentPeriodEnd) {
			return model.BillingStatusCanceled, false
		}

		return model.BillingStatus(st.Status), true
	case "past_due":
		return model.BillingStatusPastDue, true
	case "unpaid", "paused":
		return model.BillingStatusPastDue, false
	case "canceled":
		return model.BillingStatusCanceled, false
	default:
		return model.BillingStatusNone, false
	}
}

// CanManage checks the subscription, not the plan: grandfathering doesn't
// stop Stripe billing. Active and trialing subscriptions can be managed
// until cancellation takes effect, as can past_due, unpaid and paused ones.
func (e *Entitlements) CanManage(u *model.User) bool {
	st := u.BillingState
	if !e.enabled() || st == nil || st.CustomerID == "" || !IsOngoing(st.Status) {
		return false
	}

	status, _ := e.subscriptionStatus(st)

	return status != model.BillingStatusCanceled
}

// Plan returns the user's effective plan.
func (e *Entitlements) Plan(u *model.User) model.Plan {
	if _, paid := e.Status(u); paid {
		return model.PlanPlus
	}

	return model.PlanFree
}

// Has reports whether the user has the feature. This is the one function
// that every gate goes through.
func (e *Entitlements) Has(u *model.User, f model.Feature) bool {
	plan, ok := FeaturePlans[f]
	if !ok {
		// An unknown feature is a programming error; fail closed only when
		// billing is on.
		return !e.enabled()
	}

	return plan == model.PlanFree || e.Plan(u) == model.PlanPlus
}

// Require returns a 402 error carrying the upgrade_required code and the
// feature name when the user lacks the feature, and nil otherwise.
func (e *Entitlements) Require(u *model.User, f model.Feature) error {
	if e.Has(u, f) {
		return nil
	}

	name := featureNames[f]
	if name == "" {
		name = string(f)
	}

	return errors.E(
		errors.Opf("billing.Require(%q)", f),
		errors.Strf("user %s lacks feature %s", u.ID, f),
		http.StatusPaymentRequired,
		errors.M{
			"message": fmt.Sprintf("Upgrade to %s to use %s.", PlusDisplayName, name),
			"code":    ErrCodeUpgradeRequired,
			"feature": string(f),
		})
}

// Features returns the user's features as reported to clients.
func (e *Entitlements) Features(u *model.User) map[model.Feature]bool {
	out := make(map[model.Feature]bool, len(FeaturePlans))
	for f := range FeaturePlans {
		out[f] = e.Has(u, f)
	}

	return out
}

// Decorate fills in the user's computed Plan, Features and Billing fields.
func (e *Entitlements) Decorate(u *model.User) {
	if u == nil {
		return
	}

	status, _ := e.Status(u)
	u.Plan = e.Plan(u)
	u.Features = e.Features(u)
	u.Billing = &model.BillingView{Enabled: e.enabled(), Status: status}

	if !e.enabled() {
		return
	}

	u.Billing.CanManage = e.CanManage(u)
	if st := u.BillingState; st != nil && (u.Billing.CanManage || status == model.BillingStatusCanceled) {
		u.Billing.CancelAtPeriodEnd = st.CancelAtPeriodEnd
		if !st.CurrentPeriodEnd.IsZero() {
			t := st.CurrentPeriodEnd.UTC()
			u.Billing.CurrentPeriodEnd = &t
		}
	}

	if _, owned := e.owned(u); !owned {
		if end := e.trialEnd(u); !end.IsZero() {
			end = end.UTC()
			u.Billing.TrialEndsAt = &end
		}
	}

	if e.AppStore {
		u.Billing.Sources = e.sources(u, status)
		u.Billing.AppStore = e.appStoreView(u.AppStore)
	}

	if e.Prices != nil {
		u.Billing.Price = e.Prices.Price()
	}
}
