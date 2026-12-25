package integ_test

import (
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"path"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"go.mongodb.org/mongo-driver/bson"
	"go.mongodb.org/mongo-driver/bson/primitive"

	"github.com/linksort/linksort/appstore"
	"github.com/linksort/linksort/appstore/appstoretest"
	"github.com/linksort/linksort/billing"
	"github.com/linksort/linksort/controller"
	"github.com/linksort/linksort/handler"
	"github.com/linksort/linksort/log/logtest"
	"github.com/linksort/linksort/model"
	"github.com/linksort/linksort/testutil"
)

var nextTransactionID atomic.Int64

func init() { nextTransactionID.Store(time.Now().UnixNano()) }

// appStoreEnv is a server with App Store purchases on, next to a fake App Store.
type appStoreEnv struct {
	*testutil.BillingEnv
	store *appstoretest.Store
	// jobs is what runs the server's resync.
	jobs *controller.Billing
}

// newAppStoreEnv accepts purchases from the given environments. If change isn't
// nil, it can alter the config.
func newAppStoreEnv(t *testing.T, change func(*handler.BillingConfig), accept ...appstore.Environment) *appStoreEnv {
	t.Helper()

	e := &appStoreEnv{store: appstoretest.New(t)}
	cfg := e.store.VerifierConfig()
	cfg.Environments = accept
	// Xcode signs with a single certificate instead of a chain.
	cfg.TestCertificates = append(cfg.TestCertificates, e.store.Chain.Certs[0])
	verifier, err := appstore.NewVerifier(cfg)
	if err != nil {
		t.Fatal(err)
	}
	clients := map[appstore.Environment]*appstore.Client{}
	for _, env := range accept {
		if env == appstore.Xcode {
			continue
		}
		if clients[env], err = appstore.NewClient(e.store.ClientConfig(env), verifier); err != nil {
			t.Fatal(err)
		}
	}

	e.BillingEnv = testutil.BillingHandlerWith(t, grandfatherCutoff, func(c *handler.BillingConfig) {
		c.AppStore = &controller.AppStore{ProductID: appstoretest.ProductID, Verifier: verifier, Clients: clients}
		if change != nil {
			change(c)
		}
		e.jobs = handler.NewBilling(*c)
	})

	return e
}

func newSubscription(env appstore.Environment) appstore.Subscription {
	return appstoretest.NewSubscription(env, fmt.Sprint(nextTransactionID.Add(1)))
}

// send posts a transaction as the user's app does.
func (e *appStoreEnv) send(t *testing.T, u *model.User, sub appstore.Subscription, status int) {
	t.Helper()

	body := fmt.Sprintf(`{"signedTransaction":%q}`, e.store.Chain.Sign(sub.Transaction))
	expectStatus(t, call(t, e.Handler, http.MethodPost, "/api/billing/apple/transactions", u, body), status)
}

// notify posts a notification as Apple does.
func (e *appStoreEnv) notify(t *testing.T, signed string, status int) {
	t.Helper()

	body := fmt.Sprintf(`{"signedPayload":%q,"fieldFromTheFuture":1}`, signed)
	expectStatus(t, call(t, e.Handler, http.MethodPost, "/api/billing/apple/notifications", nil, body), status)
}

// buy takes the user through a purchase in the app.
func (e *appStoreEnv) buy(t *testing.T, u *model.User, env appstore.Environment) appstore.Subscription {
	t.Helper()

	rec := call(t, e.Handler, http.MethodPost, "/api/billing/apple/start", u, "")
	expectStatus(t, rec, http.StatusOK)
	got := decode(t, rec)
	assertEqual(t, got["productId"], appstoretest.ProductID)

	sub := newSubscription(env)
	sub.Transaction.AppAccountToken = got["appAccountToken"].(string)
	e.store.SetSubscription(sub)
	e.send(t, u, sub, http.StatusNoContent)

	return sub
}

func (e *appStoreEnv) expectPlan(t *testing.T, u *model.User, plan string) obj {
	t.Helper()

	got := getUserJSON(t, e.Handler, u)
	if got["plan"] != plan {
		t.Fatalf("want plan %q, got %v", plan, got["plan"])
	}

	return got["billing"].(obj)
}

// with returns a changed copy.
func with(sub appstore.Subscription, change func(*appstore.Subscription)) appstore.Subscription {
	tx, renewal := *sub.Transaction, *sub.RenewalInfo
	sub.Transaction, sub.RenewalInfo = &tx, &renewal
	change(&sub)

	return sub
}

func expired(sub appstore.Subscription) appstore.Subscription {
	return with(sub, func(s *appstore.Subscription) {
		s.Status = appstore.StatusExpired
		s.Transaction.ExpiresDate.Time = time.Now().Add(-time.Hour)
		s.RenewalInfo.AutoRenewStatus = 0
	})
}

