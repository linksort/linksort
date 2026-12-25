package controller

import (
	"context"
	"net/http"
	"slices"
	"strings"
	"time"

	"github.com/linksort/linksort/appstore"
	"github.com/linksort/linksort/billing"
	"github.com/linksort/linksort/db"
	"github.com/linksort/linksort/errors"
	"github.com/linksort/linksort/log"
	"github.com/linksort/linksort/model"
	"github.com/linksort/linksort/random"
)

const (
	appStoreResyncDelay    = 2 * time.Minute
	appStoreResyncInterval = 24 * time.Hour
	appStoreResyncTimeout  = time.Hour
	// appStoreHistory is how far back a resync looks for notifications that
	// didn't reach us. Apple stops retrying before that.
	appStoreHistory = 7 * 24 * time.Hour
)

// Refusals. The client did nothing wrong that a retry could fix, so
// notifications that run into one are acknowledged.
var (
	errAppStoreTaken = refusal("the App Store subscription belongs to another account",
		"This subscription belongs to another Linksort account. Sign in to that account to use it.")
	errAppStoreSecond = refusal("the account has another App Store subscription",
		"Your account already has an App Store subscription from another Apple Account.")
	errAppStoreFamily = refusal("the App Store subscription is shared by a family member",
		billing.PlusDisplayName+" can't be shared through Family Sharing.")
	errAppStorePlus = refusal("subscribed in the App Store",
		"You already have a subscription. You subscribed in the App Store.")
)

func refusal(reason, message string) error {
	return errors.E("billing: App Store", errors.Str(reason), http.StatusConflict, errors.M{"message": message})
}

func isRefusal(err error) bool {
	return errors.Is(err, errAppStoreTaken) || errors.Is(err, errAppStoreSecond) || errors.Is(err, errAppStoreFamily)
}

// AppStore configures purchases in the App Store.
//
// Signed data from a client or a notification only says which subscription to
// ask Apple about. What Apple answers is what counts, so the order in which
// things arrive doesn't matter and repeating them is harmless.
//
// Errors on these paths reach alarms, so they leave out transaction and user IDs.
type AppStore struct {
	// ProductID is the product on sale. The verifier has all that ever were.
	ProductID string
	Verifier  *appstore.Verifier
	// Clients has a client for each environment that purchases are accepted from.
	Clients map[appstore.Environment]*appstore.Client
}

func (b *Billing) appStoreEnabled() bool {
	return b.enabled() && b.AppStore != nil
}

// AppStoreStart is called before a purchase. It returns the product to buy and
// the account token to buy it with, or an error if the user has Plus already.
func (b *Billing) AppStoreStart(ctx context.Context, u *model.User) (productID, token string, err error) {
	op := errors.Op("billing: controller.Billing.AppStoreStart")

	if !b.appStoreEnabled() {
		return "", "", errBillingOff(op)
	}
	if err := b.refuseGrandfathered(u); err != nil {
		return "", "", errors.E(op, err)
	}
	if err := b.refuseAppStorePlus(ctx, u); err != nil {
		return "", "", errors.E(op, err)
	}

	if st := u.BillingState; st != nil && st.CustomerID != "" {
		syncErr := b.SyncCustomer(ctx, st.CustomerID)
		if syncErr != nil && !errors.Is(syncErr, billing.ErrCustomerMissing) {
			return "", "", errors.E(op, syncErr)
		}
		fresh, err := b.Store.GetUserByBillingCustomerID(ctx, st.CustomerID)
		if err != nil {
			return "", "", errors.E(op, err)
		}
		// A customer that Stripe doesn't have can't have a subscription.
		if syncErr == nil && b.Entitlements.CanManage(fresh) {
			return "", "", errors.E(op, errors.Str("subscribed through Stripe"), http.StatusConflict,
				errors.M{"message": "You already have a subscription. You subscribed on linksort.com."})
		}
	}

	token, err = b.Store.EnsureAppStoreToken(ctx, u.Key, random.UUID())
	if err != nil {
		return "", "", errors.E(op, err)
	}

	return b.AppStore.ProductID, token, nil
}

