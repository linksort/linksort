package integ_test

import (
	"context"
	"encoding/json"
	"errors"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/linksort/linksort/billing"
	"github.com/linksort/linksort/handler"
	"github.com/linksort/linksort/model"
	"github.com/linksort/linksort/testutil"
)

// grandfatherCutoff is BILLING_GRANDFATHER_BEFORE in these tests: accounts
// created before it keep every feature.
var grandfatherCutoff = time.Date(2025, 1, 1, 0, 0, 0, 0, time.UTC)

// call sends a request as the user (nil for none) to the handler.
func call(t *testing.T, h http.Handler, method, path string, u *model.User, body string) *httptest.ResponseRecorder {
	t.Helper()

	req := httptest.NewRequest(method, path, strings.NewReader(body))
	if body != "" {
		req.Header.Set("Content-Type", "application/json")
	}

	if u != nil {
		req.Header.Set("X-Csrf-Token", testutil.UserCSRF(u.SessionID))
		req.AddCookie(&http.Cookie{Name: "session_id", Value: u.SessionID})
	}

	rec := httptest.NewRecorder()
	h.ServeHTTP(rec, req)

	return rec
}

func decode(t *testing.T, rec *httptest.ResponseRecorder) obj {
	t.Helper()

	var out obj
	if err := json.Unmarshal(rec.Body.Bytes(), &out); err != nil {
		t.Fatalf("response is not a JSON object: %v: %s", err, rec.Body.String())
	}

	return out
}

func expectStatus(t *testing.T, rec *httptest.ResponseRecorder, status int) {
	t.Helper()

	if rec.Code != status {
		t.Fatalf("expected status %d, got %d: %s", status, rec.Code, rec.Body.String())
	}
}

// getUserJSON returns the "user" object of GET /api/users.
func getUserJSON(t *testing.T, h http.Handler, u *model.User) obj {
	t.Helper()

	rec := call(t, h, http.MethodGet, "/api/users", u, "")
	expectStatus(t, rec, http.StatusOK)

	return decode(t, rec)["user"].(obj)
}

// subscribe takes the user through checkout on the fake provider: POST
// /api/billing/checkout, then the fake checkout page, which delivers the
// signed webhook events and redirects back to the app.
func subscribe(t *testing.T, env *testutil.BillingEnv, u *model.User) {
	t.Helper()

	rec := call(t, env.Handler, http.MethodPost, "/api/billing/checkout", u, "")
	expectStatus(t, rec, http.StatusOK)

	url := decode(t, rec)["url"].(string)
	if !strings.HasPrefix(url, billing.FakePathPrefix+"checkout/") {
		t.Fatalf("unexpected checkout URL %q", url)
	}

	rec = call(t, env.Handler, http.MethodGet, url, nil, "")
	expectStatus(t, rec, http.StatusSeeOther)
	assertEqual(t, rec.Header().Get("Location"), "/account?billing=success")
}

// openPortal opens the portal and follows the fake portal page with the
// given action.
func openPortal(t *testing.T, env *testutil.BillingEnv, u *model.User, action string) {
	t.Helper()

	rec := call(t, env.Handler, http.MethodPost, "/api/billing/portal", u, "")
	expectStatus(t, rec, http.StatusOK)

	url := decode(t, rec)["url"].(string)
	if action != "" {
		url += "?action=" + action
	}

	rec = call(t, env.Handler, http.MethodGet, url, nil, "")
	expectStatus(t, rec, http.StatusSeeOther)
	assertEqual(t, rec.Header().Get("Location"), "/account")
}

func storedBilling(t *testing.T, u *model.User) *model.BillingState {
	t.Helper()

	st := testutil.GetUser(t, context.Background(), u.Email).BillingState
	if st == nil {
		t.Fatal("user has no billing state")
	}

	return st
}

func postWebhook(t *testing.T, h http.Handler, payload []byte, signature string) *httptest.ResponseRecorder {
	t.Helper()

	req := httptest.NewRequest(http.MethodPost, "/api/billing/webhook", strings.NewReader(string(payload)))
	req.Header.Set("Content-Type", "application/json")
	if signature != "" {
		req.Header.Set("Stripe-Signature", signature)
	}

	rec := httptest.NewRecorder()
	h.ServeHTTP(rec, req)

	return rec
}

func upgradeRequired(feature, name string) obj {
	return obj{
		"message": "Upgrade to Linksort Plus to use " + name + ".",
		"code":    "upgrade_required",
		"feature": feature,
	}
}

// gatedRoute is a route that creates AI output.
type gatedRoute struct {
	Name    string
	Feature string
	Message string
	// Do calls the route as the user and returns the response.
	Do func(t *testing.T, h http.Handler, u *model.User) *httptest.ResponseRecorder
}

var gatedRoutes = []gatedRoute{
	{
		Name: "POST /api/conversations", Feature: "assistant", Message: "the AI assistant",
		Do: func(t *testing.T, h http.Handler, u *model.User) *httptest.ResponseRecorder {
			return call(t, h, http.MethodPost, "/api/conversations", u, "{}")
		},
	},
	{
		Name: "PUT /api/conversations/{id}/converse", Feature: "assistant", Message: "the AI assistant",
		Do: func(t *testing.T, h http.Handler, u *model.User) *httptest.ResponseRecorder {
			conv, err := testutil.NewConversation(t, context.Background(), u)
			if err != nil {
				t.Fatal(err)
			}

			return call(t, h, http.MethodPut, "/api/conversations/"+conv.ID+"/converse", u, `{"message":"Hello"}`)
		},
	},
	{
		Name: "POST /api/conversations/review", Feature: "assistant", Message: "the AI assistant",
		Do: func(t *testing.T, h http.Handler, u *model.User) *httptest.ResponseRecorder {
			return call(t, h, http.MethodPost, "/api/conversations/review", u, "{}")
		},
	},
	{
		Name: "POST /api/links/{id}/summarize", Feature: "summaries", Message: "AI summaries",
		Do: func(t *testing.T, h http.Handler, u *model.User) *httptest.ResponseRecorder {
			lnk := newSummarizableLink(t, u)
			return call(t, h, http.MethodPost, "/api/links/"+lnk.ID+"/summarize", u, "")
		},
	},
}