func revoked(sub appstore.Subscription) appstore.Subscription {
	return with(sub, func(s *appstore.Subscription) {
		s.Status = appstore.StatusRevoked
		s.Transaction.RevocationDate.Time = time.Now().Add(-time.Minute)
	})
}

func appStoreField(t *testing.T, u *model.User, field string) any {
	t.Helper()

	record, _ := testutil.RawUser(t, context.Background(), u)["appStore"].(bson.M)

	return record[field]
}

func TestAppStoreOffByDefault(t *testing.T) {
	ctx := context.Background()
	env := testutil.BillingHandler(t, grandfatherCutoff)
	u, _ := testutil.NewUser(t, ctx)

	for route, body := range map[string]string{
		"start": "", "transactions": `{"signedTransaction":"x"}`, "notifications": `{"signedPayload":"x"}`,
	} {
		expectStatus(t, call(t, env.Handler, http.MethodPost, "/api/billing/apple/"+route, u, body), http.StatusNotFound)
	}
	if _, ok := testutil.RawUser(t, ctx, u)["appStore"]; ok {
		t.Error("nothing may be stored")
	}

	b := getUserJSON(t, env.Handler, u)["billing"].(obj)
	for _, field := range []string{"sources", "appStore"} {
		if _, ok := b[field]; ok {
			t.Errorf("the user must not have billing.%s", field)
		}
	}

	off := handler.NewBilling(handler.BillingConfig{})
	if err := off.ResyncAppStore(ctx); err != nil {
		t.Error(err)
	}
	off.RunAppStoreResync(ctx) // returns at once
}

func TestAppStoreRoutesNeedASession(t *testing.T) {
	e := newAppStoreEnv(t, nil, appstore.Production)
	for _, route := range []string{"start", "transactions"} {
		expectStatus(t, call(t, e.Handler, http.MethodPost, "/api/billing/apple/"+route, nil, "{}"), http.StatusUnauthorized)
	}
}

func TestAppStorePurchase(t *testing.T) {
	ctx := context.Background()
	logged := logtest.Capture(t)
	alarms := testutil.CaptureAlarms(t)
	e := newAppStoreEnv(t, nil, appstore.Production, appstore.Sandbox)
	u, _ := testutil.NewUser(t, ctx)
	e.expectPlan(t, u, "free")

	sub := e.buy(t, u, appstore.Production)
	b := e.expectPlan(t, u, "plus")
	assertEqual(t, b["sources"], []any{"apple"})
	assertEqual(t, b["appStore"], obj{
		"status": "active", "autoRenew": true, "sandbox": false,
		"expiresAt": sub.Transaction.ExpiresDate.UTC().Format("2006-01-02T15:04:05.999Z07:00"),
	})
	assertEqual(t, b["status"], "none")
	expectStatus(t, call(t, e.Handler, http.MethodPost, "/api/conversations", u, "{}"), http.StatusCreated)

	// Repeats, from the app and from Apple, change nothing and are one sale.
	record := func() obj {
		b, _ := json.Marshal(testutil.RawUser(t, ctx, u)["appStore"])
		var out obj
		_ = json.Unmarshal(b, &out)
		delete(out, "syncedAt")

		return out
	}
	before := record()
	e.send(t, u, sub, http.StatusNoContent)
	signed := e.store.Notify(sub.Transaction.TransactionID, "SUBSCRIBED", sub)
	e.notify(t, signed, http.StatusNoContent)
	e.store.FailWith(func(http.ResponseWriter, *http.Request) { t.Error("a repeat must not reach Apple") })
	e.notify(t, signed, http.StatusNoContent)
	e.store.FailWith(nil)
	assertEqual(t, record(), before)
	assertEqual(t, strings.Count(logged.String(), "first App Store purchase of "+appstoretest.ProductID), 1)

	// She has it already, so she can't buy it again.
	expectStatus(t, call(t, e.Handler, http.MethodPost, "/api/billing/apple/start", u, ""), http.StatusConflict)
	if got := alarms(); len(got) > 0 {
		t.Errorf("unexpected alarms: %q", got)
	}
}

func TestAppStoreNotificationOnly(t *testing.T) {
	e := newAppStoreEnv(t, nil, appstore.Production)
	u, _ := testutil.NewUser(t, context.Background())
	rec := call(t, e.Handler, http.MethodPost, "/api/billing/apple/start", u, "")
	expectStatus(t, rec, http.StatusOK)

	// The app was closed before it could tell us, and Apple may change the
	// token's case.
	sub := newSubscription(appstore.Production)
	sub.Transaction.AppAccountToken = strings.ToUpper(decode(t, rec)["appAccountToken"].(string))
	e.store.SetSubscription(sub)
	e.notify(t, e.store.Notify(sub.Transaction.TransactionID, "SUBSCRIBED", sub), http.StatusNoContent)
	e.expectPlan(t, u, "plus")
}

