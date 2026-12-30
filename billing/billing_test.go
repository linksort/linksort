package billing_test

import (
	"context"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"net/url"
	"reflect"
	"strconv"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/stripe/stripe-go/v87"
	"go.mongodb.org/mongo-driver/bson/primitive"

	"github.com/linksort/linksort/billing"
	"github.com/linksort/linksort/errors"
	"github.com/linksort/linksort/model"
)

var (
	now    = time.Date(2026, 12, 1, 12, 0, 0, 0, time.UTC)
	cutoff = time.Date(2025, 1, 1, 0, 0, 0, 0, time.UTC)
)

func on() *billing.Entitlements {
	return &billing.Entitlements{Enabled: true, GrandfatherBefore: cutoff, Now: func() time.Time { return now }}
}

func TestStatus(t *testing.T) {
	newUser := now.Add(-time.Hour)
	future := now.Add(24 * time.Hour)
	past := now.Add(-time.Minute)

	tests := []struct {
		Name       string
		E          *billing.Entitlements
		CreatedAt  time.Time
		State      *model.BillingState
		WantStatus model.BillingStatus
		WantPaid   bool
	}{
		{"billing off (nil)", nil, newUser, nil, model.BillingStatusNone, true},
		{"billing off (disabled)", &billing.Entitlements{}, newUser, nil, model.BillingStatusNone, true},
		{"old document, no billing", on(), newUser, nil, model.BillingStatusNone, false},
		{"customer without subscription", on(), newUser, &model.BillingState{CustomerID: "cus_1"}, model.BillingStatusNone, false},
		{"grandfathered", on(), cutoff.Add(-time.Second), nil, model.BillingStatusGrandfathered, true},
		{"created exactly at the cutoff", on(), cutoff, nil, model.BillingStatusNone, false},
		{"grandfathered beats canceled", on(), cutoff.Add(-time.Hour), &model.BillingState{Status: "canceled"}, model.BillingStatusGrandfathered, true},
		{"no cutoff", &billing.Entitlements{Enabled: true}, time.Date(2000, 1, 1, 0, 0, 0, 0, time.UTC), nil, model.BillingStatusNone, false},
		{"active", on(), newUser, &model.BillingState{Status: "active", CurrentPeriodEnd: future}, model.BillingStatusActive, true},
		{"trialing", on(), newUser, &model.BillingState{Status: "trialing"}, model.BillingStatusTrialing, true},
		{"active, canceling at period end", on(), newUser, &model.BillingState{Status: "active", CurrentPeriodEnd: future, CancelAtPeriodEnd: true}, model.BillingStatusActive, true},
		{"active, canceling, period over", on(), newUser, &model.BillingState{Status: "active", CurrentPeriodEnd: past, CancelAtPeriodEnd: true}, model.BillingStatusCanceled, false},
		{"active, renewing, period over (renewal webhook late)", on(), newUser, &model.BillingState{Status: "active", CurrentPeriodEnd: past}, model.BillingStatusActive, true},
		{"past_due keeps access", on(), newUser, &model.BillingState{Status: "past_due"}, model.BillingStatusPastDue, true},
		{"unpaid", on(), newUser, &model.BillingState{Status: "unpaid"}, model.BillingStatusPastDue, false},
		{"paused", on(), newUser, &model.BillingState{Status: "paused"}, model.BillingStatusPastDue, false},
		{"canceled", on(), newUser, &model.BillingState{Status: "canceled"}, model.BillingStatusCanceled, false},
		{"incomplete", on(), newUser, &model.BillingState{Status: "incomplete"}, model.BillingStatusNone, false},
		{"incomplete_expired", on(), newUser, &model.BillingState{Status: "incomplete_expired"}, model.BillingStatusNone, false},
		{"unknown status fails closed", on(), newUser, &model.BillingState{Status: "something_new"}, model.BillingStatusNone, false},
	}

	for _, tt := range tests {
		t.Run(tt.Name, func(t *testing.T) {
			u := &model.User{ID: "u1", CreatedAt: tt.CreatedAt, BillingState: tt.State}

			status, paid := tt.E.Status(u)
			if status != tt.WantStatus || paid != tt.WantPaid {
				t.Errorf("got (%s, %v), want (%s, %v)", status, paid, tt.WantStatus, tt.WantPaid)
			}

			for f := range billing.FeaturePlans {
				if got := tt.E.Has(u, f); got != tt.WantPaid {
					t.Errorf("Has(%s) = %v, want %v", f, got, tt.WantPaid)
				}
			}
		})
	}
}