// AppStoreTransaction links the subscription of a transaction that the client
// got from the App Store to the user: after a purchase, when it changed, or to
// restore it.
func (b *Billing) AppStoreTransaction(ctx context.Context, u *model.User, signed string) error {
	op := errors.Op("billing: controller.Billing.AppStoreTransaction")

	if !b.appStoreEnabled() {
		return errBillingOff(op)
	}

	t, err := b.AppStore.Verifier.Transaction(signed)
	if err != nil {
		return b.verifyError(op, err)
	}

	r := &appStoreReading{at: time.Now(), sub: xcodeSubscription(t)}
	if t.Environment != appstore.Xcode {
		if r, err = b.readAppStore(ctx, t.Environment, t.OriginalTransactionID); err != nil {
			return errors.E(op, err)
		}
	}

	// Apple's copy has the current token.
	t = r.sub.Transaction
	owner, from, err := b.appStoreBuyer(ctx, r)
	if err != nil {
		return errors.E(op, err)
	}
	if owner != nil && owner.Key != u.Key {
		return errors.E(op, errAppStoreTaken)
	}

	// Without an owner this is a purchase from outside the app, or one whose
	// account was deleted, and the user claims it.
	token, err := b.Store.EnsureAppStoreToken(ctx, u.Key, random.UUID())
	if err != nil {
		return errors.E(op, err)
	}
	if err := b.saveAppStore(ctx, u, from, r); err != nil {
		return errors.E(op, err)
	}

	// The purchase is stored, so problems from here on are ours alone.
	if err := b.settleStores(ctx, u); err != nil {
		log.AlarmWithContext(ctx, errors.E(op, err))
	}
	// Not once it has ended: someone may be buying it again, with her own token.
	if client := b.AppStore.Clients[t.Environment]; client != nil && !strings.EqualFold(t.AppAccountToken, token) &&
		b.Entitlements.AppStoreActive(u.AppStore) && u.AppStore.OriginalTransactionID == t.OriginalTransactionID {
		if err := client.SetAppAccountToken(ctx, t.OriginalTransactionID, token); err != nil {
			log.AlarmWithContext(ctx, errors.E(op, err))
		}
	}

	return nil
}

// HandleAppStoreNotification processes the signedPayload of an App Store Server
// Notification. If it returns an error with a 5xx status, Apple tries again.
func (b *Billing) HandleAppStoreNotification(ctx context.Context, signed string) error {
	op := errors.Op("billing: controller.Billing.HandleAppStoreNotification")

	if !b.appStoreEnabled() {
		return errBillingOff(op)
	}

	logger := log.FromContext(ctx)

	n, err := b.AppStore.Verifier.Notification(signed)
	if errors.Is(err, appstore.ErrWrongEnvironment) {
		logger.Print("billing: ignoring an App Store notification from an environment that isn't accepted")

		return nil
	}
	if err != nil {
		return b.verifyError(op, err)
	}

	id := "apple:" + n.UUID
	done, err := b.EventStore.IsEventProcessed(ctx, id)
	if err != nil {
		return errors.E(op, err)
	}
	if done {
		return nil
	}

	if n.Transaction != nil {
		owner, err := b.appStoreOwner(ctx, n.Transaction)
		if err != nil {
			return errors.E(op, err)
		}
		if owner == nil {
			logger.Printf("billing: no account for App Store notification %s", n.Type)
		} else if err := b.syncAppStore(ctx, n.Transaction.Environment, n.Transaction.OriginalTransactionID); isRefusal(err) {
			logger.Printf("billing: refused App Store notification %s: %v", n.Type, err)
		} else if err != nil {
			return errors.E(op, err)
		}
	}

	logger.Printf("billing: processed App Store notification %s %s", n.Type, n.Subtype)

	return errors.Wrap(op, b.EventStore.MarkEventProcessed(ctx, id, n.Type))
}

// verifyError tells apart what isn't from Apple and what is, but is about a
// product that is missing from our settings. We must fix the latter.
func (b *Billing) verifyError(op errors.Op, err error) error {
	if errors.Is(err, appstore.ErrWrongProduct) {
		return errors.E(op, err)
	}

	return errors.E(op, err, http.StatusBadRequest, errors.M{"message": "This purchase could not be verified."})
}

// appStoreOwner returns the user that the subscription is linked to or else was
// bought for, or nil if there is none.
func (b *Billing) appStoreOwner(ctx context.Context, t *appstore.Transaction) (*model.User, error) {
	u, err := b.Store.GetUserByAppStoreTransaction(ctx, t.OriginalTransactionID)
	if errors.Is(err, db.ErrNoDocuments) {
		u, err = b.Store.GetUserByAppStoreToken(ctx, t.AppAccountToken)
	}
	if errors.Is(err, db.ErrNoDocuments) {
		return nil, nil
	}

	return u, err
}