// Signed data stays valid after what it says stopped being true.
func TestAppStoreReadsFromAppleBeforeGranting(t *testing.T) {
	ctx := context.Background()
	e := newAppStoreEnv(t, nil, appstore.Production)

	for name, change := range map[string]func(appstore.Subscription) appstore.Subscription{
		"expired": expired, "revoked": revoked,
	} {
		t.Run(name, func(t *testing.T) {
			u, _ := testutil.NewUser(t, ctx)
			active := newSubscription(appstore.Production)
			e.store.SetSubscription(change(active))

			e.send(t, u, active, http.StatusNoContent)
			b := e.expectPlan(t, u, "free")
			assertEqual(t, b["appStore"].(obj)["status"], name)
			assertEqual(t, b["appStore"].(obj)["autoRenew"], false)
		})
	}

	t.Run("unknown to Apple", func(t *testing.T) {
		u, _ := testutil.NewUser(t, ctx)
		e.send(t, u, newSubscription(appstore.Production), http.StatusInternalServerError)
		e.expectPlan(t, u, "free")
	})
}

func TestAppStoreRefusesWhatAppleDidNotSign(t *testing.T) {
	e := newAppStoreEnv(t, nil, appstore.Production)
	other := appstoretest.New(t)
	u, _ := testutil.NewUser(t, context.Background())
	sub := newSubscription(appstore.Production)
	e.store.SetSubscription(sub)

	body := fmt.Sprintf(`{"signedTransaction":%q}`, other.Chain.Sign(sub.Transaction))
	expectStatus(t, call(t, e.Handler, http.MethodPost, "/api/billing/apple/transactions", u, body), http.StatusBadRequest)
	e.notify(t, other.Notify("forged", "SUBSCRIBED", sub), http.StatusBadRequest)
	e.expectPlan(t, u, "free")
}

func TestAppStoreLifecycle(t *testing.T) {
	ctx := context.Background()
	e := newAppStoreEnv(t, nil, appstore.Production)
	u, _ := testutil.NewUser(t, ctx)
	sub := e.buy(t, u, appstore.Production)
	past := func(s *appstore.Subscription) { s.Transaction.ExpiresDate.Time = time.Now().Add(-time.Hour) }

	for i, step := range []struct {
		Kind, Plan, Status string
		AutoRenew          bool
		Now                appstore.Subscription
	}{
		{"DID_CHANGE_RENEWAL_STATUS", "plus", "active", false, with(sub, func(s *appstore.Subscription) { s.RenewalInfo.AutoRenewStatus = 0 })},
		{"DID_FAIL_TO_RENEW", "plus", "grace_period", true, with(sub, func(s *appstore.Subscription) {
			past(s)
			s.Status = appstore.StatusGracePeriod
			s.RenewalInfo.GracePeriodExpiresDate.Time = time.Now().AddDate(0, 0, 16)
		})},
		{"GRACE_PERIOD_EXPIRED", "free", "billing_retry", true, with(sub, func(s *appstore.Subscription) {
			past(s)
			s.Status = appstore.StatusBillingRetry
		})},
		{"DID_RENEW", "plus", "active", true, sub},
		{"REFUND", "free", "revoked", false, revoked(sub)},
		{"REFUND_REVERSED", "plus", "active", true, sub},
		{"EXPIRED", "free", "expired", false, expired(sub)},
		{"SUBSCRIBED", "plus", "active", true, sub},
		{"REVOKE", "free", "revoked", false, revoked(sub)},
	} {
		e.store.SetSubscription(step.Now)
		e.notify(t, e.store.Notify(fmt.Sprintf("%s-%d", sub.Transaction.TransactionID, i), step.Kind, step.Now), http.StatusNoContent)

		b := e.expectPlan(t, u, step.Plan)["appStore"].(obj)
		if b["status"] != step.Status || b["autoRenew"] != step.AutoRenew {
			t.Errorf("%s: want %s and autoRenew %t, got %v", step.Kind, step.Status, step.AutoRenew, b)
		}
	}

	t.Run("the grace period ends on time", func(t *testing.T) {
		grace := with(sub, func(s *appstore.Subscription) {
			past(s)
			s.Status = appstore.StatusGracePeriod
			s.RenewalInfo.GracePeriodExpiresDate.Time = time.Now().Add(-time.Second)
		})
		e.store.SetSubscription(grace)
		e.send(t, u, grace, http.StatusNoContent)
		e.expectPlan(t, u, "free")
	})
}

// An old notification makes us read the current state, not go back to its own.
func TestAppStoreNotificationsOutOfOrder(t *testing.T) {
	e := newAppStoreEnv(t, nil, appstore.Production)
	u, _ := testutil.NewUser(t, context.Background())
	sub := e.buy(t, u, appstore.Production)
	id := sub.Transaction.TransactionID
	renewed := e.store.Notify(id+"-1", "DID_RENEW", sub)
	refund := e.store.Notify(id+"-2", "REFUND", revoked(sub))

	e.store.SetSubscription(revoked(sub))
	e.notify(t, refund, http.StatusNoContent)
	e.notify(t, renewed, http.StatusNoContent)
	e.expectPlan(t, u, "free")
}

