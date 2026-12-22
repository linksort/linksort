package log

import (
	"context"
	"fmt"
	"net"
	"time"

	"github.com/linksort/linksort/errors"
	"github.com/rs/zerolog"
)

// Outcomes of a step, as logged in the "Outcome" field.
const (
	outcomeOK       = "ok"
	outcomeError    = "error"
	outcomeTimeout  = "timeout"
	outcomeCanceled = "canceled"
)

// Step starts timing one step of a request, such as a call to another
// service, and returns the function that ends it. Ending the step logs one
// line with the request's ID: the step's name in "Step", how long it took in
// "StepDuration" (milliseconds) and how it ended in "Outcome". The error
// decides the outcome and is not logged itself, because the errors of HTTP
// calls quote the address that was called.
//
// The line deliberately has no "Duration" or "Status", which belong to the
// access log line that ends the request.
func Step(ctx context.Context, name string) func(err error) {
	start := time.Now()

	return func(err error) {
		StepTook(ctx, name, time.Since(start), err)
	}
}

// StepTook logs a step as Step does, for a caller that knows how long the
// step took.
func StepTook(ctx context.Context, name string, took time.Duration, err error) {
	outcome := stepOutcome(err)

	fromContext(ctx).Info().
		Str("Step", name).
		Dur("StepDuration", took).
		Str("Outcome", outcome).
		Msg(fmt.Sprintf("%s took %d ms (%s)", name, took.Milliseconds(), outcome))
}

func stepOutcome(err error) string {
	var netErr net.Error

	switch {
	case err == nil:
		return outcomeOK
	case errors.Is(err, context.Canceled):
		return outcomeCanceled
	case errors.Is(err, context.DeadlineExceeded),
		errors.As(err, &netErr) && netErr.Timeout():
		return outcomeTimeout
	default:
		return outcomeError
	}
}

// Detach returns a context for work that must finish even if the request is
// canceled, as when the client disconnects. It is not canceled with ctx but
// logs as ctx does, so its lines are found by the request's ID.
func Detach(ctx context.Context) context.Context {
	l := fromContext(ctx).With().Logger()

	return l.WithContext(context.Background())
}

// Background is Detach for work that the response does not wait for. Its
// lines are marked "Background", because their time is not part of what the
// client waited for. The work starts before the response is written, so its
// lines can come before or after the access log line.
func Background(ctx context.Context) context.Context {
	l := fromContext(ctx).With().Bool("Background", true).Logger()

	return l.WithContext(context.Background())
}

// fromContext returns the logger of the request that ctx belongs to. A
// context without one gets the global logger, so that its lines are logged
// without a request ID rather than dropped.
func fromContext(ctx context.Context) *zerolog.Logger {
	if l := zerolog.Ctx(ctx); l.GetLevel() != zerolog.Disabled {
		return l
	}

	return &_logger
}