func TestBillingGatedRoutes(t *testing.T) {
	ctx := context.Background()
	env := testutil.BillingHandler(t, grandfatherCutoff)

	free, _ := testutil.NewUser(t, ctx)
	plus, _ := testutil.NewUser(t, ctx)
	subscribe(t, env, plus)
	grandfathered, _ := testutil.NewUserCreatedAt(t, ctx, grandfatherCutoff.Add(-time.Hour))
	offUser, _ := testutil.NewUser(t, ctx)

	for _, route := range gatedRoutes {
		route := route

		t.Run(route.Name, func(t *testing.T) {
			t.Run("free", func(t *testing.T) {
				rec := route.Do(t, env.Handler, free)
				expectStatus(t, rec, http.StatusPaymentRequired)
				assertEqual(t, decode(t, rec), upgradeRequired(route.Feature, route.Message))
			})

			for _, c := range []struct {
				Name string
				H    http.Handler
				U    *model.User
			}{
				{"plus", env.Handler, plus},
				{"grandfathered", env.Handler, grandfathered},
				{"billing off", testutil.Handler(), offUser},
			} {
				t.Run(c.Name, func(t *testing.T) {
					rec := route.Do(t, c.H, c.U)
					if rec.Code < 200 || rec.Code > 299 {
						t.Fatalf("expected success, got %d: %s", rec.Code, rec.Body.String())
					}
				})
			}
		})
	}

	t.Run("reading conversations stays open", func(t *testing.T) {
		conv, err := testutil.NewConversation(t, ctx, free)
		if err != nil {
			t.Fatal(err)
		}

		expectStatus(t, call(t, env.Handler, http.MethodGet, "/api/conversations", free, ""), http.StatusOK)
		expectStatus(t, call(t, env.Handler, http.MethodGet, "/api/conversations/"+conv.ID, free, ""), http.StatusOK)
	})

	t.Run("an ineligible article does not require an upgrade", func(t *testing.T) {
		lnk := testutil.NewLink(t, ctx, free)
		lnk.Corpus = "Only a teaser."
		if _, err := testutil.LinkStore().UpdateLink(ctx, lnk); err != nil {
			t.Fatal(err)
		}

		rec := call(t, env.Handler, http.MethodPost, "/api/links/"+lnk.ID+"/summarize", free, "")
		expectStatus(t, rec, http.StatusOK)
		assertEqual(t, decode(t, rec)["link"].(obj)["summary"], "")
	})

	t.Run("an existing summary is returned to free users", func(t *testing.T) {
		lnk := newSummarizableLink(t, free)
		lnk.Summary = "an old summary"
		if _, err := testutil.LinkStore().UpdateLink(ctx, lnk); err != nil {
			t.Fatal(err)
		}

		rec := call(t, env.Handler, http.MethodPost, "/api/links/"+lnk.ID+"/summarize", free, "")
		expectStatus(t, rec, http.StatusOK)
		assertEqual(t, decode(t, rec)["link"].(obj)["summary"], "an old summary")
	})
}

func TestBillingCreateLinkAutoTags(t *testing.T) {
	ctx := context.Background()
	env := testutil.BillingHandler(t, grandfatherCutoff)

	free, _ := testutil.NewUser(t, ctx)
	plus, _ := testutil.NewUser(t, ctx)
	subscribe(t, env, plus)
	grandfathered, _ := testutil.NewUserCreatedAt(t, ctx, grandfatherCutoff.Add(-time.Hour))

	for _, c := range []struct {
		Name       string
		U          *model.User
		ExpectTags bool
	}{
		{"free", free, false},
		{"plus", plus, true},
		{"grandfathered", grandfathered, true},
	} {
		t.Run(c.Name, func(t *testing.T) {
			rec := call(t, env.Handler, http.MethodPost, "/api/links", c.U, `{"url":"https://example.com/`+c.Name+`"}`)
			expectStatus(t, rec, http.StatusCreated)

			skipped := env.Analyzer.Skipped()
			assertEqual(t, skipped[len(skipped)-1], !c.ExpectTags)

			tags := decode(t, rec)["link"].(obj)["tagDetails"].([]interface{})
			assertEqual(t, len(tags) > 0, c.ExpectTags)
		})
	}

	t.Run("billing off", func(t *testing.T) {
		u, _ := testutil.NewUser(t, ctx)
		h := testutil.HandlerWithAnalyzer(env.Analyzer)

		rec := call(t, h, http.MethodPost, "/api/links", u, `{"url":"https://example.com/off"}`)
		expectStatus(t, rec, http.StatusCreated)

		tags := decode(t, rec)["link"].(obj)["tagDetails"].([]interface{})
		assertEqual(t, len(tags) > 0, true)
	})
}