func TestTrial(t *testing.T) {
	from := now.Add(-30 * 24 * time.Hour)
	fresh := now.Add(-time.Hour)
	future := now.Add(24 * time.Hour)
	last := now.Add(-billing.TrialLength)

	tests := []struct {
		Name       string
		CreatedAt  time.Time
		State      *model.BillingState
		AppStore   *model.AppStoreState
		WantStatus model.BillingStatus
		WantPaid   bool
		WantTrial  bool
	}{
		{"new account", fresh, nil, nil, model.BillingStatusNone, true, true},
		{"last moment", last.Add(time.Millisecond), nil, nil, model.BillingStatusNone, true, true},
		{"over", last, nil, nil, model.BillingStatusNone, false, false},
		{"abandoned checkout", fresh, &model.BillingState{CustomerID: "cus_1"}, nil, model.BillingStatusNone, true, true},
		{"subscribed on Stripe", fresh, &model.BillingState{Status: "active", CurrentPeriodEnd: future}, nil, model.BillingStatusActive, true, false},
		{"subscribed in the App Store", fresh, nil, &model.AppStoreState{Status: 1, ExpiresAt: future}, model.BillingStatusNone, true, false},
		{"refunded during the trial", fresh, &model.BillingState{Status: "canceled"}, nil, model.BillingStatusCanceled, true, true},
		{"grandfathered", cutoff.Add(-time.Hour), nil, nil, model.BillingStatusGrandfathered, true, false},
	}

	for _, tt := range tests {
		t.Run(tt.Name, func(t *testing.T) {
			e := on()
			e.TrialFrom = from
			u := &model.User{CreatedAt: tt.CreatedAt, BillingState: tt.State, AppStore: tt.AppStore}

			status, paid := e.Status(u)
			if status != tt.WantStatus || paid != tt.WantPaid {
				t.Errorf("got (%s, %v), want (%s, %v)", status, paid, tt.WantStatus, tt.WantPaid)
			}

			e.Decorate(u)
			if got := u.Billing.TrialEndsAt; (got != nil) != tt.WantTrial {
				t.Errorf("TrialEndsAt = %v, want one: %v", got, tt.WantTrial)
			} else if got != nil && !got.Equal(tt.CreatedAt.Add(billing.TrialLength)) {
				t.Errorf("TrialEndsAt = %v", got)
			}
		})
	}

	t.Run("only accounts created from TrialFrom on", func(t *testing.T) {
		e := on()
		e.TrialFrom = fresh

		if _, paid := e.Status(&model.User{CreatedAt: fresh}); !paid {
			t.Error("created exactly at TrialFrom: want a trial")
		}

		if _, paid := e.Status(&model.User{CreatedAt: fresh.Add(-time.Second)}); paid {
			t.Error("created before TrialFrom: want no trial")
		}

		if _, paid := e.Status(&model.User{}); paid {
			t.Error("unknown age: want no trial")
		}
	})

	t.Run("no trials", func(t *testing.T) {
		u := &model.User{CreatedAt: fresh}
		on().Decorate(u)

		b, _ := json.Marshal(u)
		if u.Plan != model.PlanFree || strings.Contains(string(b), "trialEndsAt") {
			t.Errorf("got %s", b)
		}
	})
}

