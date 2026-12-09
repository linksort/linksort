package testutil

import (
	"context"
	"net/http"
	"sync"
	"testing"
	"time"

	"go.mongodb.org/mongo-driver/bson"

	"github.com/linksort/linksort/analyze"
	"github.com/linksort/linksort/billing"
	"github.com/linksort/linksort/db"
	"github.com/linksort/linksort/handler"
	"github.com/linksort/linksort/model"
)

// BillingEnv is a handler with billing on, backed by the fake provider.
type BillingEnv struct {
	Handler  http.Handler
	Fake     *billing.Fake
	Analyzer *TaggingAnalyzer
}

// BillingHandler returns a handler with billing on, using a fresh fake
// provider, and an analyzer that tags every new link unless asked to skip
// classification. Users created before grandfatherBefore are grandfathered;
// pass the zero time for nobody.
func BillingHandler(t *testing.T, grandfatherBefore time.Time) *BillingEnv {
	t.Helper()

	return BillingHandlerWith(t, grandfatherBefore, nil)
}

// BillingHandlerWith is BillingHandler, with change (if not nil) applied to
// the billing config.
func BillingHandlerWith(t *testing.T, grandfatherBefore time.Time, change func(*handler.BillingConfig)) *BillingEnv {
	t.Helper()

	_ = Handler()

	fake := billing.NewFake()
	tagger := &TaggingAnalyzer{TestClient: _analyzer}
	us := _userStore.(*db.UserStore)

	h := HandlerWith(func(c *handler.Config) {
		c.Analyzer = tagger
		c.Billing = handler.BillingConfig{
			Provider:          fake,
			EventStore:        db.NewBillingEventStore(_mongo),
			UserStore:         us,
			PriceID:           billing.FakePriceID,
			WebhookSecret:     fake.WebhookSecret,
			GrandfatherBefore: grandfatherBefore,
			Prices:            &billing.PriceCache{Provider: fake, PriceID: billing.FakePriceID},
		}
		if change != nil {
			change(&c.Billing)
		}
	})

	return &BillingEnv{Handler: h, Fake: fake, Analyzer: tagger}
}

// AutoTag is the tag that TaggingAnalyzer gives every link it classifies.
const AutoTag = "/Science/Computer Science"

// TaggingAnalyzer is the test analyzer, except that Do classifies: it adds
// AutoTag unless the request says to skip classification.
type TaggingAnalyzer struct {
	*analyze.TestClient

	mu      sync.Mutex
	skipped []bool
}

func (a *TaggingAnalyzer) Do(ctx context.Context, req *analyze.Request) (*analyze.Response, error) {
	res, err := a.TestClient.Do(ctx, req)
	if err != nil {
		return nil, err
	}

	a.mu.Lock()
	a.skipped = append(a.skipped, req.SkipClassify)
	a.mu.Unlock()

	if !req.SkipClassify {
		res.Tags = []*analyze.Tag{{Name: AutoTag, Confidence: 0.9}}
	}

	return res, nil
}

// Skipped returns, for every Do call so far, whether classification was
// skipped.
func (a *TaggingAnalyzer) Skipped() []bool {
	a.mu.Lock()
	defer a.mu.Unlock()

	return append([]bool(nil), a.skipped...)
}

// NewUserCreatedAt creates a user whose account was created at the given
// time.
func NewUserCreatedAt(t *testing.T, ctx context.Context, at time.Time) (*model.User, string) {
	t.Helper()

	u, pw := NewUser(t, ctx)

	_, err := _mongo.Database("test").Collection("users").UpdateOne(ctx,
		bson.M{"_id": u.Key}, bson.M{"$set": bson.M{"createdat": at}})
	if err != nil {
		t.Fatal(err)
	}

	u.CreatedAt = at

	return u, pw
}

// RawUser returns the user's stored document.
func RawUser(t *testing.T, ctx context.Context, u *model.User) bson.M {
	t.Helper()

	var doc bson.M
	if err := _mongo.Database("test").Collection("users").FindOne(ctx, bson.M{"_id": u.Key}).Decode(&doc); err != nil {
		t.Fatal(err)
	}

	return doc
}

// SetRawUserField sets a field of the user's stored document directly.
func SetRawUserField(t *testing.T, ctx context.Context, u *model.User, field string, value interface{}) {
	t.Helper()

	_, err := _mongo.Database("test").Collection("users").UpdateOne(ctx,
		bson.M{"_id": u.Key}, bson.M{"$set": bson.M{field: value}})
	if err != nil {
		t.Fatal(err)
	}
}

// LinkStore returns the shared link store.
func LinkStore() model.LinkStore {
	_ = Handler()

	return _linkStore
}

// UserStore returns the database user store the test handlers use.
func UserStore() *db.UserStore {
	_ = Handler()

	return _userStore.(*db.UserStore)
}

// HandlerWithAnalyzer returns a billing-off handler that uses the given
// analyzer.
func HandlerWithAnalyzer(a *TaggingAnalyzer) http.Handler {
	return HandlerWith(func(c *handler.Config) { c.Analyzer = a })
}
