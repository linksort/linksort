package db

import (
	"context"
	"time"

	"go.mongodb.org/mongo-driver/bson"
	"go.mongodb.org/mongo-driver/bson/primitive"
	"go.mongodb.org/mongo-driver/mongo/options"

	"github.com/linksort/linksort/errors"
	"github.com/linksort/linksort/model"
)

// GetAIConsent reads just the current answer for work that can outlive a request.
func (s *UserStore) GetAIConsent(ctx context.Context, key primitive.ObjectID) (*model.AIConsent, error) {
	var user model.User
	err := s.col.FindOne(ctx, bson.M{"_id": key},
		options.FindOne().SetProjection(bson.M{"aiConsent": 1})).Decode(&user)
	if err != nil {
		return nil, errors.E(errors.Op("UserStore.GetAIConsent"), err)
	}

	return user.AIConsent, nil
}

func (s *UserStore) SetAIConsent(ctx context.Context, u *model.User, allowed bool) error {
	op := errors.Op("UserStore.SetAIConsent")
	now := time.Now().UTC().Truncate(time.Millisecond)
	answer := &model.AIConsent{Allowed: allowed, AnsweredAt: now}
	res, err := s.col.UpdateByID(ctx, u.Key, bson.M{"$set": bson.M{"aiConsent": answer, "updatedat": now}})
	if err != nil {
		return errors.E(op, err)
	}
	if res.MatchedCount == 0 {
		return errors.E(op, ErrNoDocuments)
	}

	u.AIConsent, u.UpdatedAt = answer, now

	return nil
}