func TestBillingUserObject(t *testing.T) {
	ctx := context.Background()
	env := testutil.BillingHandler(t, grandfatherCutoff)
	price := obj{"unitAmount": float64(500), "currency": "usd", "interval": "month", "intervalCount": float64(1)}
	none := obj{"assistant": false, "autoTags": false, "summaries": false}
	all := obj{"assistant": true, "autoTags": true, "summaries": true}

	t.Run("free", func(t *testing.T) {
		u, _ := testutil.NewUser(t, ctx)
		got := getUserJSON(t, env.Handler, u)

		assertEqual(t, got["plan"], "free")
		assertEqual(t, got["features"], none)
		assertEqual(t, got["billing"], obj{
			"enabled": true, "status": "none", "currentPeriodEnd": nil,
			"cancelAtPeriodEnd": false, "canManage": false, "price": price,
		})
	})

	t.Run("plus", func(t *testing.T) {
		u, _ := testutil.NewUser(t, ctx)
		subscribe(t, env, u)
		got := getUserJSON(t, env.Handler, u)

		assertEqual(t, got["plan"], "plus")
		assertEqual(t, got["features"], all)

		b := got["billing"].(obj)
		assertEqual(t, b["status"], "active")
		assertEqual(t, b["canManage"], true)
		assertEqual(t, b["cancelAtPeriodEnd"], false)
		assertEqual(t, b["price"], price)

		end, err := time.Parse(time.RFC3339, b["currentPeriodEnd"].(string))
		if err != nil || end.Before(time.Now().AddDate(0, 0, 27)) {
			t.Errorf("unexpected currentPeriodEnd %v (%v)", b["currentPeriodEnd"], err)
		}

		// Server-managed fields stay out of the JSON.
		if _, ok := got["billingState"]; ok {
			t.Error("the stored billing state must not be serialized")
		}
		if strings.Contains(call(t, env.Handler, http.MethodGet, "/api/users", u, "").Body.String(), "cus_") {
			t.Error("the customer ID must not be serialized")
		}
	})

	t.Run("grandfathered", func(t *testing.T) {
		u, _ := testutil.NewUserCreatedAt(t, ctx, grandfatherCutoff.Add(-24*time.Hour))
		got := getUserJSON(t, env.Handler, u)

		assertEqual(t, got["plan"], "plus")
		assertEqual(t, got["features"], all)
		assertEqual(t, got["billing"].(obj)["status"], "grandfathered")
		assertEqual(t, got["billing"].(obj)["canManage"], false)
		assertEqual(t, got["billing"].(obj)["currentPeriodEnd"], nil)
	})

	t.Run("nobody is grandfathered without a cutoff", func(t *testing.T) {
		noCutoff := testutil.BillingHandler(t, time.Time{})
		u, _ := testutil.NewUserCreatedAt(t, ctx, time.Date(2019, 1, 1, 0, 0, 0, 0, time.UTC))

		assertEqual(t, getUserJSON(t, noCutoff.Handler, u)["plan"], "free")
	})

	t.Run("billing off", func(t *testing.T) {
		u, _ := testutil.NewUser(t, ctx)
		got := getUserJSON(t, testutil.Handler(), u)

		assertEqual(t, got["plan"], "plus")
		assertEqual(t, got["features"], all)
		assertEqual(t, got["billing"], obj{
			"enabled": false, "status": "none", "currentPeriodEnd": nil,
			"cancelAtPeriodEnd": false, "canManage": false, "price": nil,
		})
	})

	t.Run("sign-in returns the same fields", func(t *testing.T) {
		u, pw := testutil.NewUser(t, ctx)
		body, _ := json.Marshal(obj{"email": u.Email, "password": pw})
		rec := call(t, env.Handler, http.MethodPost, "/api/users/sessions", nil, string(body))
		expectStatus(t, rec, http.StatusCreated)

		got := decode(t, rec)["user"].(obj)
		assertEqual(t, got["plan"], "free")
		assertEqual(t, got["features"], none)
	})
}

func TestBillingCutoffMovedLater(t *testing.T) {
	env := testutil.BillingHandler(t, grandfatherCutoff)
	u, _ := testutil.NewUserCreatedAt(t, context.Background(), grandfatherCutoff.Add(time.Hour))
	subscribe(t, env, u)

	later := testutil.BillingHandlerWith(t, grandfatherCutoff.Add(2*time.Hour), func(c *handler.BillingConfig) {
		c.Provider = env.Fake
	})
	view := getUserJSON(t, later.Handler, u)["billing"].(obj)
	assertEqual(t, view["status"], "grandfathered")
	assertEqual(t, view["canManage"], true)
	expectStatus(t, call(t, later.Handler, http.MethodPost, "/api/billing/checkout", u, ""), http.StatusConflict)

	openPortal(t, later, u, "cancel")
	view = getUserJSON(t, later.Handler, u)["billing"].(obj)
	assertEqual(t, view["canManage"], true)
	assertEqual(t, view["cancelAtPeriodEnd"], true)
	assertEqual(t, view["currentPeriodEnd"], storedBilling(t, u).CurrentPeriodEnd.UTC().Format(time.RFC3339))

	openPortal(t, later, u, "cancel_now")
	got := getUserJSON(t, later.Handler, u)
	assertEqual(t, got["plan"], "plus")
	assertEqual(t, got["billing"].(obj)["canManage"], false)
}

func TestBillingTrial(t *testing.T) {
	ctx := context.Background()
	env := testutil.BillingHandlerWith(t, grandfatherCutoff, func(c *handler.BillingConfig) {
		c.TrialFrom = time.Now().Add(-30 * 24 * time.Hour)
	})

	t.Run("starts at sign-up and ends when the plan is bought", func(t *testing.T) {
		u, _ := testutil.NewUser(t, ctx)

		got := getUserJSON(t, env.Handler, u)
		assertEqual(t, got["plan"], "plus")
		assertEqual(t, got["features"], obj{"assistant": true, "autoTags": true, "summaries": true})
		assertEqual(t, got["billing"].(obj)["status"], "none")
		assertEqual(t, got["billing"].(obj)["canManage"], false)
		if got["billing"].(obj)["trialEndsAt"] == nil {
			t.Error("trialEndsAt is missing")
		}
		expectStatus(t, call(t, env.Handler, http.MethodPost, "/api/conversations", u, "{}"), http.StatusCreated)

		subscribe(t, env, u)

		got = getUserJSON(t, env.Handler, u)
		assertEqual(t, got["plan"], "plus")
		assertEqual(t, got["billing"].(obj)["status"], "active")
		if _, ok := got["billing"].(obj)["trialEndsAt"]; ok {
			t.Error("trialEndsAt must be gone after buying the plan")
		}
	})

	t.Run("over after 7 days", func(t *testing.T) {
		u, _ := testutil.NewUserCreatedAt(t, ctx, time.Now().Add(-billing.TrialLength))

		got := getUserJSON(t, env.Handler, u)
		assertEqual(t, got["plan"], "free")
		if _, ok := got["billing"].(obj)["trialEndsAt"]; ok {
			t.Error("trialEndsAt must be gone after the trial")
		}
		expectStatus(t, call(t, env.Handler, http.MethodPost, "/api/conversations", u, "{}"), http.StatusPaymentRequired)
	})
}