func TestAppStoreStatus(t *testing.T) {
	future := now.Add(24 * time.Hour)
	past := now.Add(-time.Minute)

	for _, tt := range []struct {
		Name  string
		State *model.AppStoreState
		Want  bool
	}{
		{"none", nil, false},
		{"account token only", &model.AppStoreState{AccountToken: "t"}, false},
		{"active", &model.AppStoreState{Status: model.AppStoreStatusActive, AutoRenew: true, ExpiresAt: future}, true},
		{"active, renewal news late", &model.AppStoreState{Status: model.AppStoreStatusActive, AutoRenew: true, ExpiresAt: past}, true},
		{"active, won't renew", &model.AppStoreState{Status: model.AppStoreStatusActive, ExpiresAt: future}, true},
		{"active, won't renew, ends now", &model.AppStoreState{Status: model.AppStoreStatusActive, ExpiresAt: now}, false},
		{"grace period", &model.AppStoreState{Status: model.AppStoreStatusGracePeriod, AutoRenew: true, ExpiresAt: past, GraceExpiresAt: future}, true},
		{"grace period over", &model.AppStoreState{Status: model.AppStoreStatusGracePeriod, AutoRenew: true, ExpiresAt: past, GraceExpiresAt: now}, false},
		{"billing retry", &model.AppStoreState{Status: model.AppStoreStatusBillingRetry, AutoRenew: true, ExpiresAt: past}, false},
		{"expired", &model.AppStoreState{Status: model.AppStoreStatusExpired, ExpiresAt: past}, false},
		{"revoked before its end", &model.AppStoreState{Status: model.AppStoreStatusRevoked, AutoRenew: true, ExpiresAt: future, RevokedAt: past}, false},
		{"unknown status fails closed", &model.AppStoreState{Status: 99, AutoRenew: true, ExpiresAt: future}, false},
	} {
		t.Run(tt.Name, func(t *testing.T) {
			u := &model.User{ID: "u1", CreatedAt: now, AppStore: tt.State}
			if status, paid := on().Status(u); status != model.BillingStatusNone || paid != tt.Want {
				t.Errorf("got (%s, %v), want (none, %v)", status, paid, tt.Want)
			}
		})
	}
}

// Any one source is enough, and the App Store never changes the status that
// describes grandfathering and Stripe.
func TestStatusCombinesSources(t *testing.T) {
	appStore := map[bool]*model.AppStoreState{
		false: {Status: model.AppStoreStatusExpired},
		true:  {Status: model.AppStoreStatusActive, AutoRenew: true},
	}
	stripe := []struct {
		State      *model.BillingState
		WantStatus model.BillingStatus
		Paid       bool
	}{
		{nil, model.BillingStatusNone, false},
		{&model.BillingState{CustomerID: "cus_1", Status: "active"}, model.BillingStatusActive, true},
		{&model.BillingState{CustomerID: "cus_1", Status: "past_due"}, model.BillingStatusPastDue, true},
		{&model.BillingState{CustomerID: "cus_1", Status: "unpaid"}, model.BillingStatusPastDue, false},
		{&model.BillingState{CustomerID: "cus_1", Status: "canceled"}, model.BillingStatusCanceled, false},
	}

	for _, grandfathered := range []bool{false, true} {
		for _, s := range stripe {
			for apple, state := range appStore {
				u := &model.User{CreatedAt: now, BillingState: s.State, AppStore: state}
				wantStatus := s.WantStatus
				if grandfathered {
					u.CreatedAt = cutoff.Add(-time.Hour)
					wantStatus = model.BillingStatusGrandfathered
				}
				wantPaid := grandfathered || s.Paid || apple

				status, paid := on().Status(u)
				if status != wantStatus || paid != wantPaid {
					t.Errorf("grandfathered %v, stripe %+v, apple %v: got (%s, %v), want (%s, %v)",
						grandfathered, s.State, apple, status, paid, wantStatus, wantPaid)
				}

				// The portal is Stripe's, whatever Apple says.
				without := *u
				without.AppStore = nil
				if on().CanManage(u) != on().CanManage(&without) {
					t.Errorf("stripe %+v, apple %v: the App Store changed CanManage", s.State, apple)
				}
			}
		}
	}
}

