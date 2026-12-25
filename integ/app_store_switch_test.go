package integ_test

import (
	"context"
	"fmt"
	"net/http"
	"strings"
	"sync"
	"testing"
	"time"

	"go.mongodb.org/mongo-driver/bson"

	"github.com/linksort/linksort/appstore"
	"github.com/linksort/linksort/appstore/appstoretest"
	"github.com/linksort/linksort/log/logtest"
	"github.com/linksort/linksort/model"
	"github.com/linksort/linksort/testutil"
)

// These tests are about a customer who subscribes again after her subscription
// ended, with the same Apple Account but another Linksort account. Apple keeps
// the original transaction ID.

// start is what the app does before a purchase. It returns the account token.
func (e *appStoreEnv) start(t *testing.T, u *model.User) string {
	t.Helper()

	rec := call(t, e.Handler, http.MethodPost, "/api/billing/apple/start", u, "")
	expectStatus(t, rec, http.StatusOK)

	return decode(t, rec)["appAccountToken"].(string)
}

// next returns the subscription after another transaction at the given time.
func next(sub appstore.Subscription, reason, token string, at time.Time) appstore.Subscription {
	return with(sub, func(s *appstore.Subscription) {
		s.Status = appstore.StatusActive
		s.Transaction.TransactionID = fmt.Sprint(nextTransactionID.Add(1))
		s.Transaction.Reason = reason
		s.Transaction.AppAccountToken = token
		s.Transaction.PurchaseDate.Time = at.Truncate(time.Millisecond)
		s.Transaction.ExpiresDate.Time = at.AddDate(1, 0, 0).Truncate(time.Millisecond)
		s.Transaction.RevocationDate.Time = time.Time{}
		s.RenewalInfo.AutoRenewStatus = 1
	})
}

// resubscribe is a purchase in the app that we haven't heard of yet.
func (e *appStoreEnv) resubscribe(t *testing.T, u *model.User, sub appstore.Subscription) appstore.Subscription {
	t.Helper()

	again := next(sub, "PURCHASE", e.start(t, u), time.Now())
	e.store.SetSubscription(again)

	return again
}

func (e *appStoreEnv) notifyAbout(t *testing.T, sub appstore.Subscription, status int) {
	t.Helper()

	e.notify(t, e.store.Notify(fmt.Sprint(nextTransactionID.Add(1)), "SUBSCRIBED", sub), status)
}

// had returns a new user with a subscription that then changed, which we know.
func (e *appStoreEnv) had(t *testing.T, env appstore.Environment, change func(appstore.Subscription) appstore.Subscription) (*model.User, appstore.Subscription) {
	t.Helper()

	u, _ := testutil.NewUser(t, context.Background())
	sub := change(e.buy(t, u, env))
	e.store.SetSubscription(sub)
	e.send(t, u, sub, http.StatusNoContent)
	e.expectPlan(t, u, "free")

	return u, sub
}

// expectMoved checks that to has the subscription, and from only what stays.
func (e *appStoreEnv) expectMoved(t *testing.T, from, to *model.User) {
	t.Helper()

	e.expectPlan(t, from, "free")
	e.expectPlan(t, to, "plus")
	for field := range testutil.RawUser(t, context.Background(), from)["appStore"].(bson.M) {
		if field != "accountToken" && field != "firstPurchasedAt" {
			t.Errorf("the previous owner still has %s", field)
		}
	}
}