func TestBillingCheckoutAndPortal(t *testing.T) {
	ctx := context.Background()
	env := testutil.BillingHandler(t, grandfatherCutoff)

	t.Run("billing off answers 404", func(t *testing.T) {
		u, _ := testutil.NewUser(t, ctx)
		for _, path := range []string{"/api/billing/checkout", "/api/billing/portal"} {
			rec := call(t, testutil.Handler(), http.MethodPost, path, u, "")
			expectStatus(t, rec, http.StatusNotFound)
		}
	})

	t.Run("requires a session and CSRF token", func(t *testing.T) {
		expectStatus(t, call(t, env.Handler, http.MethodPost, "/api/billing/checkout", nil, ""), http.StatusUnauthorized)

		u, _ := testutil.NewUser(t, ctx)
		req := httptest.NewRequest(http.MethodPost, "/api/billing/checkout", nil)
		req.AddCookie(&http.Cookie{Name: "session_id", Value: u.SessionID})
		rec := httptest.NewRecorder()
		env.Handler.ServeHTTP(rec, req)
		expectStatus(t, rec, http.StatusForbidden)
	})

	t.Run("portal without a customer is a conflict", func(t *testing.T) {
		u, _ := testutil.NewUser(t, ctx)
		expectStatus(t, call(t, env.Handler, http.MethodPost, "/api/billing/portal", u, ""), http.StatusConflict)
	})

	t.Run("grandfathered users cannot check out", func(t *testing.T) {
		u, _ := testutil.NewUserCreatedAt(t, ctx, grandfatherCutoff.Add(-time.Hour))
		expectStatus(t, call(t, env.Handler, http.MethodPost, "/api/billing/checkout", u, ""), http.StatusConflict)
	})

	t.Run("abandoned checkout leaves the user free", func(t *testing.T) {
		u, _ := testutil.NewUser(t, ctx)
		rec := call(t, env.Handler, http.MethodPost, "/api/billing/checkout", u, "")
		expectStatus(t, rec, http.StatusOK)

		rec = call(t, env.Handler, http.MethodGet, decode(t, rec)["url"].(string)+"?cancel=1", nil, "")
		expectStatus(t, rec, http.StatusSeeOther)
		assertEqual(t, rec.Header().Get("Location"), "/account?billing=canceled")
		assertEqual(t, getUserJSON(t, env.Handler, u)["plan"], "free")

		// Checking out again reuses the customer.
		customerID := storedBilling(t, u).CustomerID
		subscribe(t, env, u)
		assertEqual(t, storedBilling(t, u).CustomerID, customerID)
		assertEqual(t, getUserJSON(t, env.Handler, u)["plan"], "plus")
	})

	t.Run("subscribe, cancel at period end, period ends", func(t *testing.T) {
		u, _ := testutil.NewUser(t, ctx)
		subscribe(t, env, u)

		// A second checkout is refused.
		expectStatus(t, call(t, env.Handler, http.MethodPost, "/api/billing/checkout", u, ""), http.StatusConflict)

		openPortal(t, env, u, "cancel")
		got := getUserJSON(t, env.Handler, u)
		assertEqual(t, got["plan"], "plus")
		assertEqual(t, got["billing"].(obj)["status"], "active")
		assertEqual(t, got["billing"].(obj)["cancelAtPeriodEnd"], true)

		openPortal(t, env, u, "resume")
		assertEqual(t, getUserJSON(t, env.Handler, u)["billing"].(obj)["cancelAtPeriodEnd"], false)

		openPortal(t, env, u, "cancel")

		// The period ends before Stripe's customer.subscription.deleted
		// arrives: access ends anyway.
		subID := storedBilling(t, u).SubscriptionID
		env.Fake.UpdateSubscription(subID, func(s *billing.Subscription) {
			s.CurrentPeriodEnd = time.Now().Add(-time.Minute)
		})
		payload, sig := env.Fake.SubscriptionEvent("customer.subscription.updated", subID)
		expectStatus(t, postWebhook(t, env.Handler, payload, sig), http.StatusNoContent)

		got = getUserJSON(t, env.Handler, u)
		assertEqual(t, got["plan"], "free")
		assertEqual(t, got["billing"].(obj)["status"], "canceled")
		assertEqual(t, got["billing"].(obj)["canManage"], false)
		expectStatus(t, call(t, env.Handler, http.MethodPost, "/api/conversations", u, "{}"), http.StatusPaymentRequired)
	})

	t.Run("cancel now", func(t *testing.T) {
		u, _ := testutil.NewUser(t, ctx)
		subscribe(t, env, u)
		openPortal(t, env, u, "cancel_now")

		got := getUserJSON(t, env.Handler, u)
		assertEqual(t, got["plan"], "free")
		assertEqual(t, got["billing"].(obj)["status"], "canceled")

		// A canceled subscriber can subscribe again.
		subscribe(t, env, u)
		assertEqual(t, getUserJSON(t, env.Handler, u)["plan"], "plus")
	})

	t.Run("past_due keeps access, unpaid does not", func(t *testing.T) {
		u, _ := testutil.NewUser(t, ctx)
		subscribe(t, env, u)

		openPortal(t, env, u, "past_due")
		got := getUserJSON(t, env.Handler, u)
		assertEqual(t, got["plan"], "plus")
		assertEqual(t, got["billing"].(obj)["status"], "past_due")

		openPortal(t, env, u, "unpaid")
		got = getUserJSON(t, env.Handler, u)
		assertEqual(t, got["billing"].(obj)["canManage"], true)
		assertEqual(t, got["plan"], "free")
		assertEqual(t, got["billing"].(obj)["status"], "past_due")

		// Still subscribed as far as checkout is concerned: fix it in the
		// portal instead of paying twice.
		expectStatus(t, call(t, env.Handler, http.MethodPost, "/api/billing/checkout", u, ""), http.StatusConflict)
	})

	t.Run("invoice.payment_failed triggers a sync", func(t *testing.T) {
		u, _ := testutil.NewUser(t, ctx)
		subscribe(t, env, u)

		st := storedBilling(t, u)
		env.Fake.UpdateSubscription(st.SubscriptionID, func(s *billing.Subscription) { s.Status = "past_due" })

		payload, sig := env.Fake.Event("invoice.payment_failed", map[string]interface{}{
			"id": "in_fake_1", "object": "invoice", "customer": st.CustomerID,
		})
		expectStatus(t, postWebhook(t, env.Handler, payload, sig), http.StatusNoContent)
		assertEqual(t, getUserJSON(t, env.Handler, u)["billing"].(obj)["status"], "past_due")
	})

	t.Run("provider outage at checkout", func(t *testing.T) {
		u, _ := testutil.NewUser(t, ctx)
		env.Fake.FailWith(errors.New("stripe is down"))
		defer env.Fake.FailWith(nil)

		rec := call(t, env.Handler, http.MethodPost, "/api/billing/checkout", u, "")
		expectStatus(t, rec, http.StatusInternalServerError)
	})
}