func TestDecorateAppStore(t *testing.T) {
	stored := func(env string) *model.User {
		return &model.User{CreatedAt: now, AppStore: &model.AppStoreState{
			OriginalTransactionID: "1", Status: model.AppStoreStatusActive, AutoRenew: true, Environment: env,
		}}
	}
	decorated := func(u *model.User, change func(*billing.Entitlements)) *model.BillingView {
		e := on()
		change(e)
		e.Decorate(u)

		return u.Billing
	}
	configured := func(e *billing.Entitlements) { e.AppStore = true }
	refusing := func(e *billing.Entitlements) { e.AppStore, e.RefuseSandbox = true, true }

	if v := decorated(stored(model.AppStoreProduction), func(*billing.Entitlements) {}); v.AppStore != nil || v.Sources != nil {
		t.Errorf("clients must see nothing unless configured, got %+v", v)
	}
	if v := decorated(&model.User{CreatedAt: now, AppStore: &model.AppStoreState{AccountToken: "t"}}, configured); v.AppStore != nil || v.Sources != nil {
		t.Errorf("a token isn't a purchase, got %+v", v)
	}

	for _, c := range []struct {
		Env       string
		Configure func(*billing.Entitlements)
		Shown     bool
	}{
		{model.AppStoreProduction, configured, true},
		{model.AppStoreProduction, refusing, true},
		{model.AppStoreSandbox, configured, true},
		{model.AppStoreSandbox, refusing, false},
	} {
		v := decorated(stored(c.Env), c.Configure)
		if (v.AppStore != nil) != c.Shown || (len(v.Sources) == 1) != c.Shown {
			t.Errorf("%s: want shown %t, got %+v", c.Env, c.Shown, v)
		}
		if v.AppStore != nil && v.AppStore.Sandbox != (c.Env == model.AppStoreSandbox) {
			t.Errorf("%s: wrong sandbox mark", c.Env)
		}
	}

	old := stored(model.AppStoreProduction)
	old.CreatedAt = cutoff.Add(-time.Hour)
	old.BillingState = &model.BillingState{CustomerID: "cus_1", Status: "active"}
	want := []model.PlanSource{model.PlanSourceGrandfathered, model.PlanSourceStripe, model.PlanSourceAppStore}
	if v := decorated(old, configured); !reflect.DeepEqual(v.Sources, want) {
		t.Errorf("got %v, want %v", v.Sources, want)
	}
}

func TestComputedFieldsAreIgnored(t *testing.T) {
	// Has recomputes from the stored state; the computed (JSON) fields
	// carry no authority even if something set them.
	u := &model.User{
		CreatedAt: now,
		Plan:      model.PlanPlus,
		Features:  map[model.Feature]bool{model.FeatureAssistant: true},
		Billing:   &model.BillingView{Enabled: false, Status: model.BillingStatusActive},
	}

	if on().Has(u, model.FeatureAssistant) {
		t.Error("computed fields must not grant features")
	}
}

func TestRequire(t *testing.T) {
	u := &model.User{ID: "u1", CreatedAt: now}

	err := on().Require(u, model.FeatureSummaries)

	var e *errors.Error
	if !errors.As(err, &e) {
		t.Fatalf("want *errors.Error, got %v", err)
	}

	if e.Status() != http.StatusPaymentRequired {
		t.Errorf("status %d", e.Status())
	}

	b, _ := json.Marshal(e.Message())
	if want := `{"code":"upgrade_required","feature":"summaries","message":"Upgrade to Linksort Plus to use AI summaries."}`; string(b) != want {
		t.Errorf("got %s, want %s", b, want)
	}

	if err := (*billing.Entitlements)(nil).Require(u, model.FeatureSummaries); err != nil {
		t.Errorf("billing off must allow: %v", err)
	}
}