// appStoreBuyer returns the user that Apple's reading is for. That is its owner,
// unless another user bought the subscription again after it had ended: the
// customer keeps the original transaction ID when she uses the app with another
// account. Then from is the owner, who must lose it.
func (b *Billing) appStoreBuyer(ctx context.Context, r *appStoreReading) (buyer, from *model.User, err error) {
	op := errors.Op("controller.Billing.appStoreBuyer")
	t := r.sub.Transaction

	owner, err := b.appStoreOwner(ctx, t)
	if err != nil {
		return nil, nil, errors.E(op, err)
	}
	client := b.AppStore.Clients[t.Environment]
	if owner == nil || client == nil || owner.AppStore.Environment != string(t.Environment) ||
		strings.EqualFold(owner.AppStore.AccountToken, t.AppAccountToken) {
		return owner, nil, nil
	}

	buyer, err = b.Store.GetUserByAppStoreToken(ctx, t.AppAccountToken)
	if errors.Is(err, db.ErrNoDocuments) {
		return owner, nil, nil
	}
	if err != nil {
		return nil, nil, errors.E(op, err)
	}

	transactions, err := client.Transactions(ctx, t.OriginalTransactionID)
	if err != nil {
		return nil, nil, errors.E(op, err)
	}
	if !slices.ContainsFunc(transactions, func(old *appstore.Transaction) bool { return old.TransactionID == t.TransactionID }) {
		return nil, nil, errors.E(op, errors.Str("Apple's transaction history is behind"))
	}
	if boughtAfterEnd(transactions, t.AppAccountToken) {
		return buyer, owner, nil
	}
	if r.sub.Status == appstore.StatusActive && t.Environment == appstore.Production {
		log.AlarmWithContext(ctx, errors.E(op, errors.Str("billing: an App Store subscription was bought for another account than the one that has it")))
	}

	return owner, nil, nil
}

// boughtAfterEnd reports whether the latest of a subscription's transactions
// goes back to a purchase with the given token, made when the subscription had
// ended. Transactions are sorted from new to old.
func boughtAfterEnd(transactions []*appstore.Transaction, token string) bool {
	for i, t := range transactions {
		if i == len(transactions)-1 || !strings.EqualFold(t.AppAccountToken, token) {
			return false
		}
		before := transactions[i+1]
		end := before.ExpiresDate
		// A refund can also come after the period has ended.
		if !before.RevocationDate.IsZero() && before.RevocationDate.Before(end.Time) {
			end = before.RevocationDate
		}
		// An upgrade is a purchase too, but the subscription goes on.
		if t.Reason == "PURCHASE" && !before.IsUpgraded && !end.After(t.PurchaseDate.Time) {
			return true
		}
	}

	return false
}

// appStoreReading is what Apple said about a subscription.
type appStoreReading struct {
	sub appstore.Subscription
	// at is when we asked.
	at time.Time
}

func (b *Billing) readAppStore(ctx context.Context, env appstore.Environment, originalTransactionID string) (*appStoreReading, error) {
	op := errors.Op("controller.Billing.readAppStore")

	client := b.AppStore.Clients[env]
	if client == nil {
		return nil, errors.E(op, appstore.ErrWrongEnvironment)
	}

	// Taken before reading, so that a concurrent sync that read later wins.
	at := time.Now()

	subs, err := client.Subscriptions(ctx, originalTransactionID)
	if err != nil {
		return nil, errors.E(op, err)
	}

	for _, sub := range subs {
		if sub.Transaction.OriginalTransactionID != originalTransactionID {
			continue
		}
		if sub.Transaction.OwnershipType == "FAMILY_SHARED" {
			return nil, errAppStoreFamily
		}

		return &appStoreReading{sub: sub, at: at}, nil
	}

	return nil, errors.E(op, errors.Str("Apple didn't return the subscription"))
}

// xcodeSubscription makes do with the transaction itself. Purchases in Xcode's
// local store are unknown to Apple; the verifier refuses them in production.
func xcodeSubscription(t *appstore.Transaction) appstore.Subscription {
	status := appstore.StatusActive
	if !t.RevocationDate.IsZero() {
		status = appstore.StatusRevoked
	} else if !time.Now().Before(t.ExpiresDate.Time) {
		status = appstore.StatusExpired
	}

	return appstore.Subscription{Status: status, Transaction: t, RenewalInfo: new(appstore.RenewalInfo)}
}

// refreshAppStore reads the subscription from Apple and stores it. It returns
// the user that has it, or nil if there is none.
func (b *Billing) refreshAppStore(ctx context.Context, env appstore.Environment, originalTransactionID string) (*model.User, error) {
	r, err := b.readAppStore(ctx, env, originalTransactionID)
	if err != nil {
		return nil, err
	}
	u, from, err := b.appStoreBuyer(ctx, r)
	if err != nil || u == nil {
		return nil, err
	}

	return u, b.saveAppStore(ctx, u, from, r)
}

