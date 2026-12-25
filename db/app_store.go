package db

import (
	"context"
	"net/http"
	"strings"
	"time"

	"go.mongodb.org/mongo-driver/bson"
	"go.mongodb.org/mongo-driver/bson/primitive"
	"go.mongodb.org/mongo-driver/mongo"
	"go.mongodb.org/mongo-driver/mongo/options"

	"github.com/linksort/linksort/errors"
	"github.com/linksort/linksort/model"
)

// ErrAppStoreTaken means that the App Store subscription belongs to another user.
var ErrAppStoreTaken = errors.Str("the App Store subscription belongs to another user")

// The errors in this file end up in alarms, so they leave out transaction and
// user IDs.

// GetUserByAppStoreTransaction returns the user that the subscription belongs to.
func (s *UserStore) GetUserByAppStoreTransaction(ctx context.Context, originalTransactionID string) (*model.User, error) {
	return s.findByAppStore(ctx, "originalTransactionId", originalTransactionID)
}

// GetUserByAppStoreToken returns the user with the given account token.
func (s *UserStore) GetUserByAppStoreToken(ctx context.Context, token string) (*model.User, error) {
	return s.findByAppStore(ctx, "accountToken", strings.ToLower(token))
}

func (s *UserStore) findByAppStore(ctx context.Context, field, value string) (*model.User, error) {
	op := errors.Opf("UserStore.findByAppStore(%s)", field)

	if value == "" {
		return nil, errors.E(op, ErrNoDocuments, http.StatusNotFound)
	}

	return s.findOne(ctx, op, bson.M{"appStore." + field: value})
}

// EnsureAppStoreToken gives the user the account token unless she has one, and
// returns the one she has. Tokens are lowercase UUIDs.
func (s *UserStore) EnsureAppStoreToken(ctx context.Context, key primitive.ObjectID, token string) (string, error) {
	op := errors.Op("UserStore.EnsureAppStoreToken")

	_, err := s.col.UpdateOne(ctx,
		bson.M{"_id": key, "appStore.accountToken": bson.M{"$exists": false}},
		bson.M{"$set": bson.M{"appStore.accountToken": token}})
	if err != nil {
		return "", errors.E(op, err)
	}

	u, err := s.findOne(ctx, op, bson.M{"_id": key})
	if err != nil {
		return "", err
	}

	return u.AppStore.AccountToken, nil
}

// SaveAppStore stores the state of an App Store subscription, except for the
// account token. The user must have no subscription yet, or this one, or the one
// called replaces. It returns the user as she was before, or nil if nothing was
// stored: then a sync that started later was faster, or the user changed.
func (s *UserStore) SaveAppStore(ctx context.Context, key primitive.ObjectID, replaces string, st *model.AppStoreState) (*model.User, error) {
	op := errors.Op("UserStore.SaveAppStore")

	set := bson.M{
		"appStore.originalTransactionId": st.OriginalTransactionID,
		"appStore.productId":             st.ProductID,
		"appStore.status":                st.Status,
		"appStore.autoRenew":             st.AutoRenew,
		"appStore.environment":           st.Environment,
		"appStore.syncedAt":              st.SyncedAt,
	}
	unset := bson.M{}

	for field, t := range map[string]time.Time{
		"appStore.expiresAt":      st.ExpiresAt,
		"appStore.graceExpiresAt": st.GraceExpiresAt,
		"appStore.revokedAt":      st.RevokedAt,
	} {
		if t.IsZero() {
			unset[field] = ""
		} else {
			set[field] = t
		}
	}

	if !st.FirstPurchasedAt.IsZero() {
		set["appStore.firstPurchasedAt"] = st.FirstPurchasedAt
	}

	update := bson.M{"$set": set}
	if len(unset) > 0 {
		update["$unset"] = unset
	}

	// As in UpdateUserBilling, a sync never overwrites the result of one that
	// started later.
	current := bson.M{"appStore.originalTransactionId": bson.M{"$exists": false}}
	if replaces != "" {
		current = bson.M{"appStore.originalTransactionId": replaces}
	}

	var before model.User
	err := s.col.FindOneAndUpdate(ctx, bson.M{
		"_id": key,
		"$or": bson.A{
			current,
			bson.M{
				"appStore.originalTransactionId": st.OriginalTransactionID,
				"appStore.syncedAt":              bson.M{"$lte": st.SyncedAt},
			},
		},
	}, update, options.FindOneAndUpdate().SetReturnDocument(options.Before)).Decode(&before)

	switch {
	case errors.Is(err, mongo.ErrNoDocuments):
		return nil, nil
	case mongo.IsDuplicateKeyError(err):
		// MongoDB's message quotes the transaction ID.
		return nil, errors.E(op, ErrAppStoreTaken)
	case err != nil:
		return nil, errors.E(op, err)
	}

	return &before, nil
}

// MoveAppStore is SaveAppStore for a subscription that another user has: she
// loses it, or nothing is stored. She keeps her token and the date of her first
// purchase.
func (s *UserStore) MoveAppStore(ctx context.Context, from, to primitive.ObjectID, replaces string, st *model.AppStoreState) (*model.User, error) {
	op := errors.Op("UserStore.MoveAppStore")
	errUnchanged := errors.Str("nothing was stored")

	var before *model.User
	err := NewTxnClient(s.client).DoInTransaction(ctx, func(ctx context.Context) error {
		// First, because of the unique index.
		res, err := s.col.UpdateOne(ctx, bson.M{
			"_id":                            from,
			"appStore.originalTransactionId": st.OriginalTransactionID,
			"appStore.syncedAt":              bson.M{"$lte": st.SyncedAt},
		}, bson.M{"$unset": bson.M{
			"appStore.originalTransactionId": "",
			"appStore.productId":             "",
			"appStore.status":                "",
			"appStore.expiresAt":             "",
			"appStore.graceExpiresAt":        "",
			"appStore.autoRenew":             "",
			"appStore.revokedAt":             "",
			"appStore.environment":           "",
			"appStore.syncedAt":              "",
		}})
		if err != nil {
			return err
		}
		if res.MatchedCount == 0 {
			return errUnchanged
		}
		if before, err = s.SaveAppStore(ctx, to, replaces, st); err != nil {
			return err
		}
		if before == nil {
			return errUnchanged
		}

		return nil
	})
	if errors.Is(err, errUnchanged) {
		return nil, nil
	}
	if err != nil {
		return nil, errors.E(op, err)
	}

	return before, nil
}

// ListAppStoreUsers returns the users whose App Store subscription is from one
// of the environments and hasn't ended, as far as we know.
func (s *UserStore) ListAppStoreUsers(ctx context.Context, environments []string) ([]*model.User, error) {
	op := errors.Op("UserStore.ListAppStoreUsers")

	cur, err := s.col.Find(ctx, bson.M{
		"appStore.originalTransactionId": bson.M{"$exists": true},
		"appStore.environment":           bson.M{"$in": environments},
		"appStore.status": bson.M{"$in": bson.A{
			model.AppStoreStatusActive, model.AppStoreStatusBillingRetry, model.AppStoreStatusGracePeriod,
		}},
	}, options.Find().SetProjection(bson.M{"_id": 1, "appStore": 1, "billing": 1}))
	if err != nil {
		return nil, errors.E(op, err)
	}

	var users []*model.User
	if err := cur.All(ctx, &users); err != nil {
		return nil, errors.E(op, err)
	}

	return users, nil
}
