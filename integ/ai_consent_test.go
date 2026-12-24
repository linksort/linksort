package integ_test

import (
	"context"
	"fmt"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/linksort/linksort/analyze"
	"github.com/linksort/linksort/controller"
	"github.com/linksort/linksort/handler"
	"github.com/linksort/linksort/model"
	"github.com/linksort/linksort/testutil"
)

const consentPath = "/api/users/ai-consent"

func answerAI(t *testing.T, h http.Handler, u *model.User, allowed bool) obj {
	t.Helper()
	rec := call(t, h, http.MethodPut, consentPath, u, fmt.Sprintf(`{"allowed":%t}`, allowed))
	expectStatus(t, rec, http.StatusOK)
	answer := decode(t, rec)["user"].(obj)["aiConsent"].(obj)
	assertEqual(t, answer["allowed"], allowed)
	if _, err := time.Parse(time.RFC3339, answer["answeredAt"].(string)); err != nil {
		t.Fatal(err)
	}

	return answer
}

func TestAIConsentAccount(t *testing.T) {
	ctx := context.Background()
	h := testutil.Handler()
	u, _ := testutil.NewUser(t, ctx)
	if answer, ok := getUserJSON(t, h, u)["aiConsent"]; !ok || answer != nil {
		t.Fatalf("new user: expected an explicit null, got %v (present=%t)", answer, ok)
	}

	expectStatus(t, call(t, h, http.MethodPut, consentPath, nil, `{"allowed":true}`), http.StatusUnauthorized)
	req := httptest.NewRequest(http.MethodPut, consentPath, strings.NewReader(`{"allowed":true}`))
	req.AddCookie(&http.Cookie{Name: "session_id", Value: u.SessionID})
	rec := httptest.NewRecorder()
	h.ServeHTTP(rec, req)
	expectStatus(t, rec, http.StatusForbidden)
	for _, body := range []string{`{}`, `{"allowed":true,"answeredAt":"yesterday"}`} {
		expectStatus(t, call(t, h, http.MethodPut, consentPath, u, body), http.StatusBadRequest)
	}
	for _, value := range []string{"null", "1", `"false"`, "[]", "{}"} {
		expectStatus(t, call(t, h, http.MethodPut, consentPath, u, `{"allowed":`+value+"}"), http.StatusBadRequest)
		expectStatus(t, call(t, h, http.MethodPost, "/api/links", u, `{"url":"https://example.com/","noAI":`+value+"}"), http.StatusBadRequest)
	}
	expectStatus(t, call(t, h, http.MethodPatch, "/api/users", u, `{"aiConsent":{"allowed":true}}`), http.StatusBadRequest)
	assertEqual(t, getUserJSON(t, h, u)["aiConsent"], nil)

	answerAI(t, h, u, true)
	stale := testutil.GetUser(t, ctx, u.Email)
	declined := answerAI(t, h, u, false)
	stale.FirstName = "Updated"
	testutil.UpdateUser(t, ctx, stale)
	got := getUserJSON(t, h, u)
	assertEqual(t, got["firstName"], "Updated")
	assertEqual(t, got["aiConsent"], declined)
	allowed := answerAI(t, h, u, true)
	assertEqual(t, getUserJSON(t, h, u)["aiConsent"], allowed)
}