func TestDecorate(t *testing.T) {
	end := now.Add(48 * time.Hour)
	e := on()
	e.Prices = staticPrice{&model.Price{UnitAmount: 500, Currency: "usd", Interval: "month", IntervalCount: 1}}

	u := &model.User{CreatedAt: now, BillingState: &model.BillingState{
		CustomerID: "cus_1", Status: "active", CurrentPeriodEnd: end, CancelAtPeriodEnd: true,
	}}
	e.Decorate(u)

	b, _ := json.Marshal(u)
	var got map[string]interface{}
	_ = json.Unmarshal(b, &got)

	if got["plan"] != "plus" {
		t.Errorf("plan %v", got["plan"])
	}

	if strings.Contains(string(b), "cus_1") {
		t.Error("customer ID leaked into JSON")
	}

	bv := got["billing"].(map[string]interface{})
	if bv["currentPeriodEnd"] != end.Format(time.RFC3339) || bv["cancelAtPeriodEnd"] != true || bv["status"] != "active" {
		t.Errorf("billing %v", bv)
	}
}

type staticPrice struct{ p *model.Price }

func (s staticPrice) Price() *model.Price { return s.p }

func TestCurrent(t *testing.T) {
	old := now.Add(-48 * time.Hour)

	if billing.Current(nil) != nil {
		t.Error("no subscriptions")
	}

	got := billing.Current([]*billing.Subscription{
		{ID: "canceled", Status: "canceled", Created: now},
		{ID: "active-old", Status: "active", Created: old},
		{ID: "incomplete", Status: "incomplete", Created: now},
	})
	if got.ID != "active-old" {
		t.Errorf("got %s", got.ID)
	}

	got = billing.Current([]*billing.Subscription{
		{ID: "canceled-old", Status: "canceled", Created: old},
		{ID: "canceled-new", Status: "canceled", Created: now},
	})
	if got.ID != "canceled-new" {
		t.Errorf("got %s", got.ID)
	}
}

func TestPriceCache(t *testing.T) {
	f := billing.NewFake()
	c := &billing.PriceCache{Provider: f, PriceID: billing.FakePriceID}

	if p := c.Price(); p == nil || p.UnitAmount != 500 {
		t.Fatalf("price %v", p)
	}

	// Once fetched, the price is served from the cache even when the
	// provider is down.
	f.FailWith(errors.Str("down"))
	if p := c.Price(); p == nil || p.UnitAmount != 500 {
		t.Fatalf("cached price %v", p)
	}

	broken := &billing.PriceCache{Provider: f, PriceID: billing.FakePriceID}
	if p := broken.Price(); p != nil {
		t.Errorf("want nil price while the provider is down, got %v", p)
	}
}

// stripeStub records the requests the SDK makes and answers them with
// canned objects in the shapes documented at https://docs.stripe.com/api.
type stripeStub struct {
	mu       sync.Mutex
	requests []stubRequest
}

type stubRequest struct {
	Method, Path string
	Header       http.Header
	Form         url.Values
}

