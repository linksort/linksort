package conversation_test

import (
	"context"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"testing/synctest"

	"github.com/linksort/linksort/controller"
	"github.com/linksort/linksort/handler/conversation"
	"github.com/linksort/linksort/model"
)

type streamController struct {
	*controller.Auth
	*controller.Conversation
	events chan *model.ConverseEvent
}

func (*streamController) WithToken(context.Context, string) (*model.User, error) {
	return &model.User{ID: "user"}, nil
}

func (c *streamController) Converse(context.Context, *model.User, *conversation.ConverseRequest) (<-chan *model.ConverseEvent, error) {
	return c.events, nil
}

func startConverse(ctx context.Context, w http.ResponseWriter) (chan *model.ConverseEvent, <-chan struct{}) {
	c := &streamController{events: make(chan *model.ConverseEvent)}
	h := conversation.Handler(&conversation.Config{AuthController: c, ConversationController: c})
	req := httptest.NewRequestWithContext(ctx, http.MethodPut, "/api/conversations/1/converse", strings.NewReader(`{"message":"Hi"}`))
	req.Header.Set("Authorization", "Bearer test")
	returned := make(chan struct{})
	go func() {
		defer close(returned)
		h.ServeHTTP(w, req)
	}()
	return c.events, returned
}

type disconnectContext struct {
	context.Context
	done chan struct{}
}

func (c disconnectContext) Done() <-chan struct{} { return c.done }

func TestConverseDisconnect(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		// A closed Done is always readable. Give it just two signals instead
		// so we can count extra reads without letting a broken loop spin.
		ctx := disconnectContext{context.Background(), make(chan struct{}, 2)}
		w := httptest.NewRecorder()
		events, returned := startConverse(ctx, w)
		text := "first"
		events <- &model.ConverseEvent{TextDelta: &text}
		ctx.done <- struct{}{}
		ctx.done <- struct{}{}
		synctest.Wait()
		if len(ctx.done) != 1 {
			t.Errorf("read Done %d times, want once", 2-len(ctx.done))
		}
		events <- &model.ConverseEvent{Error: true}
		close(events)
		<-returned
		if got := w.Body.String(); got != "{\"textDelta\":\"first\"}\n" {
			t.Errorf("unexpected response after disconnect: %q", got)
		}
	})
}

type brokenWriter struct {
	*httptest.ResponseRecorder
	writes int
}

func (w *brokenWriter) Write([]byte) (int, error) {
	w.writes++
	return 0, io.ErrClosedPipe
}

func TestConverseWriteFailure(t *testing.T) {
	w := &brokenWriter{ResponseRecorder: httptest.NewRecorder()}
	events, returned := startConverse(context.Background(), w)
	text := "part"
	for range 2 {
		select {
		case events <- &model.ConverseEvent{TextDelta: &text}:
		case <-returned:
			t.Fatal("handler returned while the controller still had events to send")
		}
	}
	close(events)
	<-returned
	if w.writes != 1 {
		t.Errorf("attempted %d writes, want one", w.writes)
	}
}