func (b *Billing) syncAppStore(ctx context.Context, env appstore.Environment, originalTransactionID string) error {
	u, err := b.refreshAppStore(ctx, env, originalTransactionID)
	if err != nil || u == nil {
		return err
	}

	return b.settleStores(ctx, u)
}

// saveAppStore stores what Apple said as the user's subscription, and updates u
// from the database. It takes the subscription from the user from, unless that
// is nil. If u has another subscription, that one stays unless the new one gives
// her more.
func (b *Billing) saveAppStore(ctx context.Context, u, from *model.User, r *appStoreReading) error {
	op := errors.Op("controller.Billing.saveAppStore")
	t := r.sub.Transaction
	production := t.Environment == appstore.Production

	st := &model.AppStoreState{
		OriginalTransactionID: t.OriginalTransactionID,
		ProductID:             t.ProductID,
		Status:                model.AppStoreStatus(r.sub.Status),
		ExpiresAt:             t.ExpiresDate.Time,
		GraceExpiresAt:        r.sub.RenewalInfo.GracePeriodExpiresDate.Time,
		AutoRenew:             r.sub.RenewalInfo.AutoRenewStatus == 1,
		RevokedAt:             t.RevocationDate.Time,
		Environment:           string(t.Environment),
		SyncedAt:              r.at,
	}
	if production {
		st.FirstPurchasedAt = t.OriginalPurchaseDate.Time
		if from != nil {
			st.FirstPurchasedAt = t.PurchaseDate.Time
		}
	}

	replaces := ""
	if cur := u.AppStore; cur != nil {
		if !cur.FirstPurchasedAt.IsZero() {
			st.FirstPurchasedAt = cur.FirstPurchasedAt
		}
		if cur.OriginalTransactionID != "" && cur.OriginalTransactionID != st.OriginalTransactionID {
			if !b.Entitlements.AppStoreActive(st) {
				return nil
			}
			// A real purchase replaces a test one.
			if b.Entitlements.AppStoreActive(cur) && (!production || cur.Environment == model.AppStoreProduction) {
				if production {
					log.AlarmWithContext(ctx, errors.E(op, errors.Str("billing: an account pays for two App Store subscriptions")))
				}

				return errAppStoreSecond
			}
			replaces = cur.OriginalTransactionID
		}
	}

	var before *model.User
	var err error
	if from == nil {
		before, err = b.Store.SaveAppStore(ctx, u.Key, replaces, st)
	} else {
		before, err = b.Store.MoveAppStore(ctx, from.Key, u.Key, replaces, st)
	}
	if errors.Is(err, db.ErrAppStoreTaken) {
		return errAppStoreTaken
	}
	if err != nil {
		return errors.E(op, err)
	}

	stored, err := b.Store.GetUserByAppStoreTransaction(ctx, st.OriginalTransactionID)
	if from != nil && (errors.Is(err, db.ErrNoDocuments) || err == nil && stored.Key != u.Key) {
		// Not a refusal: she paid, and must get it when Apple or she tries again.
		return errors.E(op, errors.Str("an account changed while it got an App Store subscription"))
	}
	if errors.Is(err, db.ErrNoDocuments) {
		// A concurrent request linked another one, or the account was deleted.
		return errAppStoreSecond
	}
	if err != nil {
		return errors.E(op, err)
	}
	if stored.Key != u.Key {
		return errAppStoreTaken
	}
	u.AppStore, u.BillingState = stored.AppStore, stored.BillingState

	if production && before != nil && before.AppStore.FirstPurchasedAt.IsZero() &&
		(t.AppAccountToken == "" || strings.EqualFold(t.AppAccountToken, u.AppStore.AccountToken)) {
		// Counts sales: not renewals, test purchases, or purchases that a
		// deleted account made.
		log.FromContext(ctx).Printf("billing: first App Store purchase of %s", st.ProductID)
	}

	return nil
}

// settleStores deals with a user whose Plus from the App Store may meet a Stripe
// subscription: she must not pay on a checkout page that is still open.
func (b *Billing) settleStores(ctx context.Context, u *model.User) error {
	if !b.Entitlements.AppStoreActive(u.AppStore) || u.BillingState == nil || u.BillingState.CustomerID == "" {
		return nil
	}

	b.warnBothStores(ctx, u)

	return b.Provider.ExpireCheckouts(ctx, u.BillingState.CustomerID)
}