func TestAppStoreSwitchAccount(t *testing.T) {
	ctx := context.Background()
	logged := logtest.Capture(t)
	alarms := testutil.CaptureAlarms(t)
	e := newAppStoreEnv(t, nil, appstore.Production, appstore.Sandbox)
	sales := func() int { return strings.Count(logged.String(), "first App Store purchase") }

	t.Run("the app reports first", func(t *testing.T) {
		a, old := e.had(t, appstore.Production, expired)
		b, _ := testutil.NewUser(t, ctx)
		first, before := appStoreField(t, a, "firstPurchasedAt"), sales()

		again := e.resubscribe(t, b, old)
		for range 2 {
			e.send(t, b, again, http.StatusNoContent)
			e.notifyAbout(t, again, http.StatusNoContent)
			e.expectMoved(t, a, b)
		}
		assertEqual(t, sales(), before+1)
		assertEqual(t, appStoreField(t, a, "firstPurchasedAt"), first)
		assertEqual(t, appStoreField(t, b, "firstPurchasedAt"), appStoreRecordTime(again.Transaction.PurchaseDate.Time))

		// A's phone still has the old transaction, and Apple's news was late.
		e.send(t, a, old, http.StatusConflict)
		e.notifyAbout(t, old, http.StatusNoContent)
		e.expectMoved(t, a, b)

		// Later, A subscribes again. That isn't a first purchase.
		ended := with(again, func(s *appstore.Subscription) {
			s.Status = appstore.StatusExpired
			s.Transaction.ExpiresDate = s.Transaction.PurchaseDate
		})
		e.store.SetSubscription(ended)
		e.notifyAbout(t, ended, http.StatusNoContent)
		back := e.resubscribe(t, a, ended)
		e.notifyAbout(t, back, http.StatusNoContent)
		e.send(t, a, back, http.StatusNoContent)
		e.send(t, b, again, http.StatusConflict)
		e.expectMoved(t, b, a)
		assertEqual(t, sales(), before+1)
		assertEqual(t, appStoreField(t, a, "firstPurchasedAt"), first)
	})

	t.Run("Apple reports first", func(t *testing.T) {
		a, old := e.had(t, appstore.Production, expired)
		b, _ := testutil.NewUser(t, ctx)
		again := e.resubscribe(t, b, old)
		for range 2 {
			e.notifyAbout(t, again, http.StatusNoContent)
			e.send(t, b, again, http.StatusNoContent)
			e.expectMoved(t, a, b)
		}
	})

	t.Run("both at once", func(t *testing.T) {
		for range 10 {
			a, old := e.had(t, appstore.Production, expired)
			b, _ := testutil.NewUser(t, ctx)
			again := e.resubscribe(t, b, old)
			var wg sync.WaitGroup
			for i := range 4 {
				wg.Add(1)
				go func() {
					defer wg.Done()
					if i%2 == 0 {
						e.send(t, b, again, http.StatusNoContent)
					} else {
						e.notifyAbout(t, again, http.StatusNoContent)
					}
				}()
			}
			wg.Wait()
			e.expectMoved(t, a, b)
		}
	})

	t.Run("after a refund", func(t *testing.T) {
		a, old := e.had(t, appstore.Production, revoked)
		b, _ := testutil.NewUser(t, ctx)
		e.send(t, b, e.resubscribe(t, b, old), http.StatusNoContent)
		e.expectMoved(t, a, b)
	})

	t.Run("the ended period is refunded after the purchase", func(t *testing.T) {
		a, old := e.had(t, appstore.Production, expired)
		b, _ := testutil.NewUser(t, ctx)
		e.store.SetSubscription(with(old, func(s *appstore.Subscription) {
			s.Transaction.RevocationDate.Time = time.Now().Add(time.Minute).Truncate(time.Millisecond)
		}))
		e.send(t, b, e.resubscribe(t, b, old), http.StatusNoContent)
		e.expectMoved(t, a, b)
	})

	t.Run("in the sandbox", func(t *testing.T) {
		before := sales()
		a, old := e.had(t, appstore.Sandbox, expired)
		b, _ := testutil.NewUser(t, ctx)
		e.send(t, b, e.resubscribe(t, b, old), http.StatusNoContent)
		e.expectMoved(t, a, b)
		assertEqual(t, sales(), before)
		assertEqual(t, appStoreField(t, b, "firstPurchasedAt"), nil)
	})

	t.Run("we hear of it after many renewals", func(t *testing.T) {
		a, old := e.had(t, appstore.Production, expired)
		b, _ := testutil.NewUser(t, ctx)
		sub := e.resubscribe(t, b, old)
		for range 45 {
			sub = next(sub, "RENEWAL", sub.Transaction.AppAccountToken, sub.Transaction.ExpiresDate.Time)
			e.store.SetSubscription(sub)
		}
		e.send(t, b, sub, http.StatusNoContent)
		e.expectMoved(t, a, b)
	})

	// Our record of the end is late, and it is the first owner who asks.
	for name, route := range map[string]string{"start": "/api/billing/apple/start", "checkout": "/api/billing/checkout"} {
		t.Run("the first owner asks for "+name, func(t *testing.T) {
			a, _ := testutil.NewUser(t, ctx)
			b, _ := testutil.NewUser(t, ctx)
			old := expired(e.buy(t, a, appstore.Production))
			e.store.SetSubscription(old)
			e.resubscribe(t, b, old)

			expectStatus(t, call(t, e.Handler, http.MethodPost, route, a, ""), http.StatusOK)
			e.expectMoved(t, a, b)
		})
	}

	if got := alarms(); len(got) > 0 {
		t.Errorf("unexpected alarms: %q", got)
	}
}

