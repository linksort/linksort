package integ_test

import (
	"context"
	"fmt"
	"net/http"
	"strings"
	"testing"
	"time"

	"go.mongodb.org/mongo-driver/bson"
	"go.mongodb.org/mongo-driver/bson/primitive"
	"go.mongodb.org/mongo-driver/mongo"

	"github.com/linksort/linksort/model"
	"github.com/linksort/linksort/testutil"
)

// appStoreRecord is a complete, active record as it is stored.
func appStoreRecord(transactionID string) bson.M {
	at := func(d time.Duration) primitive.DateTime {
		return primitive.NewDateTimeFromTime(time.Now().Add(d))
	}

	return bson.M{
		"accountToken":          "11111111-2222-4333-8444-555555555555",
		"originalTransactionId": transactionID,
		"productId":             "com.example.plus.yearly",
		"status":                int32(1),
		"expiresAt":             at(24 * time.Hour),
		"graceExpiresAt":        at(48 * time.Hour),
		"autoRenew":             true,
		"revokedAt":             at(-48 * time.Hour),
		"environment":           "Sandbox",
		"firstPurchasedAt":      at(-72 * time.Hour),
		"syncedAt":              at(0),
	}
}

func TestAppStoreRecordSurvivesUserWrites(t *testing.T) {
	ctx := context.Background()
	env := testutil.BillingHandler(t, grandfatherCutoff)

	request := func(method, path, body string, status int) func(*testing.T, *model.User) {
		return func(t *testing.T, u *model.User) {
			expectStatus(t, call(t, env.Handler, method, path, u, body), status)
		}
	}

	for _, c := range []struct {
		Name string
		Do   func(*testing.T, *model.User)
	}{
		{"profile edit", request(http.MethodPatch, "/api/users", `{"firstName":"Renamed"}`, http.StatusOK)},
		{"folder edit", request(http.MethodPost, "/api/folders", `{"name":"Recipes"}`, http.StatusCreated)},
		{"saving a link", request(http.MethodPost, "/api/links", `{"url":"https://example.com/kept"}`, http.StatusCreated)},
		{"sign-out", request(http.MethodDelete, "/api/users/sessions", "", http.StatusNoContent)},
		{"new Stripe customer", request(http.MethodPost, "/api/billing/checkout", "", http.StatusOK)},
		{"Stripe subscription", func(t *testing.T, u *model.User) { subscribe(t, env, u) }},
	} {
		t.Run(c.Name, func(t *testing.T) {
			u, _ := testutil.NewUser(t, ctx)
			record := appStoreRecord(u.ID)
			// Expired, or Stripe checkout would refuse her.
			record["status"] = int32(2)
			testutil.SetRawUserField(t, ctx, u, "appStore", record)

			c.Do(t, u)
			assertEqual(t, testutil.RawUser(t, ctx, u)["appStore"], record)
		})
	}
}

// A slow request can save a user that it loaded before the record changed.
func TestStaleUserDoesNotOverwriteAppStoreRecord(t *testing.T) {
	ctx := context.Background()

	for _, c := range []struct {
		Name   string
		Before interface{}
	}{
		{"loaded before the purchase", nil},
		{"loaded before the renewal", bson.M{"status": int32(2), "autoRenew": false}},
	} {
		t.Run(c.Name, func(t *testing.T) {
			u, _ := testutil.NewUser(t, ctx)
			if c.Before != nil {
				testutil.SetRawUserField(t, ctx, u, "appStore", c.Before)
			}

			stale := testutil.GetUser(t, ctx, u.Email)
			record := appStoreRecord(u.ID)
			testutil.SetRawUserField(t, ctx, u, "appStore", record)

			stale.FirstName = "Renamed"
			testutil.UpdateUser(t, ctx, stale)

			stored := testutil.RawUser(t, ctx, u)
			assertEqual(t, stored["firstname"], "Renamed")
			assertEqual(t, stored["appStore"], record)
		})
	}

	t.Run("no record is created", func(t *testing.T) {
		u, _ := testutil.NewUser(t, ctx)
		testutil.UpdateUser(t, ctx, u)

		if _, ok := testutil.RawUser(t, ctx, u)["appStore"]; ok {
			t.Error("saving a user without a record must not add one")
		}
	})
}

func TestAppStoreGrantsPlus(t *testing.T) {
	ctx := context.Background()
	env := testutil.BillingHandler(t, grandfatherCutoff)
	u, _ := testutil.NewUser(t, ctx)
	before := getUserJSON(t, env.Handler, u)

	testutil.SetRawUserField(t, ctx, u, "appStore", appStoreRecord(u.ID))
	got := getUserJSON(t, env.Handler, u)

	assertEqual(t, got["plan"], "plus")
	assertEqual(t, got["features"], obj{"assistant": true, "autoTags": true, "summaries": true})
	expectStatus(t, call(t, env.Handler, http.MethodPost, "/api/conversations", u, "{}"), http.StatusCreated)

	// "billing" describes Stripe only, and the record itself stays private.
	assertEqual(t, got["billing"], before["billing"])
	assertEqual(t, len(got), len(before))
	body := call(t, env.Handler, http.MethodGet, "/api/users", u, "").Body.String()
	if strings.Contains(body, "11111111-2222") || strings.Contains(body, "com.example.plus") {
		t.Error("the App Store record must not be serialized")
	}

	testutil.SetRawUserField(t, ctx, u, "appStore.status", int32(5))
	assertEqual(t, getUserJSON(t, env.Handler, u), before)
	expectStatus(t, call(t, env.Handler, http.MethodPost, "/api/conversations", u, "{}"), http.StatusPaymentRequired)
}

func TestAppStoreTransactionBelongsToOneUser(t *testing.T) {
	ctx := context.Background()
	a, _ := testutil.NewUser(t, ctx)
	b, _ := testutil.NewUser(t, ctx)

	// Neither has bought anything yet, so there is nothing to collide.
	testutil.SetRawUserField(t, ctx, a, "appStore", bson.M{"accountToken": "a"})
	testutil.SetRawUserField(t, ctx, b, "appStore", bson.M{"accountToken": "b"})

	testutil.SetRawUserField(t, ctx, a, "appStore.originalTransactionId", a.ID)
	_, err := testutil.Mongo().Database("test").Collection("users").UpdateOne(ctx,
		bson.M{"_id": b.Key}, bson.M{"$set": bson.M{"appStore.originalTransactionId": a.ID}})
	if !mongo.IsDuplicateKeyError(err) {
		t.Errorf("want a duplicate key error, got %v", err)
	}
}

func TestAppStoreTokenLookupUsesItsIndex(t *testing.T) {
	// The read in UserStore.GetUserByAppStoreToken.
	var plan bson.M
	err := testutil.Mongo().Database("test").RunCommand(context.Background(), bson.D{
		primitive.E{Key: "explain", Value: bson.D{
			primitive.E{Key: "find", Value: "users"},
			primitive.E{Key: "filter", Value: bson.M{"appStore.accountToken": "a"}},
		}},
	}).Decode(&plan)
	if err != nil {
		t.Fatal(err)
	}

	winner := fmt.Sprint(plan["queryPlanner"].(bson.M)["winningPlan"])
	if !strings.Contains(winner, "appStore_accountToken") {
		t.Errorf("plan does not use the index: %s", winner)
	}
}