func TestAIConsentRoutes(t *testing.T) {
	ctx := context.Background()
	env := testutil.BillingHandler(t, grandfatherCutoff)
	h := env.Handler
	for _, state := range []string{"unanswered", "allowed", "declined"} {
		t.Run(state, func(t *testing.T) {
			u, _ := testutil.NewUser(t, ctx)
			subscribe(t, env, u)
			declined := state == "declined"
			if state != "unanswered" {
				answerAI(t, h, u, !declined)
			}
			assertEqual(t, getUserJSON(t, h, u)["plan"], "plus")
			for range 3 {
				testutil.NewLink(t, ctx, u)
			}
			for _, route := range gatedRoutes {
				t.Run(route.Name, func(t *testing.T) {
					rec := route.Do(t, h, u)
					if route.Name == "POST /api/conversations/review" {
						if declined {
							expectStatus(t, rec, http.StatusNoContent)
							assertEqual(t, testutil.GetUser(t, ctx, u.Email).LastLinkReviewAt.IsZero(), true)
							return
						}
						expectStatus(t, rec, http.StatusCreated)
						id := decode(t, rec)["conversation"].(obj)["id"].(string)
						rec = call(t, h, http.MethodPut, "/api/conversations/"+id+"/converse", u, `{"trigger":"link_review"}`)
					}
					if declined {
						expectStatus(t, rec, http.StatusForbidden)
						assertEqual(t, decode(t, rec)["code"], "ai_consent_declined")
					} else if rec.Code < 200 || rec.Code >= 300 {
						t.Fatalf("unexpected status %d", rec.Code)
					}
				})
			}

			lnk := newSummarizableLink(t, u)
			failed, text := callToolOn(t, h, u, "summarize_link", obj{"linkId": lnk.ID})
			assertEqual(t, failed, declined)
			if declined {
				assertContains(t, text, "ai_consent_declined")
			} else {
				assertContains(t, text, `"summary":"summary"`)
			}

			// A one-save opt-out must not change the next save or override a refusal.
			for i, noAI := range []bool{true, false} {
				url := fmt.Sprintf("https://example.com/rest/%d", i)
				rec := call(t, h, http.MethodPost, "/api/links", u, fmt.Sprintf(`{"url":%q,"noAI":%t}`, url, noAI))
				expectStatus(t, rec, http.StatusCreated)
				tags := decode(t, rec)["link"].(obj)["tagDetails"].([]interface{})
				assertEqual(t, len(tags) == 0, declined || noAI)

				failed, _ := callToolOn(t, h, u, "create_link", obj{"url": fmt.Sprintf("https://example.com/mcp/%d", i), "noAI": noAI})
				assertEqual(t, failed, false)
				skipped := env.Analyzer.Skipped()
				assertEqual(t, skipped[len(skipped)-2:], []bool{declined || noAI, declined || noAI})
			}

			// Extensions use a bearer token instead of a web session.
			req := httptest.NewRequest(http.MethodPost, "/api/links",
				strings.NewReader(`{"url":"https://example.com/extension","noAI":true}`))
			req.Header.Set("Authorization", "Bearer "+u.Token)
			rec := httptest.NewRecorder()
			h.ServeHTTP(rec, req)
			expectStatus(t, rec, http.StatusCreated)
			assertEqual(t, len(decode(t, rec)["link"].(obj)["tagDetails"].([]interface{})), 0)

			// Pocket writes links directly; it must not change the account answer.
			before := getUserJSON(t, h, u)["aiConsent"]
			users := controller.User{Store: testutil.UserStore(), LinkStore: testutil.LinkStore()}
			n, err := users.ImportPocket(ctx, u, strings.NewReader("url,title\nhttps://example.com/pocket,Imported\n"))
			if err != nil || n != 1 {
				t.Fatalf("Pocket imported %d: %v", n, err)
			}
			assertEqual(t, getUserJSON(t, h, u)["aiConsent"], before)
		})
	}
}

func TestAIConsentDoesNotGrantPlus(t *testing.T) {
	ctx := context.Background()
	env := testutil.BillingHandler(t, grandfatherCutoff)
	u, _ := testutil.NewUser(t, ctx)
	answerAI(t, env.Handler, u, true)
	for _, route := range gatedRoutes {
		expectStatus(t, route.Do(t, env.Handler, u), http.StatusPaymentRequired)
	}
	rec := call(t, env.Handler, http.MethodPost, "/api/links", u, `{"url":"https://example.com/free"}`)
	expectStatus(t, rec, http.StatusCreated)
	assertEqual(t, env.Analyzer.Skipped(), []bool{true})
}