// appStoreRecordTime is how the database returns a time.
func appStoreRecordTime(at time.Time) any {
	b, err := bson.Marshal(bson.M{"at": at})
	if err != nil {
		panic(err)
	}
	var out bson.M
	if err := bson.Unmarshal(b, &out); err != nil {
		panic(err)
	}

	return out["at"]
}

func TestAppStoreSwitchFoundByResync(t *testing.T) {
	ctx := context.Background()
	began := time.Now()
	e := newAppStoreEnv(t, nil, appstore.Production)
	a, _ := testutil.NewUser(t, ctx)
	b, _ := testutil.NewUser(t, ctx)
	old := expired(e.buy(t, a, appstore.Production))
	e.store.SetSubscription(old)
	e.resubscribe(t, b, old)

	// Other tests left records that this App Store doesn't know.
	if _, err := testutil.Mongo().Database("test").Collection("users").UpdateMany(ctx,
		bson.M{"appStore.syncedAt": bson.M{"$lt": began}}, bson.M{"$unset": bson.M{"appStore": ""}}); err != nil {
		t.Fatal(err)
	}
	if err := e.jobs.ResyncAppStore(ctx); err != nil {
		t.Fatal(err)
	}
	e.expectMoved(t, a, b)
}

// Nobody can take a subscription that hasn't ended.
func TestAppStoreSwitchRefused(t *testing.T) {
	ctx := context.Background()
	alarms := testutil.CaptureAlarms(t)
	e := newAppStoreEnv(t, nil, appstore.Production, appstore.Sandbox)
	setUp := func(t *testing.T) (a, b *model.User, sub appstore.Subscription, token string) {
		a, _ = testutil.NewUser(t, ctx)
		b, _ = testutil.NewUser(t, ctx)

		return a, b, e.buy(t, a, appstore.Production), e.start(t, b)
	}
	refused := func(t *testing.T, a, b *model.User, sub appstore.Subscription) {
		t.Helper()
		e.store.SetSubscription(sub)
		before := len(alarms())
		e.send(t, b, sub, http.StatusConflict)
		e.notifyAbout(t, sub, http.StatusNoContent)
		e.expectPlan(t, a, "plus")
		e.expectPlan(t, b, "free")
		got := alarms()[before:]
		assertEqual(t, len(got), 2) // someone paid for the wrong account
		for _, msg := range got {
			if !strings.Contains(msg, "billing:") || strings.Contains(msg, sub.Transaction.OriginalTransactionID) ||
				strings.Contains(msg, a.Key.Hex()) || strings.Contains(msg, b.Key.Hex()) {
				t.Errorf("bad alarm %q", msg)
			}
		}
	}

	t.Run("bought while active", func(t *testing.T) {
		a, b, sub, token := setUp(t)
		upgraded := next(sub, "PURCHASE", token, time.Now())
		refused(t, a, b, upgraded)

		// Its renewals are no purchase either, not even after a gap.
		renewed := next(upgraded, "RENEWAL", token, upgraded.Transaction.ExpiresDate.AddDate(0, 0, 3))
		refused(t, a, b, renewed)

		// One after that ended is.
		again := next(renewed, "PURCHASE", token, renewed.Transaction.ExpiresDate.AddDate(0, 0, 3))
		e.store.SetSubscription(again)
		e.send(t, b, again, http.StatusNoContent)
		e.expectMoved(t, a, b)
	})

	// The purchase after the gap was the owner's own.
	t.Run("bought while active, after the owner came back", func(t *testing.T) {
		a, old := e.had(t, appstore.Production, expired)
		b, _ := testutil.NewUser(t, ctx)
		sub := e.resubscribe(t, a, old)
		e.send(t, a, sub, http.StatusNoContent)
		refused(t, a, b, next(sub, "PURCHASE", e.start(t, b), time.Now().Add(time.Minute)))
	})

	t.Run("an upgrade that ends the period before", func(t *testing.T) {
		a, b, sub, token := setUp(t)
		now := time.Now()
		e.store.SetSubscription(with(sub, func(s *appstore.Subscription) {
			s.Transaction.IsUpgraded = true
			s.Transaction.RevocationDate.Time = now
		}))
		refused(t, a, b, next(sub, "PURCHASE", token, now))
	})

	t.Run("only the token changed", func(t *testing.T) {
		a, b, sub, token := setUp(t)
		refused(t, a, b, with(sub, func(s *appstore.Subscription) { s.Transaction.AppAccountToken = token }))
	})

	t.Run("from the other environment", func(t *testing.T) {
		a, b, sub, token := setUp(t)
		testutil.SetRawUserField(t, ctx, a, "appStore.environment", "Sandbox")
		e.store.SetSubscription(expired(sub))
		again := next(sub, "PURCHASE", token, time.Now())
		e.store.SetSubscription(again)
		e.send(t, b, again, http.StatusConflict)
		e.expectPlan(t, b, "free")
	})

	t.Run("the buyer has another one", func(t *testing.T) {
		a, old := e.had(t, appstore.Production, expired)
		b, _ := testutil.NewUser(t, ctx)
		again := e.resubscribe(t, b, old)
		e.buyAgain(t, b, appstore.Production)
		has := appStoreField(t, b, "originalTransactionId")
		before := len(alarms())
		e.send(t, b, again, http.StatusConflict)
		e.notifyAbout(t, again, http.StatusNoContent)
		assertEqual(t, len(alarms()), before+2)
		assertEqual(t, appStoreField(t, b, "originalTransactionId"), has)
		e.expectPlan(t, a, "free")
	})
}