func (s *stripeStub) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	body, _ := io.ReadAll(r.Body)
	form, _ := url.ParseQuery(string(body))
	if r.Method == http.MethodGet {
		form = r.URL.Query()
	}

	s.mu.Lock()
	s.requests = append(s.requests, stubRequest{r.Method, r.URL.Path, r.Header.Clone(), form})
	s.mu.Unlock()

	w.Header().Set("Content-Type", "application/json")

	switch {
	case form.Get("customer") == "cus_unknown":
		w.WriteHeader(http.StatusBadRequest)
		io.WriteString(w, `{"error":{"type":"invalid_request_error","code":"resource_missing","param":"customer"}}`)
	case form.Get("customer") == "cus_deleted" || form.Get("customer") == "cus_invalid":
		w.WriteHeader(http.StatusBadRequest)
		io.WriteString(w, `{"error":{"type":"invalid_request_error","param":"customer"}}`)
	case r.URL.Path == "/v1/customers/cus_deleted":
		io.WriteString(w, `{"id":"cus_deleted","object":"customer","deleted":true}`)
	case r.URL.Path == "/v1/customers/cus_invalid":
		io.WriteString(w, `{"id":"cus_invalid","object":"customer"}`)
	case form.Get("line_items[0][price]") == "price_missing":
		w.WriteHeader(http.StatusBadRequest)
		io.WriteString(w, `{"error":{"type":"invalid_request_error","code":"resource_missing","param":"line_items[0][price]"}}`)
	case r.Method == http.MethodPost && r.URL.Path == "/v1/customers":
		io.WriteString(w, `{"id":"cus_123","object":"customer"}`)
	case r.Method == http.MethodPost && r.URL.Path == "/v1/checkout/sessions":
		io.WriteString(w, `{"id":"cs_123","object":"checkout.session","url":"https://checkout.stripe.com/c/pay/cs_123"}`)
	case r.Method == http.MethodGet && r.URL.Path == "/v1/checkout/sessions":
		io.WriteString(w, `{"object":"list","url":"/v1/checkout/sessions","has_more":false,"data":[
			{"id":"cs_1","object":"checkout.session"},{"id":"cs_2","object":"checkout.session"}]}`)
	case r.Method == http.MethodPost && strings.HasSuffix(r.URL.Path, "/expire"):
		io.WriteString(w, `{"id":"cs_1","object":"checkout.session","status":"expired"}`)
	case r.Method == http.MethodPost && r.URL.Path == "/v1/billing_portal/sessions":
		io.WriteString(w, `{"id":"bps_123","object":"billing_portal.session","url":"https://billing.stripe.com/p/session/123"}`)
	case r.Method == http.MethodGet && r.URL.Path == "/v1/subscriptions":
		io.WriteString(w, `{"object":"list","url":"/v1/subscriptions","has_more":false,"data":[
			{"id":"sub_1","object":"subscription","customer":"cus_123","status":"active","created":1764000000,
			 "cancel_at_period_end":false,"cancel_at":1766000000,
			 "items":{"object":"list","data":[{"id":"si_1","object":"subscription_item","current_period_end":1767000000,
			   "price":{"id":"price_plus","object":"price"}}]}}]}`)
	case r.Method == http.MethodGet && r.URL.Path == "/v1/prices/price_plus":
		io.WriteString(w, `{"id":"price_plus","object":"price","unit_amount":500,"currency":"usd",
			"recurring":{"interval":"month","interval_count":1}}`)
	case r.Method == http.MethodDelete && r.URL.Path == "/v1/customers/cus_gone":
		w.WriteHeader(http.StatusNotFound)
		io.WriteString(w, `{"error":{"type":"invalid_request_error","code":"resource_missing","message":"No such customer: 'cus_gone'"}}`)
	case r.Method == http.MethodDelete && r.URL.Path == "/v1/customers/cus_123":
		io.WriteString(w, `{"id":"cus_123","object":"customer","deleted":true}`)
	default:
		w.WriteHeader(http.StatusNotFound)
		io.WriteString(w, `{"error":{"type":"invalid_request_error","message":"unexpected request"}}`)
	}
}

func (s *stripeStub) last() stubRequest {
	s.mu.Lock()
	defer s.mu.Unlock()

	return s.requests[len(s.requests)-1]
}