// slowStore pauses SaveAppStore or MoveAppStore, once, before it writes.
type slowStore struct {
	model.BillingUserStore
	during atomic.Pointer[func()]
}

func (s *slowStore) pause() {
	if during := s.during.Swap(nil); during != nil {
		(*during)()
	}
}

func (s *slowStore) SaveAppStore(ctx context.Context, key primitive.ObjectID, replaces string, st *model.AppStoreState) (*model.User, error) {
	s.pause()

	return s.BillingUserStore.SaveAppStore(ctx, key, replaces, st)
}

func (s *slowStore) MoveAppStore(ctx context.Context, from, to primitive.ObjectID, replaces string, st *model.AppStoreState) (*model.User, error) {
	s.pause()

	return s.BillingUserStore.MoveAppStore(ctx, from, to, replaces, st)
}

func newSlowAppStoreEnv(t *testing.T, accept ...appstore.Environment) (*appStoreEnv, *slowStore) {
	t.Helper()

	var slow *slowStore
	e := newAppStoreEnv(t, func(c *handler.BillingConfig) {
		slow = &slowStore{BillingUserStore: c.UserStore}
		c.UserStore = slow
	}, accept...)

	return e, slow
}

// Two syncs overlap, and the one that asked Apple first writes last.
func TestAppStoreOlderReadLoses(t *testing.T) {
	e, slow := newSlowAppStoreEnv(t, appstore.Production)
	u, _ := testutil.NewUser(t, context.Background())
	sub := e.buy(t, u, appstore.Production)

	during := func() {
		e.store.SetSubscription(revoked(sub))
		e.notify(t, e.store.Notify(sub.Transaction.TransactionID, "REFUND", revoked(sub)), http.StatusNoContent)
	}
	slow.during.Store(&during)
	e.send(t, u, sub, http.StatusNoContent)
	e.expectPlan(t, u, "free")
}

func TestAppStoreSubscriptionBelongsToOneAccount(t *testing.T) {
	ctx := context.Background()
	logged := logtest.Capture(t)
	e := newAppStoreEnv(t, nil, appstore.Production)
	newUser := func(t *testing.T) *model.User {
		u, _ := testutil.NewUser(t, ctx)
		return u
	}

	t.Run("taken", func(t *testing.T) {
		a, b := newUser(t), newUser(t)
		sub := e.buy(t, a, appstore.Production)
		e.send(t, b, sub, http.StatusConflict)
		e.expectPlan(t, a, "plus")
		e.expectPlan(t, b, "free")
	})

	t.Run("bought for another account that hasn't reported it", func(t *testing.T) {
		a, b := newUser(t), newUser(t)
		rec := call(t, e.Handler, http.MethodPost, "/api/billing/apple/start", a, "")
		sub := newSubscription(appstore.Production)
		sub.Transaction.AppAccountToken = decode(t, rec)["appAccountToken"].(string)
		e.store.SetSubscription(sub)
		e.send(t, b, sub, http.StatusConflict)
		e.expectPlan(t, b, "free")
	})

	t.Run("two accounts claim at once", func(t *testing.T) {
		for range 10 {
			users := []*model.User{newUser(t), newUser(t), newUser(t)}
			sub := newSubscription(appstore.Production)
			e.store.SetSubscription(sub)
			body := fmt.Sprintf(`{"signedTransaction":%q}`, e.store.Chain.Sign(sub.Transaction))

			codes := make([]int, len(users))
			var wg sync.WaitGroup
			for i, u := range users {
				wg.Add(1)
				go func() {
					defer wg.Done()
					codes[i] = call(t, e.Handler, http.MethodPost, "/api/billing/apple/transactions", u, body).Code
				}()
			}
			wg.Wait()

			won := 0
			for i, u := range users {
				switch codes[i] {
				case http.StatusNoContent:
					won++
					e.expectPlan(t, u, "plus")
				case http.StatusConflict:
					e.expectPlan(t, u, "free")
				default:
					t.Errorf("unexpected status %d", codes[i])
				}
			}
			assertEqual(t, won, 1)
		}
	})

	t.Run("deleted account", func(t *testing.T) {
		before := strings.Count(logged.String(), "first App Store purchase")
		a, b := newUser(t), newUser(t)
		sub := e.buy(t, a, appstore.Production)
		expectStatus(t, call(t, e.Handler, http.MethodDelete, "/api/users", a, ""), http.StatusNoContent)

		// Nobody has it now, which must not make Apple repeat itself.
		e.notify(t, e.store.Notify(sub.Transaction.TransactionID, "DID_RENEW", sub), http.StatusNoContent)

		e.send(t, b, sub, http.StatusNoContent)
		e.expectPlan(t, b, "plus")
		assertEqual(t, e.store.AppAccountToken(sub.Transaction.OriginalTransactionID), appStoreField(t, b, "accountToken"))
		assertEqual(t, strings.Count(logged.String(), "first App Store purchase"), before+1)
	})

	t.Run("a second subscription", func(t *testing.T) {
		u := newUser(t)
		first := e.buy(t, u, appstore.Production)
		second := newSubscription(appstore.Production)
		e.store.SetSubscription(second)

		alarms := testutil.CaptureAlarms(t)
		e.send(t, u, second, http.StatusConflict)
		assertEqual(t, len(alarms()), 1)
		assertEqual(t, appStoreField(t, u, "originalTransactionId"), first.Transaction.OriginalTransactionID)

		e.store.SetSubscription(expired(first))
		e.send(t, u, first, http.StatusNoContent)
		e.expectPlan(t, u, "free")
		e.send(t, u, second, http.StatusNoContent)
		e.expectPlan(t, u, "plus")

		// Old news about the first doesn't take the second away.
		e.send(t, u, first, http.StatusNoContent)
		e.expectPlan(t, u, "plus")
	})

	t.Run("family sharing", func(t *testing.T) {
		u := newUser(t)
		sub := newSubscription(appstore.Production)
		sub.Transaction.OwnershipType = "FAMILY_SHARED"
		e.store.SetSubscription(sub)
		e.send(t, u, sub, http.StatusConflict)
		e.expectPlan(t, u, "free")
	})
}

