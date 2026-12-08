package integ_test

import (
	"context"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/linksort/linksort/errors"
	"github.com/linksort/linksort/handler"
	"github.com/linksort/linksort/model"
	"github.com/linksort/linksort/testutil"
)

// getLinks is what a test case does in place of LinkStore.GetLinksByUser. It
// is given the request's context and the query that it stands in for.
type getLinks func(ctx context.Context, query func(context.Context) ([]*model.Link, error)) ([]*model.Link, error)

// interruptedLinkStore is a LinkStore whose GetLinksByUser can be interfered
// with, which lets a test act once a request is past authentication and about
// to query the database.
type interruptedLinkStore struct {
	model.LinkStore
	getLinks getLinks
}

func (s *interruptedLinkStore) GetLinksByUser(
	ctx context.Context,
	u *model.User,
	p *model.Pagination,
	opts ...model.GetLinksOption,
) ([]*model.Link, error) {
	return s.getLinks(ctx, func(ctx context.Context) ([]*model.Link, error) {
		return s.LinkStore.GetLinksByUser(ctx, u, p, opts...)
	})
}

// TestRequestCanceledByClient covers a client that goes away while the server
// is still working on its request. Whatever fails because of that is the
// client's doing, so it must neither raise an alarm nor count as a server
// error. Everything else that fails must still do both, including
// cancellations and timeouts that are the server's own doing.
func TestRequestCanceledByClient(t *testing.T) {
	usr, _ := testutil.NewUser(t, context.Background())

	store := new(interruptedLinkStore)
	h := testutil.HandlerWith(func(c *handler.Config) {
		store.LinkStore = c.LinkStore
		c.LinkStore = store
	})

	tests := []struct {
		Name string
		// GivenRequestContext derives the request's context and returns it
		// along with the function that the client would cancel it with.
		GivenRequestContext func(context.Context) (context.Context, context.CancelFunc)
		// GivenGetLinks receives the cancel function of the request.
		GivenGetLinks func(cancel context.CancelFunc) getLinks
		ExpectStatus  int
		ExpectBody    string
		ExpectAlarm   string
	}{
		{
			Name:                "client goes away during the query",
			GivenRequestContext: context.WithCancel,
			GivenGetLinks: func(cancel context.CancelFunc) getLinks {
				return func(ctx context.Context, query func(context.Context) ([]*model.Link, error)) ([]*model.Link, error) {
					cancel()

					return query(ctx)
				}
			},
			ExpectStatus: 499,
			ExpectBody:   `{"message":"Client closed request"}`,
		},
		{
			Name:                "client goes away and the query fails for another reason",
			GivenRequestContext: context.WithCancel,
			GivenGetLinks: func(cancel context.CancelFunc) getLinks {
				return func(context.Context, func(context.Context) ([]*model.Link, error)) ([]*model.Link, error) {
					cancel()

					return nil, errors.Str("the database is on fire")
				}
			},
			ExpectStatus: http.StatusInternalServerError,
			ExpectBody:   `{"message":"Something has gone wrong"}`,
			ExpectAlarm:  "the database is on fire",
		},
		{
			Name:                "server cancels the query while the client is waiting",
			GivenRequestContext: context.WithCancel,
			GivenGetLinks: func(context.CancelFunc) getLinks {
				return func(ctx context.Context, query func(context.Context) ([]*model.Link, error)) ([]*model.Link, error) {
					ctx, stop := context.WithCancel(ctx)
					stop()

					return query(ctx)
				}
			},
			ExpectStatus: http.StatusInternalServerError,
			ExpectBody:   `{"message":"Something has gone wrong"}`,
			ExpectAlarm:  context.Canceled.Error(),
		},
		{
			Name: "server times the request out",
			GivenRequestContext: func(ctx context.Context) (context.Context, context.CancelFunc) {
				return context.WithTimeout(ctx, 100*time.Millisecond)
			},
			GivenGetLinks: func(context.CancelFunc) getLinks {
				return func(ctx context.Context, query func(context.Context) ([]*model.Link, error)) ([]*model.Link, error) {
					<-ctx.Done()

					return query(ctx)
				}
			},
			ExpectStatus: http.StatusInternalServerError,
			ExpectBody:   `{"message":"Something has gone wrong"}`,
			ExpectAlarm:  context.DeadlineExceeded.Error(),
		},
	}

	for _, tcase := range tests {
		t.Run(tcase.Name, func(t *testing.T) {
			alarms := testutil.CaptureAlarms(t)

			ctx, cancel := tcase.GivenRequestContext(context.Background())
			defer cancel()

			store.getLinks = tcase.GivenGetLinks(cancel)

			req := httptest.NewRequest(http.MethodGet, "/api/links", nil).WithContext(ctx)
			req.AddCookie(&http.Cookie{Name: "session_id", Value: usr.SessionID})

			rec := httptest.NewRecorder()
			h.ServeHTTP(rec, req)

			if rec.Code != tcase.ExpectStatus {
				t.Errorf("status: got %d want %d", rec.Code, tcase.ExpectStatus)
			}

			if got := strings.TrimSpace(rec.Body.String()); got != tcase.ExpectBody {
				t.Errorf("body: got %s want %s", got, tcase.ExpectBody)
			}

			// Alarms carry the ID of the request that they were raised for,
			// which tells them apart from any that a previous test's
			// background work might still raise.
			var got []string

			for _, alarm := range alarms() {
				if strings.Contains(alarm, "RequestID="+rec.Header().Get("X-Request-ID")) {
					got = append(got, alarm)
				}
			}

			switch {
			case tcase.ExpectAlarm == "" && len(got) > 0:
				t.Errorf("alarms: got %q want none", got)
			case tcase.ExpectAlarm != "" && (len(got) != 1 || !strings.Contains(got[0], tcase.ExpectAlarm)):
				t.Errorf("alarms: got %q want one containing %q", got, tcase.ExpectAlarm)
			}
		})
	}
}