func TestStripe(t *testing.T) {
	stub := &stripeStub{}
	srv := httptest.NewServer(stub)
	defer srv.Close()

	backend := stripe.GetBackendWithConfig(stripe.APIBackend, &stripe.BackendConfig{
		URL:               stripe.String(srv.URL),
		MaxNetworkRetries: stripe.Int64(0),
	})
	backends := &stripe.Backends{API: backend, Connect: backend, Uploads: backend}
	s := billing.NewStripeWithBackends("sk_test_dummy", false, backends)
	ctx := context.Background()

	t.Run("create customer", func(t *testing.T) {
		id, err := s.CreateCustomer(ctx, &billing.CustomerParams{UserID: "u1", Email: "a@example.com", Name: "A B"})
		if err != nil || id != "cus_123" {
			t.Fatalf("%q %v", id, err)
		}

		r := stub.last()
		if r.Header.Get("Idempotency-Key") != "linksort-customer-u1" {
			t.Errorf("idempotency key %q", r.Header.Get("Idempotency-Key"))
		}
		if r.Header.Get("Stripe-Version") != stripe.APIVersion {
			t.Errorf("version %q", r.Header.Get("Stripe-Version"))
		}
		if r.Form.Get("email") != "a@example.com" || r.Form.Get("metadata[linksortUserId]") != "u1" {
			t.Errorf("form %v", r.Form)
		}
	})

	t.Run("replacement customer", func(t *testing.T) {
		if _, err := s.CreateCustomer(ctx, &billing.CustomerParams{UserID: "u1", Replaces: "cus_deleted"}); err != nil {
			t.Fatal(err)
		}
		if key := stub.last().Header.Get("Idempotency-Key"); key != "linksort-customer-u1-replace-cus_deleted" {
			t.Errorf("replacement key %q", key)
		}
	})

	t.Run("missing customer errors", func(t *testing.T) {
		for _, id := range []string{"cus_unknown", "cus_deleted"} {
			_, checkout := s.CreateCheckoutSession(ctx, &billing.CheckoutParams{CustomerID: id})
			_, portal := s.CreatePortalSession(ctx, id, "/account")
			_, list := s.ListSubscriptions(ctx, id)
			for _, err := range []error{checkout, portal, list} {
				if !errors.Is(err, billing.ErrCustomerMissing) {
					t.Errorf("%s: expected missing customer, got %v", id, err)
				}
			}
		}

		_, price := s.CreateCheckoutSession(ctx, &billing.CheckoutParams{CustomerID: "cus_123", PriceID: "price_missing"})
		_, live := s.CreatePortalSession(ctx, "cus_invalid", "/account")
		for _, err := range []error{price, live} {
			var se *stripe.Error
			if !errors.As(err, &se) {
				t.Errorf("expected original Stripe error, got %v", err)
			}
		}
	})

	t.Run("checkout session", func(t *testing.T) {
		u, err := s.CreateCheckoutSession(ctx, &billing.CheckoutParams{
			CustomerID: "cus_123", PriceID: "price_plus", UserID: "u1",
			SuccessURL: "https://linksort.com/account?billing=success",
			CancelURL:  "https://linksort.com/account?billing=canceled",
		})
		if err != nil || u != "https://checkout.stripe.com/c/pay/cs_123" {
			t.Fatalf("%q %v", u, err)
		}

		f := stub.last().Form
		for k, want := range map[string]string{
			"mode":                    "subscription",
			"customer":                "cus_123",
			"client_reference_id":     "u1",
			"line_items[0][price]":    "price_plus",
			"line_items[0][quantity]": "1",
			"success_url":             "https://linksort.com/account?billing=success",
			"cancel_url":              "https://linksort.com/account?billing=canceled",
			"subscription_data[metadata][linksortUserId]": "u1",
		} {
			if f.Get(k) != want {
				t.Errorf("%s = %q, want %q", k, f.Get(k), want)
			}
		}
	})

	t.Run("managed payments is always explicit", func(t *testing.T) {
		for _, on := range []bool{true, false} {
			s := billing.NewStripeWithBackends("sk_test_dummy", on, backends)
			if _, err := s.CreateCheckoutSession(ctx, &billing.CheckoutParams{CustomerID: "cus_123", PriceID: "price_plus"}); err != nil {
				t.Fatal(err)
			}

			want := strconv.FormatBool(on)
			if got := stub.last().Form.Get("managed_payments[enabled]"); got != want {
				t.Errorf("managed_payments[enabled] = %q, want %q", got, want)
			}
		}
	})

	t.Run("expire checkouts", func(t *testing.T) {
		stub.mu.Lock()
		stub.requests = nil
		stub.mu.Unlock()
		if err := s.ExpireCheckouts(ctx, "cus_123"); err != nil {
			t.Fatal(err)
		}
		var got []string
		for _, r := range stub.requests {
			got = append(got, r.Method+" "+r.Path)
		}
		want := []string{"GET /v1/checkout/sessions", "POST /v1/checkout/sessions/cs_1/expire", "POST /v1/checkout/sessions/cs_2/expire"}
		if !reflect.DeepEqual(got, want) {
			t.Errorf("got %q, want %q", got, want)
		}
		if form := stub.requests[0].Form; form.Get("customer") != "cus_123" || form.Get("status") != "open" {
			t.Errorf("must list the customer's open sessions only, got %v", form)
		}

		if err := s.ExpireCheckouts(ctx, "cus_unknown"); err != nil {
			t.Errorf("a customer that is gone has no open checkouts, got %v", err)
		}
	})

	t.Run("portal session", func(t *testing.T) {
		u, err := s.CreatePortalSession(ctx, "cus_123", "https://linksort.com/account")
		if err != nil || u != "https://billing.stripe.com/p/session/123" {
			t.Fatalf("%q %v", u, err)
		}

		if f := stub.last().Form; f.Get("customer") != "cus_123" || f.Get("return_url") != "https://linksort.com/account" {
			t.Errorf("form %v", f)
		}
	})

	t.Run("list subscriptions", func(t *testing.T) {
		subs, err := s.ListSubscriptions(ctx, "cus_123")
		if err != nil || len(subs) != 1 {
			t.Fatalf("%v %v", subs, err)
		}

		if q := stub.last().Form; q.Get("customer") != "cus_123" || q.Get("status") != "all" {
			t.Errorf("query %v", q)
		}

		got := subs[0]
		// cancel_at (1766000000) is before the item's period end, so it
		// is the end of access, and the subscription counts as canceling.
		if got.ID != "sub_1" || got.CustomerID != "cus_123" || got.Status != "active" || got.PriceID != "price_plus" ||
			!got.CancelAtPeriodEnd || !got.CurrentPeriodEnd.Equal(time.Unix(1766000000, 0)) {
			t.Errorf("got %+v", got)
		}
	})

	t.Run("price", func(t *testing.T) {
		p, err := s.GetPrice(ctx, "price_plus")
		if err != nil || *p != (model.Price{UnitAmount: 500, Currency: "usd", Interval: "month", IntervalCount: 1}) {
			t.Fatalf("%+v %v", p, err)
		}
	})

	t.Run("delete customer", func(t *testing.T) {
		if err := s.DeleteCustomer(ctx, "cus_123"); err != nil {
			t.Error(err)
		}

		if r := stub.last(); r.Method != http.MethodDelete || r.Path != "/v1/customers/cus_123" {
			t.Errorf("request %s %s", r.Method, r.Path)
		}

		// Already deleted is fine.
		if err := s.DeleteCustomer(ctx, "cus_gone"); err != nil {
			t.Errorf("missing customer: %v", err)
		}
	})
}