func TestAppStoreSwitchAndDeletedAccounts(t *testing.T) {
	ctx := context.Background()
	e, slow := newSlowAppStoreEnv(t, appstore.Production)
	remove := func(t *testing.T, u *model.User) {
		t.Helper()
		expectStatus(t, call(t, e.Handler, http.MethodDelete, "/api/users", u, ""), http.StatusNoContent)
	}

	t.Run("the buyer is deleted before we hear of it", func(t *testing.T) {
		a, old := e.had(t, appstore.Production, expired)
		b, _ := testutil.NewUser(t, ctx)
		again := e.resubscribe(t, b, old)
		remove(t, b)
		e.notifyAbout(t, again, http.StatusNoContent)
		e.expectPlan(t, a, "plus")
	})

	t.Run("the buyer is deleted later", func(t *testing.T) {
		a, old := e.had(t, appstore.Production, expired)
		b, _ := testutil.NewUser(t, ctx)
		again := e.resubscribe(t, b, old)
		e.send(t, b, again, http.StatusNoContent)
		remove(t, b)
		e.send(t, a, again, http.StatusNoContent)
		e.expectPlan(t, a, "plus")
		assertEqual(t, e.store.AppAccountToken(again.Transaction.OriginalTransactionID), appStoreField(t, a, "accountToken"))
	})

	// If the move can't be made as planned, nothing changes and Apple tries again.
	for _, who := range []string{"buyer", "owner"} {
		t.Run("the "+who+" is deleted during the move", func(t *testing.T) {
			a, old := e.had(t, appstore.Production, expired)
			b, _ := testutil.NewUser(t, ctx)
			again := e.resubscribe(t, b, old)
			gone, left := b, a
			if who == "owner" {
				gone, left = a, b
			}
			during := func() { remove(t, gone) }
			slow.during.Store(&during)
			e.notifyAbout(t, again, http.StatusInternalServerError)
			if who == "buyer" {
				assertEqual(t, appStoreField(t, a, "originalTransactionId"), old.Transaction.OriginalTransactionID)
			}
			e.notifyAbout(t, again, http.StatusNoContent)
			e.expectPlan(t, left, "plus")
		})
	}
}