func TestBillingWebhook(t *testing.T) {
	ctx := context.Background()
	env := testutil.BillingHandler(t, grandfatherCutoff)

	t.Run("signature", func(t *testing.T) {
		u, _ := testutil.NewUser(t, ctx)
		subscribe(t, env, u)
		payload, goodSig := env.Fake.SubscriptionEvent("customer.subscription.updated", storedBilling(t, u).SubscriptionID)

		other := billing.NewFake()
		other.WebhookSecret = "whsec_someone_else"
		_, otherSig := other.Event("customer.subscription.updated", nil)
		forged := other.Sign(payload)

		for _, c := range []struct{ Name, Sig string }{
			{"missing", ""},
			{"garbage", "t=1,v1=deadbeef"},
			{"signature of another payload", otherSig},
			{"signed with another secret", forged},
		} {
			t.Run(c.Name, func(t *testing.T) {
				rec := postWebhook(t, env.Handler, payload, c.Sig)
				expectStatus(t, rec, http.StatusBadRequest)
				assertEqual(t, decode(t, rec), obj{"message": "Invalid webhook signature."})
			})
		}

		t.Run("tampered payload", func(t *testing.T) {
			tampered := []byte(strings.Replace(string(payload), `"active"`, `"canceled"`, 1))
			expectStatus(t, postWebhook(t, env.Handler, tampered, goodSig), http.StatusBadRequest)
		})

		t.Run("valid, without session or CSRF token", func(t *testing.T) {
			expectStatus(t, postWebhook(t, env.Handler, payload, goodSig), http.StatusNoContent)
		})
	})

	t.Run("a forged event cannot grant access", func(t *testing.T) {
		u, _ := testutil.NewUser(t, ctx)
		subscribe(t, env, u)
		openPortal(t, env, u, "cancel_now")
		st := storedBilling(t, u)

		// Even a validly signed event only triggers a re-read from the
		// provider; its contents are not trusted.
		payload, sig := env.Fake.Event("customer.subscription.updated", map[string]interface{}{
			"id": st.SubscriptionID, "object": "subscription", "customer": st.CustomerID, "status": "active",
		})
		expectStatus(t, postWebhook(t, env.Handler, payload, sig), http.StatusNoContent)
		assertEqual(t, getUserJSON(t, env.Handler, u)["plan"], "free")
	})

	t.Run("duplicate events are processed once", func(t *testing.T) {
		u, _ := testutil.NewUser(t, ctx)
		subscribe(t, env, u)
		subID := storedBilling(t, u).SubscriptionID

		env.Fake.UpdateSubscription(subID, func(s *billing.Subscription) { s.CancelAtPeriodEnd = true })
		payload, sig := env.Fake.SubscriptionEvent("customer.subscription.updated", subID)
		expectStatus(t, postWebhook(t, env.Handler, payload, sig), http.StatusNoContent)
		assertEqual(t, storedBilling(t, u).CancelAtPeriodEnd, true)

		// Change the subscription behind the app's back and redeliver the
		// same event (same ID): it is skipped, so nothing changes.
		env.Fake.UpdateSubscription(subID, func(s *billing.Subscription) { s.CancelAtPeriodEnd = false })
		syncedAt := storedBilling(t, u).SyncedAt
		expectStatus(t, postWebhook(t, env.Handler, payload, sig), http.StatusNoContent)
		assertEqual(t, storedBilling(t, u).CancelAtPeriodEnd, true)
		assertEqual(t, storedBilling(t, u).SyncedAt.Equal(syncedAt), true)

		// A new event syncs again.
		payload, sig = env.Fake.SubscriptionEvent("customer.subscription.updated", subID)
		expectStatus(t, postWebhook(t, env.Handler, payload, sig), http.StatusNoContent)
		assertEqual(t, storedBilling(t, u).CancelAtPeriodEnd, false)
	})

	t.Run("out-of-order events end in the current state", func(t *testing.T) {
		u, _ := testutil.NewUser(t, ctx)
		subscribe(t, env, u)
		st := storedBilling(t, u)

		// Capture the "created" event now, while the subscription is
		// active, but deliver it after the cancellation.
		stale, staleSig := env.Fake.SubscriptionEvent("customer.subscription.created", st.SubscriptionID)
		openPortal(t, env, u, "cancel_now")
		expectStatus(t, postWebhook(t, env.Handler, stale, staleSig), http.StatusNoContent)

		assertEqual(t, getUserJSON(t, env.Handler, u)["billing"].(obj)["status"], "canceled")
		assertEqual(t, getUserJSON(t, env.Handler, u)["plan"], "free")
	})

	t.Run("checkout.session.completed before the user has a customer", func(t *testing.T) {
		// The customer is normally stored before checkout; this covers a
		// lost write by linking through client_reference_id.
		u, _ := testutil.NewUser(t, ctx)
		rec := call(t, env.Handler, http.MethodPost, "/api/billing/checkout", u, "")
		expectStatus(t, rec, http.StatusOK)
		customerID := storedBilling(t, u).CustomerID
		testutil.SetRawUserField(t, ctx, u, "billing", map[string]interface{}{})

		rec = call(t, env.Handler, http.MethodGet, decode(t, rec)["url"].(string), nil, "")
		expectStatus(t, rec, http.StatusSeeOther)

		assertEqual(t, storedBilling(t, u).CustomerID, customerID)
		assertEqual(t, getUserJSON(t, env.Handler, u)["plan"], "plus")
	})

	t.Run("unknown customers and ignored events are acknowledged", func(t *testing.T) {
		payload, sig := env.Fake.Event("customer.subscription.updated", map[string]interface{}{
			"id": "sub_x", "object": "subscription", "customer": "cus_nobody",
		})
		expectStatus(t, postWebhook(t, env.Handler, payload, sig), http.StatusNoContent)

		payload, sig = env.Fake.Event("product.created", map[string]interface{}{"id": "prod_x", "object": "product"})
		expectStatus(t, postWebhook(t, env.Handler, payload, sig), http.StatusNoContent)
	})

	t.Run("billing off answers 404", func(t *testing.T) {
		payload, sig := env.Fake.Event("product.created", map[string]interface{}{"id": "prod_x", "object": "product"})
		expectStatus(t, postWebhook(t, testutil.Handler(), payload, sig), http.StatusNotFound)
	})
}

