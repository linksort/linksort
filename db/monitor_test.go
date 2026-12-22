package db

import (
	"context"
	"os"
	"strings"
	"testing"
	"time"

	"go.mongodb.org/mongo-driver/bson"
	"go.mongodb.org/mongo-driver/event"
	"go.mongodb.org/mongo-driver/mongo"
	"go.mongodb.org/mongo-driver/mongo/options"

	"github.com/linksort/linksort/errors"
	"github.com/linksort/linksort/log/logtest"
)

func TestSlowCommandMonitor(t *testing.T) {
	tests := []struct {
		Name            string
		GivenThreshold  time.Duration
		GivenTook       time.Duration
		GivenFailure    string
		GivenReply      bson.D
		GivenExpired    bool
		ExpectStep      string
		ExpectOutcome   string
		ExpectNoLogging bool
	}{
		{
			Name:           "slow",
			GivenThreshold: 100 * time.Millisecond,
			GivenTook:      250 * time.Millisecond,
			ExpectStep:     "database find links",
			ExpectOutcome:  "ok",
		},
		{
			Name:            "fast",
			GivenThreshold:  100 * time.Millisecond,
			GivenTook:       99 * time.Millisecond,
			ExpectNoLogging: true,
		},
		{
			Name:           "slow and failed",
			GivenThreshold: 100 * time.Millisecond,
			GivenTook:      250 * time.Millisecond,
			GivenFailure:   "duplicate key: { email: \"someone@example.com\" }",
			ExpectStep:     "database find links",
			ExpectOutcome:  "error",
		},
		{
			Name:           "ran out of time",
			GivenThreshold: 100 * time.Millisecond,
			GivenTook:      5 * time.Second,
			GivenFailure:   "context deadline exceeded",
			GivenExpired:   true,
			ExpectStep:     "database find links",
			ExpectOutcome:  "timeout",
		},
		{
			// The driver reports a write that the server refused as
			// succeeded; the refusal is in the reply.
			Name:           "slow and a document was refused",
			GivenThreshold: 100 * time.Millisecond,
			GivenTook:      100 * time.Millisecond,
			GivenReply: bson.D{
				{Key: "n", Value: 0},
				{Key: "writeErrors", Value: bson.A{bson.D{
					{Key: "index", Value: 0},
					{Key: "code", Value: 11000},
					{Key: "errmsg", Value: "duplicate key: { email: \"someone@example.com\" }"},
				}}},
				{Key: "ok", Value: 1},
			},
			ExpectStep:    "database find links",
			ExpectOutcome: "error",
		},
		{
			Name:           "slow and the write was not acknowledged as asked",
			GivenThreshold: 100 * time.Millisecond,
			GivenTook:      250 * time.Millisecond,
			GivenReply: bson.D{
				{Key: "n", Value: 1},
				{Key: "writeConcernError", Value: bson.D{
					{Key: "code", Value: 64},
					{Key: "errmsg", Value: "waiting for replication timed out for someone@example.com"},
				}},
				{Key: "ok", Value: 1},
			},
			ExpectStep:    "database find links",
			ExpectOutcome: "error",
		},
		{
			Name:           "slow and no document was refused",
			GivenThreshold: 100 * time.Millisecond,
			GivenTook:      250 * time.Millisecond,
			GivenReply: bson.D{
				{Key: "n", Value: 1},
				{Key: "writeErrors", Value: bson.A{}},
				{Key: "ok", Value: 1},
			},
			ExpectStep:    "database find links",
			ExpectOutcome: "ok",
		},
		{
			Name:            "fast and a document was refused",
			GivenThreshold:  100 * time.Millisecond,
			GivenTook:       99 * time.Millisecond,
			GivenReply:      bson.D{{Key: "writeErrors", Value: bson.A{bson.D{{Key: "code", Value: 11000}}}}},
			ExpectNoLogging: true,
		},
		{
			Name:            "fast and failed",
			GivenThreshold:  100 * time.Millisecond,
			GivenTook:       time.Millisecond,
			GivenFailure:    "no such thing",
			ExpectNoLogging: true,
		},
	}

	command, err := bson.Marshal(bson.D{
		{Key: "find", Value: "links"},
		{Key: "filter", Value: bson.D{{Key: "userId", Value: "user-s3cret"}}},
	})
	if err != nil {
		t.Fatal(err)
	}

	for _, tc := range tests {
		t.Run(tc.Name, func(t *testing.T) {
			rec := new(logtest.Recorder)
			ctx := rec.Context("req-1")

			if tc.GivenExpired {
				var cancel context.CancelFunc

				ctx, cancel = context.WithDeadline(ctx, time.Now().Add(-time.Second))
				defer cancel()
			}

			m := slowCommandMonitor(tc.GivenThreshold)
			m.Started(ctx, &event.CommandStartedEvent{Command: command, CommandName: "find", RequestID: 7})

			finished := event.CommandFinishedEvent{
				DurationNanos: tc.GivenTook.Nanoseconds(),
				CommandName:   "find",
				RequestID:     7,
			}
			if tc.GivenFailure == "" {
				if tc.GivenReply == nil {
					tc.GivenReply = bson.D{{Key: "ok", Value: 1}}
				}

				reply, err := bson.Marshal(tc.GivenReply)
				if err != nil {
					t.Fatal(err)
				}

				m.Succeeded(ctx, &event.CommandSucceededEvent{CommandFinishedEvent: finished, Reply: reply})
			} else {
				m.Failed(ctx, &event.CommandFailedEvent{CommandFinishedEvent: finished, Failure: tc.GivenFailure})
			}

			if tc.ExpectNoLogging {
				if rec.String() != "" {
					t.Fatalf("logged: %s", rec)
				}

				return
			}

			l := rec.Step(t, tc.ExpectStep)
			if l.Str("Outcome") != tc.ExpectOutcome || l.Str("RequestID") != "req-1" {
				t.Errorf("line = %v, want outcome %s for request req-1", l, tc.ExpectOutcome)
			}
			if got, _ := l["StepDuration"].(float64); got != float64(tc.GivenTook.Milliseconds()) {
				t.Errorf("StepDuration = %v, want %d", l["StepDuration"], tc.GivenTook.Milliseconds())
			}

			// Neither the command's contents nor the failure's text.
			for _, s := range []string{"user-s3cret", "example.com"} {
				if strings.Contains(rec.String(), s) {
					t.Errorf("line contains %q: %s", s, rec)
				}
			}
		})
	}
}

