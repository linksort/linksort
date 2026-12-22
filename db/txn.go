package db

import (
	"context"
	"net/http"

	"github.com/linksort/linksort/errors"
	"github.com/linksort/linksort/log"
	"go.mongodb.org/mongo-driver/mongo"
	"go.mongodb.org/mongo-driver/x/mongo/driver"
)

type Transactor interface {
	DoInTransaction(context.Context, func(context.Context) error) error
}

type TxnClient struct {
	client *mongo.Client
}

func NewTxnClient(c *mongo.Client) *TxnClient {
	return &TxnClient{c}
}

// DoInTransaction runs callback in a transaction and logs how long the whole
// of it took, retries and commit included, as a step of the request.
func (t *TxnClient) DoInTransaction(
	ctx context.Context,
	callback func(context.Context) error,
) (err error) {
	op := errors.Op("TxnClient.DoInTransaction")

	done := log.Step(ctx, "database transaction")
	defer func() { done(err) }()

	sess, err := t.client.StartSession()
	if err != nil {
		return errors.E(op, err)
	}
	defer sess.EndSession(ctx)

	_, err = sess.WithTransaction(ctx,
		func(sessCtx mongo.SessionContext) (interface{}, error) {
			innerOp := errors.Op("Txn.DoInTransaction.WithTransaction")

			err := callback(sessCtx)
			if err != nil {
				// The driver only retries the callback when the error it gets
				// is itself a mongo.CommandError with the transient label, so
				// return that error unwrapped.
				var ce mongo.CommandError
				if errors.As(err, &ce) && ce.HasErrorLabel(driver.TransientTransactionError) {
					return nil, ce
				}

				return nil, errors.E(innerOp, err)
			}

			return nil, nil
		})
	if err != nil {
		var ce mongo.CommandError
		if errors.As(err, &ce) && ce.Code == 112 {
			return errors.E(
				op,
				errors.M{"message": "There was a conflicting operation. Please try again."},
				err,
				http.StatusConflict)
		}

		var e mongo.WriteException
		if errors.As(err, &e) {
			for _, we := range e.WriteErrors {
				if we.Code == 112 {
					return errors.E(
						op,
						errors.M{"message": "There was a conflicting operation. Please try again."},
						err,
						http.StatusConflict)
				}
			}
		}

		return errors.E(op, err)
	}

	return nil
}
