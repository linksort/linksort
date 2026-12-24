package db

import (
	"context"
	"net/http"
	"slices"
	"time"

	"go.mongodb.org/mongo-driver/bson"
	"go.mongodb.org/mongo-driver/bson/primitive"
	"go.mongodb.org/mongo-driver/mongo"

	"github.com/linksort/linksort/errors"
	"github.com/linksort/linksort/model"
)

var ErrNoDocuments = errors.Str("no documents")

type UserStore struct {
	col    *mongo.Collection
	client *mongo.Client
}

func NewUserStore(c *mongo.Client) *UserStore {
	return &UserStore{col: c.Database("test").Collection("users"), client: c}
}

func (s *UserStore) CreateUser(ctx context.Context, usr *model.User) (*model.User, error) {
	op := errors.Op("UserStore.CreateUser()")

	res, err := s.col.InsertOne(ctx, usr)
	if err != nil {
		var e mongo.WriteException
		if errors.As(err, &e) {
			for _, we := range e.WriteErrors {
				if we.Code == 11000 {
					return nil, errors.E(
						op,
						errors.M{"email": "This email has already been registered."},
						err,
						http.StatusBadRequest)
				}
			}
		}

		return nil, errors.E(op, err)
	}

	usr.Key = res.InsertedID.(primitive.ObjectID)
	usr.ID = usr.Key.Hex()

	handleNullValues(usr)

	return usr, nil
}

func (s *UserStore) GetUserBySessionID(ctx context.Context, sessionID string) (*model.User, error) {
	op := errors.Op("UserStore.GetUserBySessionID()")

	usr := new(model.User)

	err := s.col.FindOne(ctx, bson.M{"sessionId": sessionID}).Decode(usr)
	if err != nil {
		if errors.Is(err, mongo.ErrNoDocuments) {
			return nil, errors.E(op, err, ErrNoDocuments, http.StatusNotFound)
		}

		return nil, errors.E(op, err)
	}

	usr.ID = usr.Key.Hex()

	handleNullValues(usr)

	return usr, nil
}

func (s *UserStore) GetUserByToken(ctx context.Context, token string) (*model.User, error) {
	op := errors.Op("UserStore.GetUserByToken()")

	usr := new(model.User)

	err := s.col.FindOne(ctx, bson.M{"token": token}).Decode(usr)
	if err != nil {
		if errors.Is(err, mongo.ErrNoDocuments) {
			return nil, errors.E(op, err, ErrNoDocuments, http.StatusNotFound)
		}

		return nil, errors.E(op, err)
	}

	usr.ID = usr.Key.Hex()

	handleNullValues(usr)

	return usr, nil
}

func (s *UserStore) GetUserByEmail(ctx context.Context, email string) (*model.User, error) {
	op := errors.Op("UserStore.GetUserByEmail()")

	usr := new(model.User)

	err := s.col.FindOne(ctx, bson.M{"email": email}).Decode(usr)
	if err != nil {
		if errors.Is(err, mongo.ErrNoDocuments) {
			return nil, errors.E(op, err, ErrNoDocuments, http.StatusNotFound)
		}

		return nil, errors.E(op, err)
	}

	usr.ID = usr.Key.Hex()

	handleNullValues(usr)

	return usr, nil
}

func (s *UserStore) UpdateUser(ctx context.Context, u *model.User) (*model.User, error) {
	op := errors.Opf("UserStore.UpdateUser(%q)", u.ID)

	u.UpdatedAt = time.Now()

	doc, err := userDocWithoutServerManaged(u)
	if err != nil {
		return nil, errors.E(op, err)
	}

	stored := bson.M{}
	for _, field := range serverManagedFields {
		stored[field] = "$" + field
	}

	// The document is replaced as a whole, except for the server-managed
	// fields. Keeping their stored values here, in the same atomic update,
	// means that a user read before a webhook arrived and saved after it
	// cannot roll the subscription back. $literal keeps strings that start
	// with "$" from being read as field paths.
	res, err := s.col.UpdateOne(ctx, bson.M{"_id": u.Key}, mongo.Pipeline{
		{{Key: "$replaceWith", Value: bson.M{"$mergeObjects": bson.A{
			bson.M{"$literal": doc},
			stored,
		}}}},
	})
	if err != nil {
		var e mongo.WriteException
		if errors.As(err, &e) {
			for _, we := range e.WriteErrors {
				if we.Code == 11000 {
					return nil, errors.E(
						op,
						errors.M{"email": "This email has already been registered."},
						err,
						http.StatusBadRequest)
				}
			}
		}

		return nil, errors.E(op, err)
	}

	if res.MatchedCount < 1 {
		return nil, errors.E(op, errors.Str("no document match"))
	}

	handleNullValues(u)

	return u, nil
}

func (s *UserStore) DeleteUser(ctx context.Context, u *model.User) error {
	op := errors.Opf("UserStore.DeleteUser(%q)", u.ID)

	res, err := s.col.DeleteOne(ctx, bson.M{"_id": u.Key})
	if err != nil {
		return errors.E(op, err)
	}

	if res.DeletedCount != 1 {
		return errors.E(op, errors.Str("nothing deleted"))
	}

	return nil
}

// serverManagedFields are the user document's fields that UpdateUser leaves
// as they are stored: the subscription state of each store, which has its own
// writers.
var serverManagedFields = []string{"billing", "appStore"}

