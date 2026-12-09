package db

import (
	"context"
	"time"

	"go.mongodb.org/mongo-driver/bson"
	"go.mongodb.org/mongo-driver/mongo"

	"github.com/linksort/linksort/errors"
)

// BillingEventsCollection holds the IDs of the payment provider's webhook
// events that have been processed.
const BillingEventsCollection = "billingEvents"

// BillingEventRetention is how long a processed event is remembered.
const BillingEventRetention = 30 * 24 * time.Hour

type BillingEventStore struct {
	col *mongo.Collection
}

func NewBillingEventStore(c *mongo.Client) *BillingEventStore {
	return &BillingEventStore{col: c.Database("test").Collection(BillingEventsCollection)}
}

func (s *BillingEventStore) IsEventProcessed(ctx context.Context, id string) (bool, error) {
	op := errors.Opf("BillingEventStore.IsEventProcessed(%q)", id)

	n, err := s.col.CountDocuments(ctx, bson.M{"_id": id})
	if err != nil {
		return false, errors.E(op, err)
	}

	return n > 0, nil
}

func (s *BillingEventStore) MarkEventProcessed(ctx context.Context, id, typ string) error {
	op := errors.Opf("BillingEventStore.MarkEventProcessed(%q)", id)

	_, err := s.col.InsertOne(ctx, bson.M{"_id": id, "type": typ, "processedAt": time.Now()})
	if err != nil && !mongo.IsDuplicateKeyError(err) {
		return errors.E(op, err)
	}

	return nil
}