// TestSlowCommandMonitorWithMongo checks against a real database that the
// driver hands the monitor the caller's context, inside a transaction too,
// so that slow commands are logged with the request's ID.
func TestSlowCommandMonitorWithMongo(t *testing.T) {
	// Its own database: other packages' tests drop "test" as they start.
	const monitorTestDatabase = "test_slow_command_monitor"

	uri := os.Getenv("DB_CONNECTION")
	if uri == "" {
		uri = "mongodb://localhost:27017"
	}

	connect := func(t *testing.T, threshold time.Duration) *mongo.Client {
		t.Helper()

		ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
		defer cancel()

		client, err := mongo.Connect(ctx, options.Client().ApplyURI(uri).SetMonitor(slowCommandMonitor(threshold)))
		if err != nil {
			t.Fatal(err)
		}

		t.Cleanup(func() { _ = client.Disconnect(context.Background()) })

		return client
	}

	t.Run("every command counts as slow", func(t *testing.T) {
		client := connect(t, 0)
		coll := client.Database(monitorTestDatabase).Collection("commands")
		rec := new(logtest.Recorder)
		ctx := rec.Context("req-2")

		t.Cleanup(func() { _ = client.Database(monitorTestDatabase).Drop(context.Background()) })

		if _, err := coll.InsertOne(ctx, bson.M{"note": "note-s3cret"}); err != nil {
			t.Fatal(err)
		}

		err := NewTxnClient(client).DoInTransaction(ctx, func(sessCtx context.Context) error {
			return coll.FindOne(sessCtx, bson.M{"note": "note-s3cret"}).Err()
		})
		if err != nil {
			t.Fatal(err)
		}

		for _, name := range []string{
			"database insert commands",
			"database find commands",
			"database commitTransaction",
			"database transaction",
		} {
			if l := rec.Step(t, name); l.Str("RequestID") != "req-2" || l.Str("Outcome") != "ok" {
				t.Errorf("line = %v, want outcome ok for request req-2", l)
			}
		}

		if strings.Contains(rec.String(), "note-s3cret") {
			t.Errorf("a line has the command's contents: %s", rec)
		}
	})

	t.Run("a write that the server refuses", func(t *testing.T) {
		client := connect(t, 0)
		coll := client.Database(monitorTestDatabase).Collection("refused")
		rec := new(logtest.Recorder)

		t.Cleanup(func() { _ = client.Database(monitorTestDatabase).Drop(context.Background()) })

		doc := bson.M{"_id": "id-s3cret"}
		if _, err := coll.InsertOne(context.Background(), doc); err != nil {
			t.Fatal(err)
		}

		if _, err := coll.InsertOne(rec.Context("req-5"), doc); !mongo.IsDuplicateKeyError(err) {
			t.Fatalf("second insert: got %v, want a duplicate key error", err)
		}

		if l := rec.Step(t, "database insert refused"); l.Str("RequestID") != "req-5" || l.Str("Outcome") != "error" {
			t.Errorf("line = %v, want outcome error for request req-5", l)
		}

		if strings.Contains(rec.String(), "id-s3cret") {
			t.Errorf("a line has the refused document: %s", rec)
		}
	})

	t.Run("a transaction that fails", func(t *testing.T) {
		client := connect(t, slowCommandThreshold)
		rec := new(logtest.Recorder)

		err := NewTxnClient(client).DoInTransaction(rec.Context("req-4"), func(context.Context) error {
			return errors.Str("note-s3cret is taken")
		})
		if err == nil {
			t.Fatal("the transaction succeeded")
		}

		if l := rec.Step(t, "database transaction"); l.Str("RequestID") != "req-4" || l.Str("Outcome") != "error" {
			t.Errorf("line = %v, want outcome error for request req-4", l)
		}

		if strings.Contains(rec.String(), "note-s3cret") {
			t.Errorf("a line has the error: %s", rec)
		}
	})

	t.Run("ordinary commands are not logged", func(t *testing.T) {
		client := connect(t, slowCommandThreshold)
		coll := client.Database(monitorTestDatabase).Collection("commands")
		rec := new(logtest.Recorder)

		if err := coll.FindOne(rec.Context("req-3"), bson.M{"note": "none"}).Err(); err != mongo.ErrNoDocuments {
			t.Fatal(err)
		}

		if rec.String() != "" {
			t.Errorf("logged: %s", rec)
		}
	})
}