// A customer can have several subscriptions. Only the one in question counts.
func TestAppStoreReadsTheRightSubscription(t *testing.T) {
	e := newAppStoreEnv(t, nil, appstore.Production)
	u, _ := testutil.NewUser(t, context.Background())
	sub, other := newSubscription(appstore.Production), expired(newSubscription(appstore.Production))

	var last []obj
	for _, s := range []appstore.Subscription{other, sub} {
		last = append(last, obj{
			"originalTransactionId": s.Transaction.OriginalTransactionID, "status": s.Status,
			"signedTransactionInfo": e.store.Chain.Sign(s.Transaction), "signedRenewalInfo": e.store.Chain.Sign(s.RenewalInfo),
		})
	}
	e.store.FailWith(func(w http.ResponseWriter, _ *http.Request) {
		_ = json.NewEncoder(w).Encode(obj{
			"bundleId": appstoretest.BundleID, "appAppleId": appstoretest.AppAppleID, "environment": "Production",
			"data": []obj{{"lastTransactions": last}},
		})
	})
	e.send(t, u, sub, http.StatusNoContent)
	assertEqual(t, appStoreField(t, u, "originalTransactionId"), sub.Transaction.OriginalTransactionID)
	e.expectPlan(t, u, "plus")
}

// While one subscription is being stored, another request links another one.
func TestAppStoreConcurrentLinks(t *testing.T) {
	ctx := context.Background()
	e, slow := newSlowAppStoreEnv(t, appstore.Production)

	t.Run("in place of the same ended one", func(t *testing.T) {
		u, _ := testutil.NewUser(t, ctx)
		old := expired(e.buy(t, u, appstore.Production))
		e.store.SetSubscription(old)
		e.send(t, u, old, http.StatusNoContent)

		first, second := newSubscription(appstore.Production), newSubscription(appstore.Production)
		e.store.SetSubscription(first)
		e.store.SetSubscription(second)
		during := func() { e.send(t, u, first, http.StatusNoContent) }
		slow.during.Store(&during)
		e.send(t, u, second, http.StatusConflict)
		assertEqual(t, appStoreField(t, u, "originalTransactionId"), first.Transaction.OriginalTransactionID)
	})

	t.Run("and another account takes this one", func(t *testing.T) {
		u, _ := testutil.NewUser(t, ctx)
		other, _ := testutil.NewUser(t, ctx)
		sub := newSubscription(appstore.Production)
		e.store.SetSubscription(sub)
		during := func() {
			e.buyAgain(t, u, appstore.Production)
			e.send(t, other, sub, http.StatusNoContent)
		}
		slow.during.Store(&during)
		body := fmt.Sprintf(`{"signedTransaction":%q}`, e.store.Chain.Sign(sub.Transaction))
		rec := call(t, e.Handler, http.MethodPost, "/api/billing/apple/transactions", u, body)
		expectStatus(t, rec, http.StatusConflict)
		if !strings.Contains(rec.Body.String(), "belongs to another Linksort account") {
			t.Errorf("unexpected message: %s", rec.Body)
		}
		assertEqual(t, appStoreField(t, other, "originalTransactionId"), sub.Transaction.OriginalTransactionID)
	})
}

func TestAppStoreUnknownProduct(t *testing.T) {
	alarms := testutil.CaptureAlarms(t)
	e := newAppStoreEnv(t, nil, appstore.Production)
	u, _ := testutil.NewUser(t, context.Background())
	sub := newSubscription(appstore.Production)
	sub.Transaction.ProductID = "com.example.app.forgotten"

	// Apple must send it again after we fix the setting.
	e.notify(t, e.store.Notify(sub.Transaction.TransactionID, "SUBSCRIBED", sub), http.StatusInternalServerError)
	e.send(t, u, sub, http.StatusInternalServerError)
	assertEqual(t, len(alarms()), 2)
}