func TestAIConsentChangedAfterReviewStarted(t *testing.T) {
	ctx := context.Background()
	h := testutil.Handler()
	u, _ := testutil.NewUser(t, ctx)
	lnk := newSummarizableLink(t, u)
	testutil.NewLink(t, ctx, u)
	testutil.NewLink(t, ctx, u)
	path := "/api/links/" + lnk.ID + "/summarize"
	expectStatus(t, call(t, h, http.MethodPost, path, u, ""), http.StatusOK)
	rec := call(t, h, http.MethodPost, "/api/conversations/review", u, "{}")
	expectStatus(t, rec, http.StatusCreated)
	id := decode(t, rec)["conversation"].(obj)["id"].(string)
	answerAI(t, h, u, false)
	expectStatus(t, converse(t, u.SessionID, id, `{"trigger":"link_review"}`), http.StatusForbidden)
	expectStatus(t, call(t, h, http.MethodGet, "/api/conversations/"+id, u, ""), http.StatusOK)
	rec = call(t, h, http.MethodPost, path, u, "")
	expectStatus(t, rec, http.StatusOK)
	assertEqual(t, decode(t, rec)["link"].(obj)["summary"], "summary")
}

type declineBeforeTags struct {
	*analyze.TestClient
	user *model.User
}

func (a *declineBeforeTags) Do(ctx context.Context, req *analyze.Request) (*analyze.Response, error) {
	if req.SkipClassify || req.CanClassify == nil || !req.CanClassify(ctx) {
		return nil, fmt.Errorf("expected auto tags before decline")
	}
	if err := testutil.UserStore().SetAIConsent(ctx, a.user, false); err != nil {
		return nil, err
	}
	if req.CanClassify(ctx) {
		return nil, fmt.Errorf("auto tags still enabled after decline")
	}
	return a.TestClient.Do(ctx, req)
}

func TestAIConsentChangedWhileFetchingPage(t *testing.T) {
	u, _ := testutil.NewUser(t, context.Background())
	h := testutil.HandlerWith(func(c *handler.Config) {
		c.Analyzer = &declineBeforeTags{analyze.NewTestClient(), u}
	})
	rec := call(t, h, http.MethodPost, "/api/links", u, `{"url":"https://example.com/article"}`)
	expectStatus(t, rec, http.StatusCreated)
}

// Simulate declining from another device while the assistant reads a link.
type declineOnRead struct {
	model.LinkStore
	user *model.User
}

func (s declineOnRead) GetLinkByID(ctx context.Context, id string) (*model.Link, error) {
	if err := testutil.UserStore().SetAIConsent(ctx, s.user, false); err != nil {
		return nil, err
	}

	return s.LinkStore.GetLinkByID(ctx, id)
}

func TestAIConsentChangedDuringAssistantTool(t *testing.T) {
	ctx := context.Background()
	u, _ := testutil.NewUser(t, ctx)
	lnk := newSummarizableLink(t, u)
	conv, err := testutil.NewConversation(t, ctx, u)
	if err != nil {
		t.Fatal(err)
	}
	ai := &testutil.MockBedrockClient{}
	ai.SetScript(
		testutil.MockTurn{ToolCalls: []testutil.MockToolCall{{
			ID: "tool", Name: "summarize_link", Input: `{"linkId":"` + lnk.ID + `"}`,
		}}},
		testutil.MockTurn{Text: "unexpected"},
	)
	h := testutil.HandlerWith(func(c *handler.Config) {
		c.LinkStore = declineOnRead{c.LinkStore, u}
		c.BedrockClient = ai
	})
	rec := call(t, h, http.MethodPut, "/api/conversations/"+conv.ID+"/converse", u, `{"message":"Summarize it"}`)
	expectStatus(t, rec, http.StatusOK)
	if !testutil.GetUser(t, ctx, u.Email).AIConsent.Declined() || strings.Contains(rec.Body.String(), "unexpected") {
		t.Fatal("expected the assistant to stop before sending another turn")
	}
	stored, err := testutil.LinkStore().GetLinkByID(ctx, lnk.ID)
	if err != nil {
		t.Fatal(err)
	}
	assertEqual(t, stored.Summary, "")
}