func TestStatusWithoutCreatedAt(t *testing.T) {
	// Documents without createdAt fall back to the time in their ObjectID.
	old := &model.User{Key: primitive.NewObjectIDFromTimestamp(cutoff.Add(-time.Hour))}
	if status, _ := on().Status(old); status != model.BillingStatusGrandfathered {
		t.Errorf("old account without createdAt: expected grandfathered, got %q", status)
	}

	recent := &model.User{Key: primitive.NewObjectIDFromTimestamp(cutoff.Add(time.Hour))}
	if status, _ := on().Status(recent); status != model.BillingStatusNone {
		t.Errorf("recent account without createdAt: expected none, got %q", status)
	}

	if status, _ := on().Status(&model.User{}); status != model.BillingStatusNone {
		t.Errorf("user without createdAt or key: expected none, got %q", status)
	}
}

func TestFakeCheckoutIdempotency(t *testing.T) {
	ctx := context.Background()
	f := billing.NewFake()

	cus, err := f.CreateCustomer(ctx, &billing.CustomerParams{UserID: "u1"})
	if err != nil {
		t.Fatal(err)
	}

	p := &billing.CheckoutParams{CustomerID: cus, PriceID: billing.FakePriceID, UserID: "u1", IdempotencyKey: "k1"}
	a, _ := f.CreateCheckoutSession(ctx, p)
	b, _ := f.CreateCheckoutSession(ctx, p)
	if a != b {
		t.Errorf("same idempotency key: expected the same session, got %q and %q", a, b)
	}

	p.IdempotencyKey = "k2"
	if c, _ := f.CreateCheckoutSession(ctx, p); c == a {
		t.Error("different idempotency key: expected a new session")
	}
}