func TestAppStoreSandbox(t *testing.T) {
	ctx := context.Background()
	logged := logtest.Capture(t)
	refusing := newAppStoreEnv(t, nil, appstore.Production)
	accepting := newAppStoreEnv(t, nil, appstore.Production, appstore.Sandbox)
	u, _ := testutil.NewUser(t, ctx)

	sub := newSubscription(appstore.Sandbox)
	refusing.store.SetSubscription(sub)
	refusing.send(t, u, sub, http.StatusBadRequest)
	refusing.notify(t, refusing.store.Notify(sub.Transaction.TransactionID, "SUBSCRIBED", sub), http.StatusNoContent)
	refusing.expectPlan(t, u, "free")

	accepting.buy(t, u, appstore.Sandbox)
	b := accepting.expectPlan(t, u, "plus")
	assertEqual(t, b["appStore"].(obj)["sandbox"], true)
	assertEqual(t, appStoreField(t, u, "environment"), "Sandbox")
	assertEqual(t, appStoreField(t, u, "firstPurchasedAt"), nil)
	if strings.Contains(logged.String(), "first App Store purchase") {
		t.Error("a test purchase isn't a sale")
	}

	// The setting also applies to what was accepted before.
	b = refusing.expectPlan(t, u, "free")
	if b["appStore"] != nil {
		t.Errorf("a refused purchase must not be shown, got %v", b["appStore"])
	}

	// A real purchase replaces a test one, and then counts.
	accepting.buyAgain(t, u, appstore.Production)
	assertEqual(t, appStoreField(t, u, "environment"), "Production")
	assertEqual(t, strings.Count(logged.String(), "first App Store purchase"), 1)
	refusing.expectPlan(t, u, "plus")
}

// buyAgain is a purchase by a user who has Plus, outside the app.
func (e *appStoreEnv) buyAgain(t *testing.T, u *model.User, env appstore.Environment) {
	t.Helper()

	sub := newSubscription(env)
	e.store.SetSubscription(sub)
	e.send(t, u, sub, http.StatusNoContent)
}

func TestAppStoreXcode(t *testing.T) {
	e := newAppStoreEnv(t, nil, appstore.Production, appstore.Xcode)
	u, _ := testutil.NewUser(t, context.Background())
	sub := newSubscription(appstore.Xcode)

	e.store.Chain.Certs = e.store.Chain.Certs[:1]

	e.send(t, u, sub, http.StatusNoContent)
	e.expectPlan(t, u, "plus")
	assertEqual(t, appStoreField(t, u, "environment"), "Xcode")
	e.send(t, u, expired(sub), http.StatusNoContent)
	e.expectPlan(t, u, "free")
}

func TestAppStoreOutage(t *testing.T) {
	alarms := testutil.CaptureAlarms(t)
	e := newAppStoreEnv(t, nil, appstore.Production)
	u, _ := testutil.NewUser(t, context.Background())
	sub := e.buy(t, u, appstore.Production)
	id := sub.Transaction.OriginalTransactionID

	e.store.SetSubscription(revoked(sub))
	refund := e.store.Notify(id, "REFUND", revoked(sub))

	e.store.FailWith(func(w http.ResponseWriter, _ *http.Request) { w.WriteHeader(http.StatusServiceUnavailable) })
	e.notify(t, refund, http.StatusInternalServerError)
	e.send(t, u, sub, http.StatusInternalServerError)
	// We don't know better than that she has Plus.
	expectStatus(t, call(t, e.Handler, http.MethodPost, "/api/billing/checkout", u, ""), http.StatusConflict)

	got := alarms()
	if len(got) == 0 {
		t.Error("an outage must raise an alarm")
	}
	for _, msg := range got {
		if !strings.Contains(msg, "billing:") {
			t.Errorf("alarm %q lacks the billing: prefix", msg)
		}
		if strings.Contains(msg, id) || strings.Contains(msg, u.ID) || strings.Contains(msg, u.Key.Hex()) {
			t.Errorf("alarm %q has an ID", msg)
		}
	}

	e.store.FailWith(nil)
	e.notify(t, refund, http.StatusNoContent)
	e.expectPlan(t, u, "free")
}