func TestBillingCannotBeSetByClients(t *testing.T) {
	ctx := context.Background()
	env := testutil.BillingHandler(t, grandfatherCutoff)
	u, _ := testutil.NewUser(t, ctx)

	for _, body := range []string{
		`{"plan":"plus"}`,
		`{"features":{"assistant":true,"autoTags":true,"summaries":true}}`,
		`{"billing":{"enabled":false,"status":"active"}}`,
		`{"billingState":{"status":"active"}}`,
		`{"BillingState":{"Status":"active"}}`,
		`{"createdAt":"2000-01-01T00:00:00Z"}`,
		`{"firstName":"Mallory","billing":{"status":"active"}}`,
	} {
		t.Run(body, func(t *testing.T) {
			expectStatus(t, call(t, env.Handler, http.MethodPatch, "/api/users", u, body), http.StatusBadRequest)
		})
	}

	got := getUserJSON(t, env.Handler, u)
	assertEqual(t, got["plan"], "free")
	assertEqual(t, got["features"], obj{"assistant": false, "autoTags": false, "summaries": false})
	expectStatus(t, call(t, env.Handler, http.MethodPost, "/api/conversations", u, "{}"), http.StatusPaymentRequired)

	if _, ok := testutil.RawUser(t, ctx, u)["billing"]; ok {
		t.Error("the user must have no stored billing state")
	}
}

func TestBillingSurvivesUserUpdates(t *testing.T) {
	ctx := context.Background()
	env := testutil.BillingHandler(t, grandfatherCutoff)
	u, _ := testutil.NewUser(t, ctx)

	// A copy of the user loaded before she subscribed, as a slow request
	// would hold it.
	stale := testutil.GetUser(t, ctx, u.Email)

	subscribe(t, env, u)

	stale.FirstName = "Renamed"
	testutil.UpdateUser(t, ctx, stale)

	st := storedBilling(t, u)
	assertEqual(t, st.Status, "active")
	assertEqual(t, testutil.GetUser(t, ctx, u.Email).FirstName, "Renamed")

	// Updating through the API keeps it too.
	expectStatus(t, call(t, env.Handler, http.MethodPatch, "/api/users", u, `{"lastName":"Again"}`), http.StatusOK)
	assertEqual(t, storedBilling(t, u).Status, "active")
	assertEqual(t, getUserJSON(t, env.Handler, u)["plan"], "plus")
}

func TestBillingDeleteAccount(t *testing.T) {
	ctx := context.Background()
	env := testutil.BillingHandler(t, grandfatherCutoff)

	t.Run("deletes the customer, which cancels the subscription", func(t *testing.T) {
		u, _ := testutil.NewUser(t, ctx)
		subscribe(t, env, u)
		customerID := storedBilling(t, u).CustomerID

		expectStatus(t, call(t, env.Handler, http.MethodDelete, "/api/users", u, ""), http.StatusNoContent)
		assertEqual(t, env.Fake.IsCustomerDeleted(customerID), true)

		// Stripe's customer.subscription.deleted that follows is
		// acknowledged.
		payload, sig := env.Fake.Event("customer.subscription.deleted", map[string]interface{}{
			"id": "sub_gone", "object": "subscription", "customer": customerID,
		})
		expectStatus(t, postWebhook(t, env.Handler, payload, sig), http.StatusNoContent)
	})

	t.Run("keeps the account if the provider fails", func(t *testing.T) {
		u, _ := testutil.NewUser(t, ctx)
		subscribe(t, env, u)

		env.Fake.FailWith(errors.New("stripe is down"))
		rec := call(t, env.Handler, http.MethodDelete, "/api/users", u, "")
		env.Fake.FailWith(nil)

		expectStatus(t, rec, http.StatusInternalServerError)
		assertEqual(t, getUserJSON(t, env.Handler, u)["plan"], "plus")

		expectStatus(t, call(t, env.Handler, http.MethodDelete, "/api/users", u, ""), http.StatusNoContent)
	})

	t.Run("users without a customer are deleted without calling the provider", func(t *testing.T) {
		u, _ := testutil.NewUser(t, ctx)
		env.Fake.FailWith(errors.New("must not be called"))
		defer env.Fake.FailWith(nil)

		expectStatus(t, call(t, env.Handler, http.MethodDelete, "/api/users", u, ""), http.StatusNoContent)
	})
}