func TestAppStoreSwitchNeedsTheHistory(t *testing.T) {
	ctx := context.Background()
	e := newAppStoreEnv(t, nil, appstore.Production)
	a, old := e.had(t, appstore.Production, expired)
	b, _ := testutil.NewUser(t, ctx)
	token := e.start(t, b)

	// Apple's status has the purchase, but its history doesn't yet.
	again := next(old, "PURCHASE", token, time.Now())
	history := func(w http.ResponseWriter, sub appstore.Subscription) {
		fmt.Fprintf(w, `{"bundleId":%q,"appAppleId":%d,"environment":"Production","revision":"1","signedTransactions":[%q],
			"data":[{"lastTransactions":[{"originalTransactionId":%q,"status":1,"signedTransactionInfo":%q,"signedRenewalInfo":%q}]}]}`,
			appstoretest.BundleID, appstoretest.AppAppleID, e.store.Chain.Sign(old.Transaction),
			sub.Transaction.OriginalTransactionID, e.store.Chain.Sign(sub.Transaction), e.store.Chain.Sign(sub.RenewalInfo))
	}
	e.store.FailWith(func(w http.ResponseWriter, _ *http.Request) { history(w, again) })
	e.send(t, b, again, http.StatusInternalServerError)
	e.notifyAbout(t, again, http.StatusInternalServerError)
	e.expectPlan(t, a, "free")

	e.store.FailWith(nil)
	e.store.SetSubscription(again)
	e.send(t, b, again, http.StatusNoContent)
	e.expectMoved(t, a, b)
}

// A subscription that ended keeps its token: a purchase that is happening now
// may already have its own.
func TestAppStoreClaimOfEndedKeepsToken(t *testing.T) {
	e := newAppStoreEnv(t, nil, appstore.Production)
	u, _ := testutil.NewUser(t, context.Background())
	sub := expired(newSubscription(appstore.Production))
	e.store.SetSubscription(sub)
	e.send(t, u, sub, http.StatusNoContent)
	assertEqual(t, e.store.AppAccountToken(sub.Transaction.OriginalTransactionID), "")
}

func TestMoveAppStoreStoresAllOrNothing(t *testing.T) {
	ctx := context.Background()
	e, slow := newSlowAppStoreEnv(t, appstore.Production)
	db := slow.BillingUserStore

	for name, change := range map[string]func(a, b *model.User, st *model.AppStoreState){
		"a later sync was faster": func(a, _ *model.User, st *model.AppStoreState) { st.SyncedAt = a.AppStore.SyncedAt.Add(-time.Second) },
		"the buyer has another one": func(_, b *model.User, _ *model.AppStoreState) {
			e.buyAgain(t, b, appstore.Production)
		},
	} {
		t.Run(name, func(t *testing.T) {
			a, sub := e.had(t, appstore.Production, expired)
			b, _ := testutil.NewUser(t, ctx)
			e.start(t, b)
			a = testutil.GetUser(t, ctx, a.Email)
			st := &model.AppStoreState{OriginalTransactionID: sub.Transaction.OriginalTransactionID, Status: 1, SyncedAt: time.Now()}
			change(a, b, st)
			before := []any{testutil.RawUser(t, ctx, a)["appStore"], testutil.RawUser(t, ctx, b)["appStore"]}

			got, err := db.MoveAppStore(ctx, a.Key, b.Key, "", st)
			if got != nil || err != nil {
				t.Errorf("want nothing stored, got %v, %v", got, err)
			}
			assertEqual(t, []any{testutil.RawUser(t, ctx, a)["appStore"], testutil.RawUser(t, ctx, b)["appStore"]}, before)
		})
	}
}