func TestAppStoreResync(t *testing.T) {
	ctx := context.Background()
	began := time.Now()
	alarms := testutil.CaptureAlarms(t)
	e := newAppStoreEnv(t, nil, appstore.Production, appstore.Sandbox)
	newUser := func() *model.User {
		u, _ := testutil.NewUser(t, ctx)
		return u
	}
	resync := func() error {
		// Other tests left records that this App Store doesn't know.
		_, err := testutil.Mongo().Database("test").Collection("users").UpdateMany(ctx,
			bson.M{"appStore.syncedAt": bson.M{"$lt": began}}, bson.M{"$unset": bson.M{"appStore": ""}})
		if err != nil {
			t.Fatal(err)
		}

		return e.jobs.ResyncAppStore(ctx)
	}

	// Each is past expiresAt on record, and the notification never came.
	renewedUser, expiredUser, graceUser := newUser(), newUser(), newUser()
	renewed, ended, grace := e.buy(t, renewedUser, appstore.Production), e.buy(t, expiredUser, appstore.Sandbox), e.buy(t, graceUser, appstore.Production)
	for _, u := range []*model.User{renewedUser, expiredUser, graceUser} {
		testutil.SetRawUserField(t, ctx, u, "appStore.expiresAt", time.Now().Add(-time.Hour))
		e.expectPlan(t, u, "plus")
	}
	e.store.SetSubscription(expired(ended))
	e.store.SetSubscription(with(grace, func(s *appstore.Subscription) {
		s.Status = appstore.StatusGracePeriod
		s.Transaction.ExpiresDate.Time = time.Now().Add(-time.Hour)
		s.RenewalInfo.GracePeriodExpiresDate.Time = time.Now().AddDate(0, 0, 16)
	}))

	// This one isn't on record at all. Only the history has it.
	missedUser := newUser()
	rec := call(t, e.Handler, http.MethodPost, "/api/billing/apple/start", missedUser, "")
	missed := newSubscription(appstore.Production)
	missed.Transaction.AppAccountToken = decode(t, rec)["appAccountToken"].(string)
	e.store.SetSubscription(missed)
	e.store.Notify(missed.Transaction.TransactionID, "SUBSCRIBED", missed)

	if err := resync(); err != nil {
		t.Fatal(err)
	}
	b := e.expectPlan(t, renewedUser, "plus")["appStore"].(obj)
	assertEqual(t, b["expiresAt"], renewed.Transaction.ExpiresDate.UTC().Format("2006-01-02T15:04:05.999Z07:00"))
	e.expectPlan(t, expiredUser, "free")
	assertEqual(t, e.expectPlan(t, graceUser, "plus")["appStore"].(obj)["status"], "grace_period")
	e.expectPlan(t, missedUser, "plus")

	// Records from an environment that is refused now are left alone.
	sandboxUser := newUser()
	e.buy(t, sandboxUser, appstore.Sandbox)
	refusing := newAppStoreEnv(t, nil, appstore.Production)
	testutil.SetRawUserField(t, ctx, renewedUser, "appStore.status", 2)
	testutil.SetRawUserField(t, ctx, graceUser, "appStore.status", 2)
	testutil.SetRawUserField(t, ctx, missedUser, "appStore.status", 2)
	if err := refusing.jobs.ResyncAppStore(ctx); err != nil {
		t.Error(err)
	}
	for _, u := range []*model.User{renewedUser, graceUser, missedUser} {
		testutil.SetRawUserField(t, ctx, u, "appStore.status", 1)
	}

	// One failure doesn't stop the others.
	e.store.SetSubscription(revoked(renewed))
	e.store.SetSubscription(revoked(missed))
	broken := newUser()
	testutil.SetRawUserField(t, ctx, broken, "appStore", bson.M{
		"originalTransactionId": fmt.Sprint(nextTransactionID.Add(1)), "environment": "Production", "status": 1, "syncedAt": time.Now(),
	})
	err := resync()
	if err == nil || strings.Contains(err.Error(), broken.Key.Hex()) {
		t.Errorf("want an error without IDs, got %v", err)
	}
	e.expectPlan(t, renewedUser, "free")
	e.expectPlan(t, missedUser, "free")

	// A rate limit does.
	var requests atomic.Int32
	e.store.FailWith(func(w http.ResponseWriter, _ *http.Request) {
		requests.Add(1)
		appstoretest.WriteError(w, 4290000, "Rate limit exceeded.")
	})
	if err := resync(); err == nil {
		t.Error("want an error")
	}
	assertEqual(t, requests.Load(), int32(1))
	if got := alarms(); len(got) > 0 {
		t.Errorf("unexpected alarms: %q", got)
	}
}

func TestCheckoutRefusesAppStorePlus(t *testing.T) {
	ctx := context.Background()
	e := newAppStoreEnv(t, nil, appstore.Production)
	u, _ := testutil.NewUser(t, ctx)
	sub := e.buy(t, u, appstore.Production)

	rec := call(t, e.Handler, http.MethodPost, "/api/billing/checkout", u, "")
	expectStatus(t, rec, http.StatusConflict)
	if !strings.Contains(rec.Body.String(), "App Store") {
		t.Errorf("the message must say where she subscribed: %s", rec.Body.String())
	}
	if st, ok := testutil.RawUser(t, ctx, u)["billing"]; ok {
		t.Errorf("nothing may be written, got %v", st)
	}

	// Not even with the App Store settings gone.
	without := testutil.BillingHandler(t, grandfatherCutoff)
	expectStatus(t, call(t, without.Handler, http.MethodPost, "/api/billing/checkout", u, ""), http.StatusConflict)

	// Our record is behind: Apple is asked before she is turned away.
	e.store.SetSubscription(expired(sub))
	subscribe(t, e.BillingEnv, u)
	assertEqual(t, e.expectPlan(t, u, "plus")["sources"], []any{"stripe"})
}