func TestBillingMCP(t *testing.T) {
	ctx := context.Background()
	env := testutil.BillingHandler(t, grandfatherCutoff)

	free, _ := testutil.NewUser(t, ctx)
	plus, _ := testutil.NewUser(t, ctx)
	subscribe(t, env, plus)

	t.Run("summarize_link needs an upgrade on the free plan", func(t *testing.T) {
		lnk := newSummarizableLink(t, free)

		isError, text := callToolOn(t, env.Handler, free, "summarize_link", obj{"linkId": lnk.ID})
		assertEqual(t, isError, true)
		assertContains(t, text, "Upgrade to Linksort Plus to use AI summaries.")
		assertContains(t, text, "upgrade_required")
	})

	t.Run("summarize_link works on Plus", func(t *testing.T) {
		lnk := newSummarizableLink(t, plus)

		isError, text := callToolOn(t, env.Handler, plus, "summarize_link", obj{"linkId": lnk.ID})
		assertEqual(t, isError, false)
		assertContains(t, text, `"summary":"summary"`)
	})

	t.Run("create_link skips auto-tagging on the free plan", func(t *testing.T) {
		isError, _ := callToolOn(t, env.Handler, free, "create_link", obj{"url": "https://example.com/mcp"})
		assertEqual(t, isError, false)

		skipped := env.Analyzer.Skipped()
		assertEqual(t, skipped[len(skipped)-1], true)
	})

	t.Run("get_user reports plan and features", func(t *testing.T) {
		_, text := callToolOn(t, env.Handler, free, "get_user", nil)

		var out obj
		if err := json.Unmarshal([]byte(text), &out); err != nil {
			t.Fatal(err)
		}

		assertEqual(t, out["user"].(obj)["plan"], "free")
		assertEqual(t, out["user"].(obj)["features"], obj{"assistant": false, "autoTags": false, "summaries": false})
	})
}

func TestBillingMissingCustomer(t *testing.T) {
	ctx := context.Background()
	env := testutil.BillingHandler(t, grandfatherCutoff)

	t.Run("deleted after opening checkout", func(t *testing.T) {
		u, _ := testutil.NewUser(t, ctx)
		expectStatus(t, call(t, env.Handler, http.MethodPost, "/api/billing/checkout", u, ""), http.StatusOK)
		old := storedBilling(t, u).CustomerID
		if err := env.Fake.DeleteCustomer(ctx, old); err != nil {
			t.Fatal(err)
		}

		subscribe(t, env, u)
		st := storedBilling(t, u)
		if st.CustomerID == old || st.Status != "active" {
			t.Fatal("checkout did not subscribe the replacement customer")
		}
	})

	t.Run("checkout replaces unknown customer only after provider recovers", func(t *testing.T) {
		u, _ := testutil.NewUser(t, ctx)
		testutil.SetRawUserField(t, ctx, u, "billing.customerId", "cus_unknown")
		env.Fake.FailWith(errors.New("provider unavailable"))
		defer env.Fake.FailWith(nil)
		for _, path := range []string{"/api/billing/checkout", "/api/billing/portal"} {
			expectStatus(t, call(t, env.Handler, http.MethodPost, path, u, ""), http.StatusInternalServerError)
		}
		assertEqual(t, storedBilling(t, u).CustomerID, "cus_unknown")
		env.Fake.FailWith(nil)

		subscribe(t, env, u)
		st := storedBilling(t, u)
		if st.CustomerID == "cus_unknown" || st.Status != "active" {
			t.Fatal("checkout did not replace the unknown customer")
		}
	})

	t.Run("portal has nothing to manage", func(t *testing.T) {
		u, _ := testutil.NewUser(t, ctx)
		testutil.SetRawUserField(t, ctx, u, "billing", model.BillingState{CustomerID: "cus_missing", Status: "active"})
		rec := call(t, env.Handler, http.MethodPost, "/api/billing/portal", u, "")
		expectStatus(t, rec, http.StatusConflict)
		assertEqual(t, decode(t, rec)["message"], "There is no subscription to manage.")
		st := storedBilling(t, u)
		if st.CustomerID == "cus_missing" || st.CustomerID == "" || st.Status != "" {
			t.Fatal("portal did not clear the old subscription and replace the customer")
		}
		subscribe(t, env, u)
		assertEqual(t, storedBilling(t, u).CustomerID, st.CustomerID)
	})
}

// Hold both requests at the same stale customer, before either can replace it.
type concurrentProvider struct {
	billing.Provider
	ready   chan struct{}
	created chan string
}

func (p *concurrentProvider) ListSubscriptions(ctx context.Context, id string) ([]*billing.Subscription, error) {
	if id == "cus_stale" {
		select {
		case p.ready <- struct{}{}:
		case <-p.ready:
		case <-time.After(5 * time.Second):
			return nil, errors.New("second checkout did not reach the provider")
		}
	}
	return p.Provider.ListSubscriptions(ctx, id)
}

func (p *concurrentProvider) CreateCustomer(ctx context.Context, params *billing.CustomerParams) (string, error) {
	id, err := p.Provider.CreateCustomer(ctx, params)
	p.created <- id
	return id, err
}