// userDocWithoutServerManaged encodes the user as it is stored, minus
// serverManagedFields.
func userDocWithoutServerManaged(u *model.User) (bson.D, error) {
	raw, err := bson.Marshal(u)
	if err != nil {
		return nil, err
	}

	var doc bson.D
	if err := bson.Unmarshal(raw, &doc); err != nil {
		return nil, err
	}

	out := doc[:0]
	for _, e := range doc {
		if !slices.Contains(serverManagedFields, e.Key) {
			out = append(out, e)
		}
	}

	return out, nil
}

func (s *UserStore) GetUserByID(ctx context.Context, id string) (*model.User, error) {
	op := errors.Opf("UserStore.GetUserByID(%q)", id)

	key, err := primitive.ObjectIDFromHex(id)
	if err != nil {
		return nil, errors.E(op, err, ErrNoDocuments, http.StatusNotFound)
	}

	return s.findOne(ctx, op, bson.M{"_id": key})
}

func (s *UserStore) GetUserByBillingCustomerID(ctx context.Context, customerID string) (*model.User, error) {
	op := errors.Opf("UserStore.GetUserByBillingCustomerID(%q)", customerID)

	if customerID == "" {
		return nil, errors.E(op, ErrNoDocuments, http.StatusNotFound)
	}

	return s.findOne(ctx, op, bson.M{"billing.customerId": customerID})
}

// SetBillingCustomerID compares the previous ID so a concurrent replacement
// cannot overwrite the winner's subscription, even if both got the same ID.
func (s *UserStore) SetBillingCustomerID(
	ctx context.Context,
	key primitive.ObjectID,
	oldID, customerID string,
) (*model.User, error) {
	op := errors.Opf("UserStore.SetBillingCustomerID(%q)", customerID)

	filter := bson.M{"_id": key}
	if oldID == "" {
		filter["$or"] = bson.A{
			bson.M{"billing.customerId": bson.M{"$exists": false}},
			bson.M{"billing.customerId": ""},
		}
	} else {
		filter["billing.customerId"] = oldID
	}

	_, err := s.col.UpdateOne(ctx, filter, bson.M{"$set": bson.M{"billing": model.BillingState{CustomerID: customerID}}})
	if err != nil {
		return nil, errors.E(op, err)
	}

	return s.findOne(ctx, op, bson.M{"_id": key})
}

// UpdateUserBilling overwrites the subscription fields of the billing state
// of the user with the given customer ID.
func (s *UserStore) UpdateUserBilling(ctx context.Context, customerID string, st *model.BillingState) error {
	op := errors.Opf("UserStore.UpdateUserBilling(%q)", customerID)

	set := bson.M{
		"billing.cancelAtPeriodEnd": st.CancelAtPeriodEnd,
		"billing.syncedAt":          st.SyncedAt,
	}
	unset := bson.M{}

	for field, val := range map[string]interface{}{
		"billing.subscriptionId":   st.SubscriptionID,
		"billing.status":           st.Status,
		"billing.priceId":          st.PriceID,
		"billing.currentPeriodEnd": st.CurrentPeriodEnd,
	} {
		if v, ok := val.(string); ok && v == "" {
			unset[field] = ""
		} else if v, ok := val.(time.Time); ok && v.IsZero() {
			unset[field] = ""
		} else {
			set[field] = val
		}
	}

	update := bson.M{"$set": set}
	if len(unset) > 0 {
		update["$unset"] = unset
	}

	// Two syncs can overlap (Stripe sends several events at once). Each
	// stamps SyncedAt with the time it started reading from the provider,
	// and a sync never overwrites the result of one that started later.
	res, err := s.col.UpdateOne(ctx, bson.M{
		"billing.customerId": customerID,
		"$or": bson.A{
			bson.M{"billing.syncedAt": bson.M{"$exists": false}},
			bson.M{"billing.syncedAt": bson.M{"$lte": st.SyncedAt}},
		},
	}, update)
	if err != nil {
		return errors.E(op, err)
	}

	if res.MatchedCount < 1 {
		n, err := s.col.CountDocuments(ctx, bson.M{"billing.customerId": customerID})
		if err != nil {
			return errors.E(op, err)
		}

		if n < 1 {
			return errors.E(op, ErrNoDocuments, http.StatusNotFound)
		}

		// A newer sync already stored its result.
	}

	return nil
}

func (s *UserStore) findOne(ctx context.Context, op errors.Op, filter bson.M) (*model.User, error) {
	usr := new(model.User)

	err := s.col.FindOne(ctx, filter).Decode(usr)
	if err != nil {
		if errors.Is(err, mongo.ErrNoDocuments) {
			return nil, errors.E(op, err, ErrNoDocuments, http.StatusNotFound)
		}

		return nil, errors.E(op, err)
	}

	usr.ID = usr.Key.Hex()

	handleNullValues(usr)

	return usr, nil
}

func handleNullValues(usr *model.User) {
	if usr.FolderTree == nil {
		usr.FolderTree = &model.Folder{
			Name:     "root",
			ID:       "root",
			Children: make([]*model.Folder, 0),
		}
	}

	if usr.TagTree == nil {
		usr.TagTree = &model.TagNode{
			Name:     "root",
			Path:     "root",
			Count:    0,
			Children: make([]*model.TagNode, 0),
		}
	}

	if usr.UserTags == nil {
		usr.UserTags = model.NewUserTags()
	}
}