func TestAppStoreStartRefuses(t *testing.T) {
	ctx := context.Background()
	e := newAppStoreEnv(t, nil, appstore.Production)
	start := func(u *model.User, status int) {
		t.Helper()
		expectStatus(t, call(t, e.Handler, http.MethodPost, "/api/billing/apple/start", u, ""), status)
	}

	old, _ := testutil.NewUserCreatedAt(t, ctx, grandfatherCutoff.AddDate(-1, 0, 0))
	start(old, http.StatusConflict)

	u, _ := testutil.NewUser(t, ctx)
	subscribe(t, e.BillingEnv, u)
	start(u, http.StatusConflict)

	// Again, Stripe has news that didn't reach us.
	e.Fake.UpdateSubscription(storedBilling(t, u).SubscriptionID, func(s *billing.Subscription) { s.Status = "canceled" })
	start(u, http.StatusOK)
}

func TestAppStoreExpiresOpenCheckout(t *testing.T) {
	e := newAppStoreEnv(t, nil, appstore.Production)
	u, _ := testutil.NewUser(t, context.Background())
	rec := call(t, e.Handler, http.MethodPost, "/api/billing/checkout", u, "")
	expectStatus(t, rec, http.StatusOK)
	page := decode(t, rec)["url"].(string)

	e.buy(t, u, appstore.Production)
	if rec := call(t, e.Handler, http.MethodGet, page, nil, ""); rec.Code == http.StatusSeeOther {
		t.Error("the checkout page must not take money any more")
	}
	assertEqual(t, e.expectPlan(t, u, "plus")["sources"], []any{"apple"})
}

// racingProvider runs during, once, right before a checkout page is made.
type racingProvider struct {
	*billing.Fake
	during func()
	page   string
}

func (p *racingProvider) CreateCheckoutSession(ctx context.Context, params *billing.CheckoutParams) (string, error) {
	if during := p.during; during != nil {
		p.during = nil
		during()
	}

	page, err := p.Fake.CreateCheckoutSession(ctx, params)
	p.page = page

	return page, err
}

func TestCheckoutRacesAppStorePurchase(t *testing.T) {
	racing := new(racingProvider)
	e := newAppStoreEnv(t, func(c *handler.BillingConfig) {
		racing.Fake = c.Provider.(*billing.Fake)
		c.Provider = racing
	}, appstore.Production)
	u, _ := testutil.NewUser(t, context.Background())

	racing.during = func() { e.buyAgain(t, u, appstore.Production) }
	expectStatus(t, call(t, e.Handler, http.MethodPost, "/api/billing/checkout", u, ""), http.StatusConflict)
	if _, err := e.Fake.CompleteCheckout(context.Background(), path.Base(racing.page)); err == nil || racing.page == "" {
		t.Error("the checkout page must not take money any more")
	}
}

func TestAppStoreAndStripeAtOnce(t *testing.T) {
	ctx := context.Background()
	e := newAppStoreEnv(t, nil, appstore.Production)
	u, _ := testutil.NewUser(t, ctx)
	subscribe(t, e.BillingEnv, u)

	alarms := testutil.CaptureAlarms(t)
	e.buyAgain(t, u, appstore.Production)
	got := alarms()
	if len(got) != 1 || !strings.Contains(got[0], "billing: an account pays in both stores") {
		t.Fatalf("want one alarm about both stores, got %q", got)
	}
	st := storedBilling(t, u)
	for _, id := range []string{st.CustomerID, st.SubscriptionID, u.ID, u.Key.Hex(), appStoreField(t, u, "originalTransactionId").(string)} {
		if strings.Contains(got[0], id) {
			t.Errorf("the alarm has an ID: %q", got[0])
		}
	}
	assertEqual(t, e.expectPlan(t, u, "plus")["sources"], []any{"stripe", "apple"})

	// Stripe's news about it raises one too, and either store alone keeps Plus.
	payload, sig := e.Fake.SubscriptionEvent("customer.subscription.updated", st.SubscriptionID)
	if err := e.Fake.Deliver(ctx, payload, sig); err != nil {
		t.Fatal(err)
	}
	assertEqual(t, len(alarms()), 2)
	e.Fake.UpdateSubscription(st.SubscriptionID, func(s *billing.Subscription) { s.Status = "canceled" })
	payload, sig = e.Fake.SubscriptionEvent("customer.subscription.deleted", st.SubscriptionID)
	if err := e.Fake.Deliver(ctx, payload, sig); err != nil {
		t.Fatal(err)
	}
	assertEqual(t, e.expectPlan(t, u, "plus")["sources"], []any{"apple"})
	assertEqual(t, len(alarms()), 2)
}