func TestBillingConcurrentReplacement(t *testing.T) {
	ctx := context.Background()
	p := &concurrentProvider{ready: make(chan struct{}), created: make(chan string, 2)}
	env := testutil.BillingHandlerWith(t, grandfatherCutoff, func(c *handler.BillingConfig) {
		p.Provider = c.Provider
		c.Provider = p
	})
	u, _ := testutil.NewUser(t, ctx)
	testutil.SetRawUserField(t, ctx, u, "billing.customerId", "cus_stale")
	results := make(chan *httptest.ResponseRecorder, 2)
	for range 2 {
		go func() { results <- call(t, env.Handler, http.MethodPost, "/api/billing/checkout", u, "") }()
	}
	a, b := <-results, <-results
	expectStatus(t, a, http.StatusOK)
	expectStatus(t, b, http.StatusOK)
	st := storedBilling(t, u)
	if st.CustomerID == "" || st.CustomerID == "cus_stale" || len(p.created) == 0 {
		t.Fatal("customer was not replaced")
	}
	close(p.created)
	for id := range p.created {
		assertEqual(t, id, st.CustomerID)
	}
}

func TestBillingCheckoutUsesProviderState(t *testing.T) {
	ctx := context.Background()
	env := testutil.BillingHandler(t, grandfatherCutoff)

	t.Run("canceled at Stripe, deletion event not yet received", func(t *testing.T) {
		u, _ := testutil.NewUser(t, ctx)
		subscribe(t, env, u)
		openPortal(t, env, u, "cancel")

		// The period ends and Stripe cancels the subscription, but
		// customer.subscription.deleted has not arrived: the stored state
		// still says active, set to cancel, period in the past.
		subID := storedBilling(t, u).SubscriptionID
		past := time.Now().Add(-time.Minute)
		env.Fake.UpdateSubscription(subID, func(s *billing.Subscription) {
			s.Status = "canceled"
			s.CurrentPeriodEnd = past
		})
		testutil.SetRawUserField(t, ctx, u, "billing.currentPeriodEnd", past)
		assertEqual(t, storedBilling(t, u).Status, "active")
		assertEqual(t, getUserJSON(t, env.Handler, u)["billing"].(obj)["status"], "canceled")

		// The user is shown as canceled, so she can subscribe again.
		subscribe(t, env, u)
		assertEqual(t, getUserJSON(t, env.Handler, u)["plan"], "plus")
	})

	t.Run("period over, Stripe not done canceling", func(t *testing.T) {
		u, _ := testutil.NewUser(t, ctx)
		subscribe(t, env, u)
		openPortal(t, env, u, "cancel")

		// Stripe itself still reports active with cancel_at_period_end and
		// a period that has ended. Entitlements treat that as canceled, and
		// so does checkout.
		subID := storedBilling(t, u).SubscriptionID
		past := time.Now().Add(-time.Minute)
		env.Fake.UpdateSubscription(subID, func(s *billing.Subscription) { s.CurrentPeriodEnd = past })
		testutil.SetRawUserField(t, ctx, u, "billing.currentPeriodEnd", past)

		rec := call(t, env.Handler, http.MethodPost, "/api/billing/checkout", u, "")
		expectStatus(t, rec, http.StatusOK)
	})

	t.Run("subscription bought elsewhere, event not yet received", func(t *testing.T) {
		u, _ := testutil.NewUser(t, ctx)
		subscribe(t, env, u)

		// Make the stored state stale, as if the checkout's webhook events
		// were still in flight.
		testutil.SetRawUserField(t, ctx, u, "billing.status", "canceled")
		assertEqual(t, getUserJSON(t, env.Handler, u)["plan"], "free")

		// Checkout asks Stripe and refuses to sell a second subscription.
		expectStatus(t, call(t, env.Handler, http.MethodPost, "/api/billing/checkout", u, ""), http.StatusConflict)
		assertEqual(t, storedBilling(t, u).Status, "active")
	})

	t.Run("simultaneous checkouts share one session", func(t *testing.T) {
		u, _ := testutil.NewUser(t, ctx)

		checkoutURL := func() string {
			rec := call(t, env.Handler, http.MethodPost, "/api/billing/checkout", u, "")
			expectStatus(t, rec, http.StatusOK)
			return decode(t, rec)["url"].(string)
		}

		// The key changes once a minute; if this happened to straddle the
		// change, the next pair cannot.
		a, b := checkoutURL(), checkoutURL()
		if a != b {
			a, b = checkoutURL(), checkoutURL()
		}
		assertEqual(t, a, b)
	})
}

func TestBillingWebhookWithoutSecret(t *testing.T) {
	env := testutil.BillingHandlerWith(t, grandfatherCutoff, func(c *handler.BillingConfig) { c.WebhookSecret = "" })

	// An event signed with the empty secret is refused, not processed.
	env.Fake.WebhookSecret = ""
	payload, sig := env.Fake.Event("invoice.paid", map[string]interface{}{
		"id": "in_fake_1", "object": "invoice", "customer": "cus_fake_1",
	})
	expectStatus(t, postWebhook(t, env.Handler, payload, sig), http.StatusInternalServerError)
	expectStatus(t, postWebhook(t, env.Handler, payload, ""), http.StatusInternalServerError)
}

func TestBillingOlderSyncDoesNotOverwrite(t *testing.T) {
	ctx := context.Background()
	env := testutil.BillingHandler(t, grandfatherCutoff)
	store := testutil.UserStore()

	u, _ := testutil.NewUser(t, ctx)
	subscribe(t, env, u)
	st := storedBilling(t, u)

	// A sync that started before the stored one finishes last.
	older := *st
	older.Status = "canceled"
	older.SyncedAt = st.SyncedAt.Add(-time.Second)
	if err := store.UpdateUserBilling(ctx, st.CustomerID, &older); err != nil {
		t.Fatal(err)
	}
	assertEqual(t, storedBilling(t, u).Status, "active")

	// A newer one is stored.
	newer := *st
	newer.Status = "past_due"
	newer.SyncedAt = st.SyncedAt.Add(time.Second)
	if err := store.UpdateUserBilling(ctx, st.CustomerID, &newer); err != nil {
		t.Fatal(err)
	}
	assertEqual(t, storedBilling(t, u).Status, "past_due")

	// An unknown customer is still an error.
	if err := store.UpdateUserBilling(ctx, "cus_nobody", &newer); err == nil {
		t.Error("expected an error for an unknown customer")
	}
}