// warnBothStores raises an alarm if the user pays in both stores. No lock spans
// the two, so this can happen. She keeps Plus, and we cancel and refund the
// Stripe subscription by hand, since only Apple can refund the other.
func (b *Billing) warnBothStores(ctx context.Context, u *model.User) {
	if !b.Entitlements.AppStoreActive(u.AppStore) || !b.Entitlements.CanManage(u) ||
		u.AppStore.Environment != model.AppStoreProduction {
		return
	}

	// The log has the customer; the alarm leads there.
	log.FromContext(ctx).Printf("billing: customer %s pays in both stores", u.BillingState.CustomerID)
	log.AlarmWithContext(ctx, errors.E("controller.Billing.warnBothStores",
		errors.Str("billing: an account pays in both stores; cancel and refund the Stripe subscription")))
}

// refuseAppStorePlus returns an error if the user has Plus from the App Store. A
// subscription on record is read from Apple first: news of its end or renewal
// may be late.
func (b *Billing) refuseAppStorePlus(ctx context.Context, u *model.User) error {
	op := errors.Op("controller.Billing.refuseAppStorePlus")

	if st := u.AppStore; b.AppStore != nil && st != nil && b.AppStore.Clients[appstore.Environment(st.Environment)] != nil {
		owner, err := b.refreshAppStore(ctx, appstore.Environment(st.Environment), st.OriginalTransactionID)
		switch {
		case err != nil && !b.Entitlements.AppStoreActive(st):
			return errors.E(op, err)
		case err == nil && owner != nil && owner.Key == u.Key:
			u.AppStore, u.BillingState = owner.AppStore, owner.BillingState
		case err == nil:
			u.AppStore = nil // someone else bought it after it had ended
		}
	}

	if b.Entitlements.AppStoreActive(u.AppStore) {
		return errors.E(op, errAppStorePlus)
	}

	return nil
}

// RunAppStoreResync runs ResyncAppStore soon and then daily, until ctx is done.
// It returns at once if App Store purchases are off.
func (b *Billing) RunAppStoreResync(ctx context.Context) {
	if !b.appStoreEnabled() {
		return
	}

	for delay := appStoreResyncDelay; ; delay = appStoreResyncInterval {
		select {
		case <-ctx.Done():
			return
		case <-time.After(delay):
		}

		func() {
			defer func() {
				if p := recover(); p != nil {
					log.AlarmWithContext(ctx, errors.Strf("billing: App Store resync panicked: %v", p))
				}
			}()

			runCtx, cancel := context.WithTimeout(ctx, appStoreResyncTimeout)
			defer cancel()

			if err := b.ResyncAppStore(runCtx); err != nil {
				log.AlarmWithContext(ctx, err)
			}
		}()
	}
}

// ResyncAppStore reads every subscription that hasn't ended from Apple, and
// processes the notifications that failed to reach us. It goes on after a
// failure, unless Apple says that we ask too much, and returns the first one.
func (b *Billing) ResyncAppStore(ctx context.Context) error {
	op := errors.Op("billing: controller.Billing.ResyncAppStore")

	if !b.appStoreEnabled() {
		return nil
	}

	var (
		first            error
		checks, failures int
	)
	// record returns false if the resync must stop.
	record := func(err error) bool {
		checks++
		if err == nil {
			return true
		}
		failures++
		if first == nil {
			first = err
		}
		var apiErr *appstore.APIError

		return ctx.Err() == nil && !(errors.As(err, &apiErr) && apiErr.HTTPStatus == http.StatusTooManyRequests)
	}
	result := func() error {
		log.FromContext(ctx).Printf("billing: App Store resync made %d checks, %d failed", checks, failures)
		if first == nil {
			return nil
		}

		return errors.E(op, errors.Strf("%d of %d checks failed, the first with: %w", failures, checks, first))
	}

	var environments []string
	for env := range b.AppStore.Clients {
		environments = append(environments, string(env))
	}
	users, err := b.Store.ListAppStoreUsers(ctx, environments)
	if err != nil {
		return errors.E(op, err)
	}
	for _, u := range users {
		if !record(b.syncAppStore(ctx, appstore.Environment(u.AppStore.Environment), u.AppStore.OriginalTransactionID)) {
			return result()
		}
	}

	now := time.Now()
	query := appstore.NotificationHistoryQuery{Start: now.Add(-appStoreHistory), End: now, OnlyFailures: true}
	for _, client := range b.AppStore.Clients {
		for page := ""; ; {
			res, err := client.NotificationHistory(ctx, query, page)
			if err != nil {
				if !record(err) {
					return result()
				}

				break
			}
			for _, signed := range res.SignedPayloads {
				if !record(b.HandleAppStoreNotification(ctx, signed)) {
					return result()
				}
			}
			if page = res.NextPage; page == "" {
				break
			}
		}
	}

	return result()
}
