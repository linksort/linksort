package db

import (
	"context"
	"sync"
	"time"

	"go.mongodb.org/mongo-driver/bson"
	"go.mongodb.org/mongo-driver/event"

	"github.com/linksort/linksort/errors"
	"github.com/linksort/linksort/log"
)

// slowCommandThreshold is how long a database command may take before it is
// logged. Requests that only use the database normally finish well within it.
const slowCommandThreshold = 100 * time.Millisecond

var errCommandFailed = errors.Str("database command failed")

// slowCommandMonitor logs every command that takes at least threshold as a
// step of the request it belongs to, whether it succeeds or fails. The step
// names the command and its collection, never the command's contents.
func slowCommandMonitor(threshold time.Duration) *event.CommandMonitor {
	// The collection is only in the event that starts a command, so it is
	// kept by the command's request ID until the command ends.
	var collections sync.Map

	finished := func(ctx context.Context, e event.CommandFinishedEvent, failure func() error) {
		collection, _ := collections.LoadAndDelete(e.RequestID)

		took := time.Duration(e.DurationNanos)
		if took < threshold {
			return
		}

		name := "database " + e.CommandName
		if c, ok := collection.(string); ok {
			name += " " + c
		}

		log.StepTook(ctx, name, took, failure())
	}

	return &event.CommandMonitor{
		Started: func(_ context.Context, e *event.CommandStartedEvent) {
			// Most commands name their collection as their own value; a
			// getMore, whose value is a cursor, names it separately.
			c, ok := e.Command.Lookup(e.CommandName).StringValueOK()
			if !ok {
				c, ok = e.Command.Lookup("collection").StringValueOK()
			}

			if ok {
				collections.Store(e.RequestID, c)
			}
		},
		Succeeded: func(ctx context.Context, e *event.CommandSucceededEvent) {
			finished(ctx, e.CommandFinishedEvent, func() error {
				// The driver counts a write that the server answered as
				// succeeded even when the answer is that it was refused.
				if replyReportsWriteError(e.Reply) {
					return errCommandFailed
				}

				return nil
			})
		},
		Failed: func(ctx context.Context, e *event.CommandFailedEvent) {
			finished(ctx, e.CommandFinishedEvent, func() error {
				// The context says whether the command ran out of time.
				// The failure text can quote the command, so it is left
				// out.
				if err := ctx.Err(); err != nil {
					return err
				}

				return errCommandFailed
			})
		},
	}
}

// replyReportsWriteError reports whether the server's reply to a write says
// that documents were refused, as a duplicate key is, or that the write was
// not acknowledged as asked. What the errors say is not looked at: they can
// quote the documents.
func replyReportsWriteError(reply bson.Raw) bool {
	if _, err := reply.LookupErr("writeConcernError"); err == nil {
		return true
	}

	writeErrors, ok := reply.Lookup("writeErrors").ArrayOK()
	if !ok {
		return false
	}

	elems, err := writeErrors.Elements()

	return err != nil || len(elems) > 0
}
