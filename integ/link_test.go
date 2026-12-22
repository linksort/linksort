package integ_test

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"mime/multipart"
	"net/http"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/steinfletcher/apitest"
	jsonpath "github.com/steinfletcher/apitest-jsonpath"

	"github.com/linksort/linksort/analyze"
	"github.com/linksort/linksort/db"
	"github.com/linksort/linksort/model"
	"github.com/linksort/linksort/testutil"
	"go.mongodb.org/mongo-driver/bson"
)

func TestCreateLink(t *testing.T) {
	existingUser, _ := testutil.NewUser(t, context.Background())

	tests := []struct {
		Name           string
		GivenSessionID string
		GivenBody      map[string]string
		ExpectStatus   int
		ExpectBody     string
	}{
		{
			Name:           "success",
			GivenSessionID: existingUser.SessionID,
			GivenBody: map[string]string{
				"url":         "https://amazon.com",
				"title":       "Testing",
				"description": "It's only a test.",
				"favicon":     "https://via.placeholder.com/16",
				"site":        "testing.com",
			},
			ExpectStatus: http.StatusCreated,
		},
		{
			Name:           "no url",
			GivenSessionID: existingUser.SessionID,
			GivenBody: map[string]string{
				"title":       "Buy It All Now",
				"description": "It's like Walmart but on the internet.",
				"favicon":     "https://amazon.com/favicon.ico",
				"site":        "Amazon",
			},
			ExpectStatus: http.StatusBadRequest,
			ExpectBody:   `{"url": "This field is required."}`,
		},
		{
			Name:           "not a url",
			GivenSessionID: existingUser.SessionID,
			GivenBody: map[string]string{
				"url": "everything is what it is and not what it isn't",
			},
			ExpectStatus: http.StatusBadRequest,
			ExpectBody:   `{"url": "This is not valid."}`,
		},
		{
			Name:           "extension options page",
			GivenSessionID: existingUser.SessionID,
			GivenBody: map[string]string{
				"url": "safari-web-extension://F7067A94-B046-45FC-9245-644E9CCBB4F0/options.html",
			},
			ExpectStatus: http.StatusBadRequest,
			ExpectBody:   `{"url": "This is not valid."}`,
		},
		{
			Name:           "empty favicon should succeed",
			GivenSessionID: existingUser.SessionID,
			GivenBody: map[string]string{
				"url":         "https://example.com",
				"title":       "Testing",
				"description": "It's only a test.",
				"favicon":     "",
				"site":        "testing.com",
			},
			ExpectStatus: http.StatusCreated,
		},
	}

	for _, tcase := range tests {
		t.Run(tcase.Name, func(t *testing.T) {
			tt := apitest.New(tcase.Name).
				Handler(testutil.Handler()).
				Post("/api/links").
				Header("X-Csrf-Token", testutil.UserCSRF(tcase.GivenSessionID)).
				JSON(tcase.GivenBody).
				Cookie("session_id", tcase.GivenSessionID).
				Expect(t).Status(tcase.ExpectStatus)

			if tcase.ExpectStatus < http.StatusBadRequest {
				// Assert the values returned by the TestClient, not the input values
				tt.Assert(jsonpath.Equal("$.link.url", tcase.GivenBody["url"]))
				tt.Assert(jsonpath.Equal("$.link.title", "Testing"))
				tt.Assert(jsonpath.Equal("$.link.description", "It's only a test."))
				tt.Assert(jsonpath.Equal("$.link.favicon", "https://via.placeholder.com/16"))
				tt.Assert(jsonpath.Equal("$.link.site", "testing.com"))
			} else {
				tt.Body(tcase.ExpectBody)
			}

			tt.End()
		})
	}
}

func TestGetLink(t *testing.T) {
	ctx := context.Background()
	usr, _ := testutil.NewUser(t, ctx)
	lnk1 := testutil.NewLink(t, ctx, usr)

	tests := []struct {
		Name           string
		GivenSessionID string
		GivenLinkID    string
		ExpectStatus   int
		ExpectBody     string
	}{
		{
			Name:           "success",
			GivenSessionID: usr.SessionID,
			GivenLinkID:    lnk1.ID,
			ExpectStatus:   http.StatusOK,
		},
		{
			Name:           "bad id",
			GivenSessionID: usr.SessionID,
			GivenLinkID:    "something-random",
			ExpectStatus:   http.StatusNotFound,
		},
		{
			Name:           "bad session",
			GivenSessionID: "hello",
			GivenLinkID:    lnk1.ID,
			ExpectStatus:   http.StatusUnauthorized,
			ExpectBody:     `{"message": "Unauthorized"}`,
		},
	}

	for _, tcase := range tests {
		t.Run(tcase.Name, func(t *testing.T) {
			tt := apitest.New(tcase.Name).
				Handler(testutil.Handler()).
				Get(fmt.Sprintf("/api/links/%s", tcase.GivenLinkID)).
				Cookie("session_id", tcase.GivenSessionID).
				Expect(t).
				Status(tcase.ExpectStatus)

			if tcase.ExpectStatus < http.StatusBadRequest {
				tt.Assert(jsonpath.Equal("$.link.id", tcase.GivenLinkID))
				tt.Assert(jsonpath.Equal("$.link.title", lnk1.Title))
				tt.Assert(jsonpath.Equal("$.link.description", lnk1.Description))
				tt.Assert(jsonpath.Equal("$.link.favicon", lnk1.Favicon))
				tt.Assert(jsonpath.Equal("$.link.site", lnk1.Site))
			} else {
				tt.Body(tcase.ExpectBody)
			}

			tt.End()
		})
	}
}

func TestGetLinks(t *testing.T) {
	ctx := context.Background()
	usr, _ := testutil.NewUser(t, ctx)
	lnk1 := testutil.NewLink(t, ctx, usr)
	time.Sleep(time.Millisecond * 5)
	lnk2 := testutil.NewLink(t, ctx, usr)
	time.Sleep(time.Millisecond * 5)
	lnk3 := testutil.NewLink(t, ctx, usr)

	tests := []struct {
		Name           string
		GivenSessionID string
		ExpectStatus   int
		ExpectBody     string
	}{
		{
			Name:           "success",
			GivenSessionID: usr.SessionID,
			ExpectStatus:   http.StatusOK,
		},
		{
			Name:           "bad session",
			GivenSessionID: "hello",
			ExpectStatus:   http.StatusUnauthorized,
			ExpectBody:     `{"message": "Unauthorized"}`,
		},
	}

	for _, tcase := range tests {
		t.Run(tcase.Name, func(t *testing.T) {
			tt := apitest.New(tcase.Name).
				Handler(testutil.Handler()).
				Get("/api/links").
				Cookie("session_id", tcase.GivenSessionID).
				Expect(t).
				Status(tcase.ExpectStatus)

			if tcase.ExpectStatus < http.StatusBadRequest {
				for i, lnk := range []*model.Link{lnk3, lnk2, lnk1} {
					tt.Assert(jsonpath.Equal(fmt.Sprintf("$.links[%d].id", i), lnk.ID))
					tt.Assert(jsonpath.Equal(fmt.Sprintf("$.links[%d].title", i), lnk.Title))
					tt.Assert(jsonpath.Equal(fmt.Sprintf("$.links[%d].description", i), lnk.Description))
					tt.Assert(jsonpath.Equal(fmt.Sprintf("$.links[%d].favicon", i), lnk.Favicon))
					tt.Assert(jsonpath.Equal(fmt.Sprintf("$.links[%d].site", i), lnk.Site))
				}
			} else {
				tt.Body(tcase.ExpectBody)
			}

			tt.End()
		})
	}
}

func TestUpdateLink(t *testing.T) {
	ctx := context.Background()
	usr, _ := testutil.NewUser(t, ctx)
	lnk1 := testutil.NewLink(t, ctx, usr)
	folder := testutil.NewFolder(t, ctx, usr, "root")

	tests := []struct {
		Name           string
		GivenSessionID string
		GivenBody      map[string]interface{}
		GivenLinkID    string
		ExpectStatus   int
		ExpectBody     string
		ExpectTags     map[string]int
	}{
		{
			Name:           "success",
			GivenSessionID: usr.SessionID,
			GivenLinkID:    lnk1.ID,
			GivenBody: map[string]interface{}{
				"title":       "Buy It All Now",
				"description": "It's like Walmart but on the internet.",
				"site":        "Amazon",
			},
			ExpectStatus: http.StatusOK,
		},
		{
			Name:           "change title",
			GivenSessionID: usr.SessionID,
			GivenLinkID:    lnk1.ID,
			GivenBody: map[string]interface{}{
				"title": "Buy It All Now",
			},
			ExpectStatus: http.StatusOK,
		},
		{
			Name:           "make favorite",
			GivenSessionID: usr.SessionID,
			GivenLinkID:    lnk1.ID,
			GivenBody: map[string]interface{}{
				"isFavorite": true,
			},
			ExpectStatus: http.StatusOK,
		},
		{
			Name:           "move to folder",
			GivenSessionID: usr.SessionID,
			GivenLinkID:    lnk1.ID,
			GivenBody: map[string]interface{}{
				"folderId": folder.ID,
			},
			ExpectStatus: http.StatusOK,
		},
		{
			Name:           "add tags",
			GivenSessionID: usr.SessionID,
			GivenLinkID:    lnk1.ID,
			GivenBody: map[string]interface{}{
				"userTags": []string{"tag1", "tag2"},
			},
			ExpectTags: map[string]int{
				"tag1": 1,
				"tag2": 1,
			},
			ExpectStatus: http.StatusOK,
		},
		{
			Name:           "remove tags",
			GivenSessionID: usr.SessionID,
			GivenLinkID:    lnk1.ID,
			GivenBody: map[string]interface{}{
				"userTags": []string{"tag2"},
			},
			ExpectTags: map[string]int{
				"tag2": 1,
			},
			ExpectStatus: http.StatusOK,
		},
		{
			Name:           "invalid tags",
			GivenSessionID: usr.SessionID,
			GivenLinkID:    lnk1.ID,
			GivenBody: map[string]interface{}{
				"userTags": []string{"$%^&**&&*--", ""},
			},
			ExpectStatus: http.StatusBadRequest,
			ExpectBody:   `{"message": "Invalid tag."}`,
		},
		{
			Name:           "move to non-existent folder",
			GivenSessionID: usr.SessionID,
			GivenLinkID:    lnk1.ID,
			GivenBody: map[string]interface{}{
				"folderId": "joe-biden",
			},
			ExpectStatus: http.StatusBadRequest,
		},
		{
			Name:           "not a url",
			GivenSessionID: usr.SessionID,
			GivenLinkID:    lnk1.ID,
			GivenBody: map[string]interface{}{
				"url": "everything is what it is and not what it isn't",
			},
			ExpectStatus: http.StatusBadRequest,
			ExpectBody:   `{"url": "This is not valid."}`,
		},
		{
			Name:           "empty favicon should succeed",
			GivenSessionID: usr.SessionID,
			GivenLinkID:    lnk1.ID,
			GivenBody: map[string]interface{}{
				"favicon": "",
			},
			ExpectStatus: http.StatusOK,
		},
		{
			Name:           "valid favicon should succeed",
			GivenSessionID: usr.SessionID,
			GivenLinkID:    lnk1.ID,
			GivenBody: map[string]interface{}{
				"favicon": "https://example.com/favicon.ico",
			},
			ExpectStatus: http.StatusOK,
		},
		{
			Name:           "invalid favicon should fail",
			GivenSessionID: usr.SessionID,
			GivenLinkID:    lnk1.ID,
			GivenBody: map[string]interface{}{
				"favicon": "not-a-url",
			},
			ExpectStatus: http.StatusBadRequest,
			ExpectBody:   `{"favicon": "This is not valid."}`,
		},
	}

	for _, tcase := range tests {
		t.Run(tcase.Name, func(t *testing.T) {
			tt := apitest.New(tcase.Name).
				Handler(testutil.Handler()).
				Patch(fmt.Sprintf("/api/links/%s", tcase.GivenLinkID)).
				Header("X-Csrf-Token", testutil.UserCSRF(tcase.GivenSessionID)).
				JSON(tcase.GivenBody).
				Cookie("session_id", tcase.GivenSessionID).
				Expect(t).Status(tcase.ExpectStatus)

			if tcase.ExpectStatus < http.StatusBadRequest {
				tt.Assert(jsonpath.Equal("$.link.id", tcase.GivenLinkID))

				for k, v := range tcase.GivenBody {
					switch ty := v.(type) {
					case []string:
						tt.Assert(jsonpath.Len(fmt.Sprintf("$.link.%s", k), len(ty)))
						for _, tag := range ty {
							tt.Assert(jsonpath.Contains(fmt.Sprintf("$.link.%s", k), tag))
						}

						tt.Assert(jsonpath.Len("$.user.userTags", len(tcase.ExpectTags)))
						for tag := range tcase.ExpectTags {
							tt.Assert(jsonpath.Contains("$.user.userTags", tag))
						}
					default:
						tt.Assert(jsonpath.Equal(fmt.Sprintf("$.link.%s", k), v))
					}
				}
			} else {
				tt.Body(tcase.ExpectBody)
			}

			tt.End()
		})
	}
}

func TestDeleteLink(t *testing.T) {
	ctx := context.Background()
	usr1, _ := testutil.NewUser(t, ctx)
	usr2, _ := testutil.NewUser(t, ctx)
	lnk1 := testutil.NewLink(t, ctx, usr1)

	tests := []struct {
		Name           string
		GivenSessionID string
		GivenLinkID    string
		ExpectStatus   int
		ExpectBody     string
	}{
		{
			Name:           "not allowed",
			GivenSessionID: usr2.SessionID,
			GivenLinkID:    lnk1.ID,
			ExpectStatus:   http.StatusNotFound,
		},
		{
			Name:           "success",
			GivenSessionID: usr1.SessionID,
			GivenLinkID:    lnk1.ID,
			ExpectStatus:   http.StatusOK,
		},
		{
			Name:           "not found",
			GivenSessionID: usr1.SessionID,
			GivenLinkID:    lnk1.ID,
			ExpectStatus:   http.StatusNotFound,
			ExpectBody:     `{"message":"The requested resource was not found"}`,
		},
	}

	for _, tcase := range tests {
		t.Run(tcase.Name, func(t *testing.T) {
			tt := apitest.New(tcase.Name).
				Handler(testutil.Handler()).
				Delete(fmt.Sprintf("/api/links/%s", tcase.GivenLinkID)).
				Header("X-Csrf-Token", testutil.UserCSRF(tcase.GivenSessionID)).
				Cookie("session_id", tcase.GivenSessionID).
				Expect(t).Status(tcase.ExpectStatus)

			if tcase.ExpectStatus >= http.StatusBadRequest {
				tt.Body(tcase.ExpectBody)
			}

			tt.End()
		})
	}
}

// An older non-article that the previous controller marked as summarized
// without ever asking the model. Its text has fewer than 700 words.
func newSummarizableLink(t *testing.T, usr *model.User) *model.Link {
	t.Helper()
	ctx := context.Background()
	link := testutil.NewLink(t, ctx, usr)
	link.Corpus = strings.Repeat("Readable content. ", 130)
	link.IsArticle = false
	_, err := testutil.Mongo().Database("test").Collection("links").UpdateByID(ctx, link.Key,
		bson.M{"$set": bson.M{"corpus": link.Corpus, "isarticle": false, "issummarized": true}})
	if err != nil {
		t.Fatal(err)
	}
	return link
}

func TestSummarizeLink(t *testing.T) {
	ctx := context.Background()
	usr, _ := testutil.NewUser(t, ctx)
	lnk := newSummarizableLink(t, usr)
	assertEqual(t, restGetLink(t, usr, lnk.ID, http.StatusOK)["isSummarized"], false)

	tests := []struct {
		Name           string
		GivenSessionID string
		GivenLinkID    string
		ExpectStatus   int
		ExpectBody     string
	}{
		{
			Name:           "success",
			GivenSessionID: usr.SessionID,
			GivenLinkID:    lnk.ID,
			ExpectStatus:   http.StatusOK,
		},
		{
			Name:           "not found",
			GivenSessionID: usr.SessionID,
			GivenLinkID:    "non-existent-id",
			ExpectStatus:   http.StatusNotFound,
			ExpectBody:     `{"message":"The requested resource was not found"}`,
		},
		{
			Name:           "unauthorized",
			GivenSessionID: "invalid-session-id",
			GivenLinkID:    lnk.ID,
			ExpectStatus:   http.StatusUnauthorized,
			ExpectBody:     `{"message":"Unauthorized"}`,
		},
	}

	for _, tcase := range tests {
		t.Run(tcase.Name, func(t *testing.T) {
			tt := apitest.New(tcase.Name).
				Handler(testutil.Handler()).
				Post(fmt.Sprintf("/api/links/%s/summarize", tcase.GivenLinkID)).
				Header("X-Csrf-Token", testutil.UserCSRF(tcase.GivenSessionID)).
				Cookie("session_id", tcase.GivenSessionID).
				Expect(t).Status(tcase.ExpectStatus)

			if tcase.ExpectStatus < http.StatusBadRequest {
				tt.Assert(jsonpath.Equal("$.link.summary", "summary"))
			} else {
				tt.Body(tcase.ExpectBody)
			}

			tt.End()
		})
	}
}

func TestSummaryUsesCurrentContent(t *testing.T) {
	ctx := context.Background()
	usr, _ := testutil.NewUser(t, ctx)
	store := db.NewLinkStore(testutil.Mongo())
	link := newSummarizableLink(t, usr)
	summarize := func(want string) {
		t.Helper()
		apitest.New().Handler(testutil.Handler()).
			Post("/api/links/"+link.ID+"/summarize").
			Header("Authorization", "Bearer "+usr.Token).
			Expect(t).Status(http.StatusOK).
			Assert(jsonpath.Equal("$.link.summary", want)).
			Assert(jsonpath.Equal("$.link.isSummarized", true)).End()
	}

	// An extraction that lands during generation must win over a stale write.
	if err := store.UpdateLinkCorpus(ctx, link.ID, "A short teaser.", true); err != nil {
		t.Fatal(err)
	}
	if err := store.SaveLinkSummary(ctx, link, "stale summary"); err != nil {
		t.Fatal(err)
	}
	summarize("")

	// Preserve both edits made during generation and the first real summary.
	link.Annotation = "A new note"
	if _, err := store.UpdateLink(ctx, link); err != nil {
		t.Fatal(err)
	}
	stale := *link
	stale.Annotation = ""
	for _, summary := range []string{"existing summary", "late summary"} {
		if err := store.SaveLinkSummary(ctx, &stale, summary); err != nil {
			t.Fatal(err)
		}
	}
	summarize("existing summary")
	assertEqual(t, restGetLink(t, usr, link.ID, http.StatusOK)["annotation"], link.Annotation)
}

func TestImportPocket(t *testing.T) {
	ctx := context.Background()
	usr, _ := testutil.NewUser(t, ctx)

	csvData := "title,url,time_added,cursor,tags,status\n" +
		"Example,https://example.com,1728576752,1,tag1|tag2,unread\n" +
		"Second,https://second.com,1728576753,2,,unread\n"

	apitest.New("import").
		Handler(testutil.Handler()).
		Intercept(func(req *http.Request) {
			buf := new(bytes.Buffer)
			w := multipart.NewWriter(buf)
			part, _ := w.CreateFormFile("file", "links.csv")
			part.Write([]byte(csvData))
			w.Close()
			req.Body = io.NopCloser(buf)
			req.Header.Set("Content-Type", w.FormDataContentType())
			req.ContentLength = int64(buf.Len())
		}).
		Post("/api/users/import-pocket").
		Header("X-Csrf-Token", testutil.UserCSRF(usr.SessionID)).
		Cookie("session_id", usr.SessionID).
		Expect(t).
		Status(http.StatusOK).
		Assert(jsonpath.Equal("$.imported", float64(2))).
		End()

	apitest.New("list").
		Handler(testutil.Handler()).
		Get("/api/links").
		Cookie("session_id", usr.SessionID).
		Expect(t).
		Status(http.StatusOK).
		Assert(jsonpath.Len("$.links", 2)).
		End()
}

func TestImportPocketVariableFields(t *testing.T) {
	ctx := context.Background()
	usr, _ := testutil.NewUser(t, ctx)

	// Test CSV with variable field counts - some rows missing trailing fields
	csvData := "title,url,time_added,cursor,tags,status\n" +
		"Example,https://example.com,1728576752,1,tag1|tag2,unread\n" +
		"NoTags,https://notags.com,1728576753,2\n" + // Missing tags and status
		"OnlyURL,https://onlyurl.com\n" + // Only URL after title
		"WithStarred,https://starred.com,1728576754,3,starred,unread\n" +
		"PartialFields,https://partial.com,1728576755\n" // Missing cursor, tags, status

	apitest.New("import with variable fields").
		Handler(testutil.Handler()).
		Intercept(func(req *http.Request) {
			buf := new(bytes.Buffer)
			w := multipart.NewWriter(buf)
			part, _ := w.CreateFormFile("file", "links.csv")
			part.Write([]byte(csvData))
			w.Close()
			req.Body = io.NopCloser(buf)
			req.Header.Set("Content-Type", w.FormDataContentType())
			req.ContentLength = int64(buf.Len())
		}).
		Post("/api/users/import-pocket").
		Header("X-Csrf-Token", testutil.UserCSRF(usr.SessionID)).
		Cookie("session_id", usr.SessionID).
		Expect(t).
		Status(http.StatusOK).
		Assert(jsonpath.Equal("$.imported", float64(5))).
		End()

	apitest.New("list imported links").
		Handler(testutil.Handler()).
		Get("/api/links").
		Cookie("session_id", usr.SessionID).
		Expect(t).
		Status(http.StatusOK).
		Assert(jsonpath.Len("$.links", 5)).
		End()
}

func TestCreateLinkCorpusUpdateDoesNotOverwriteConcurrentEdits(t *testing.T) {
	ctx := context.Background()
	h := testutil.Handler()
	usr, _ := testutil.NewUser(t, ctx)
	folder := testutil.NewFolder(t, ctx, usr, "root")

	const (
		targetURL      = "https://corpus-race.example.com/article"
		expectedCorpus = "Diffbot test corpus with uniquecorpustoken."
	)

	started := make(chan struct{})
	release := make(chan struct{})
	var startOnce sync.Once
	var releaseOnce sync.Once
	releaseFetch := func() { releaseOnce.Do(func() { close(release) }) }

	testutil.Analyzer().SetGatherCorpusHook(func(ctx context.Context, url string) (*analyze.Response, error) {
		if url == targetURL {
			startOnce.Do(func() { close(started) })
			<-release
			return &analyze.Response{
				URL:       url,
				Corpus:    expectedCorpus,
				IsArticle: true,
			}, nil
		}
		return &analyze.Response{
			URL:       url,
			Corpus:    "Diffbot test corpus.",
			IsArticle: true,
		}, nil
	})
	t.Cleanup(func() {
		releaseFetch()
		testutil.Analyzer().SetGatherCorpusHook(nil)
	})

	var createResp struct {
		Link model.Link `json:"link"`
	}
	apitest.New("create link").
		Handler(h).
		Post("/api/links").
		Header("X-Csrf-Token", testutil.UserCSRF(usr.SessionID)).
		Cookie("session_id", usr.SessionID).
		JSON(map[string]string{"url": targetURL}).
		Expect(t).
		Status(http.StatusCreated).
		Assert(func(res *http.Response, _ *http.Request) error {
			return json.NewDecoder(res.Body).Decode(&createResp)
		}).
		End()

	linkID := createResp.Link.ID
	if linkID == "" {
		t.Fatal("expected created link ID")
	}

	// Wait until the background corpus goroutine is blocked in GatherCorpus.
	select {
	case <-started:
	case <-time.After(5 * time.Second):
		t.Fatal("timed out waiting for GatherCorpus to start")
	}

	// Update the link while GatherCorpus is still in flight.
	var patchResp struct {
		Link model.Link `json:"link"`
	}
	apitest.New("update link while corpus in flight").
		Handler(h).
		Patch(fmt.Sprintf("/api/links/%s", linkID)).
		Header("X-Csrf-Token", testutil.UserCSRF(usr.SessionID)).
		Cookie("session_id", usr.SessionID).
		JSON(map[string]interface{}{
			"isFavorite": true,
			"folderId":   folder.ID,
			"userTags":   []string{"important", "read-later"},
			"annotation": "My personal note.",
			"title":      "Edited Title",
		}).
		Expect(t).
		Status(http.StatusOK).
		Assert(func(res *http.Response, _ *http.Request) error {
			return json.NewDecoder(res.Body).Decode(&patchResp)
		}).
		End()

	// Release GatherCorpus and poll until the background write lands.
	releaseFetch()

	var got model.Link
	deadline := time.Now().Add(5 * time.Second)
	for time.Now().Before(deadline) {
		var getResp struct {
			Link model.Link `json:"link"`
		}
		apitest.New("poll link for corpus").
			Handler(h).
			Get(fmt.Sprintf("/api/links/%s", linkID)).
			Cookie("session_id", usr.SessionID).
			Expect(t).
			Status(http.StatusOK).
			Assert(func(res *http.Response, _ *http.Request) error {
				return json.NewDecoder(res.Body).Decode(&getResp)
			}).
			End()

		got = getResp.Link
		if got.Corpus == expectedCorpus {
			break
		}
		time.Sleep(10 * time.Millisecond)
	}

	if got.Corpus != expectedCorpus {
		t.Fatalf("corpus was not updated: got %q, want %q", got.Corpus, expectedCorpus)
	}
	if !got.IsArticle {
		t.Errorf("isArticle = false, want true")
	}
	if !got.IsFavorite {
		t.Errorf("isFavorite was overwritten: got false, want true")
	}
	if got.FolderID != folder.ID {
		t.Errorf("folderId was overwritten: got %q, want %q", got.FolderID, folder.ID)
	}
	if got.Annotation != "My personal note." {
		t.Errorf("annotation was overwritten: got %q, want %q", got.Annotation, "My personal note.")
	}
	if !got.IsAnnotated {
		t.Errorf("isAnnotated was overwritten: got false, want true")
	}
	if got.Title != "Edited Title" {
		t.Errorf("title was overwritten: got %q, want %q", got.Title, "Edited Title")
	}
	if len(got.UserTags) != 2 || got.UserTags[0] != "important" || got.UserTags[1] != "read-later" {
		t.Errorf("userTags were overwritten: got %v, want [important read-later]", got.UserTags)
	}
	if !got.UpdatedAt.Truncate(time.Millisecond).Equal(patchResp.Link.UpdatedAt.Truncate(time.Millisecond)) {
		t.Errorf("updatedAt changed by background corpus write: got %v, want %v", got.UpdatedAt, patchResp.Link.UpdatedAt)
	}

	// Verify the links text index picked up the updated corpus.
	apitest.New("search updated corpus").
		Handler(h).
		Get("/api/links").
		Query("search", "uniquecorpustoken").
		Cookie("session_id", usr.SessionID).
		Expect(t).
		Status(http.StatusOK).
		Assert(jsonpath.Len("$.links", 1)).
		Assert(jsonpath.Equal("$.links[0].id", linkID)).
		End()
}

func TestCreateLinkCorpusUpdateAfterDeleteDoesNotRecreate(t *testing.T) {
	ctx := context.Background()
	h := testutil.Handler()
	usr, _ := testutil.NewUser(t, ctx)

	const targetURL = "https://corpus-delete-race.example.com/article"

	started := make(chan struct{})
	release := make(chan struct{})
	var startOnce sync.Once
	var releaseOnce sync.Once
	releaseFetch := func() { releaseOnce.Do(func() { close(release) }) }

	testutil.Analyzer().SetGatherCorpusHook(func(ctx context.Context, url string) (*analyze.Response, error) {
		if url == targetURL {
			startOnce.Do(func() { close(started) })
			<-release
		}
		return &analyze.Response{
			URL:       url,
			Corpus:    "Diffbot test corpus.",
			IsArticle: true,
		}, nil
	})
	t.Cleanup(func() {
		releaseFetch()
		testutil.Analyzer().SetGatherCorpusHook(nil)
	})

	var createResp struct {
		Link model.Link `json:"link"`
	}
	apitest.New("create link").
		Handler(h).
		Post("/api/links").
		Header("X-Csrf-Token", testutil.UserCSRF(usr.SessionID)).
		Cookie("session_id", usr.SessionID).
		JSON(map[string]string{"url": targetURL}).
		Expect(t).
		Status(http.StatusCreated).
		Assert(func(res *http.Response, _ *http.Request) error {
			return json.NewDecoder(res.Body).Decode(&createResp)
		}).
		End()

	linkID := createResp.Link.ID

	select {
	case <-started:
	case <-time.After(5 * time.Second):
		t.Fatal("timed out waiting for GatherCorpus to start")
	}

	apitest.New("delete link while corpus in flight").
		Handler(h).
		Delete(fmt.Sprintf("/api/links/%s", linkID)).
		Header("X-Csrf-Token", testutil.UserCSRF(usr.SessionID)).
		Cookie("session_id", usr.SessionID).
		Expect(t).
		Status(http.StatusOK).
		End()

	releaseFetch()

	// Give the background goroutine a moment to attempt the store update, then
	// verify the deleted link was not recreated.
	time.Sleep(50 * time.Millisecond)

	apitest.New("deleted link stays gone").
		Handler(h).
		Get(fmt.Sprintf("/api/links/%s", linkID)).
		Cookie("session_id", usr.SessionID).
		Expect(t).
		Status(http.StatusNotFound).
		End()
}

// Background extraction can make a non-article eligible. An article label
// alone is not enough to make a short fragment worth summarizing.
func TestCreateLinkCorpusUpdateDeterminesSummaryEligibility(t *testing.T) {
	ctx := context.Background()
	h := testutil.Handler()
	usr, _ := testutil.NewUser(t, ctx)

	const (
		articleURL = "https://summary-reset.example.com/article"
		pageURL    = "https://summary-reset.example.com/page"
	)

	corpus := func(url string) string {
		text := "$ a corpus that starts like a field path " + url
		if url == pageURL {
			text += strings.Repeat("Additional content. ", 110)
		}
		return text
	}
	testutil.Analyzer().SetGatherCorpusHook(func(ctx context.Context, url string) (*analyze.Response, error) {
		return &analyze.Response{
			URL:       url,
			Corpus:    corpus(url),
			IsArticle: url == articleURL,
		}, nil
	})
	t.Cleanup(func() { testutil.Analyzer().SetGatherCorpusHook(nil) })

	for _, tc := range []struct {
		url              string
		wantIsSummarized bool
	}{
		{url: articleURL, wantIsSummarized: true},
		{url: pageURL, wantIsSummarized: false},
	} {
		var createResp struct {
			Link model.Link `json:"link"`
		}
		apitest.New("create link").
			Handler(h).
			Post("/api/links").
			Header("X-Csrf-Token", testutil.UserCSRF(usr.SessionID)).
			Cookie("session_id", usr.SessionID).
			JSON(map[string]string{"url": tc.url}).
			Expect(t).
			Status(http.StatusCreated).
			Assert(func(res *http.Response, _ *http.Request) error {
				return json.NewDecoder(res.Body).Decode(&createResp)
			}).
			End()

		if createResp.Link.IsArticle || !createResp.Link.IsSummarized {
			t.Fatalf("%s: created with isArticle=%v isSummarized=%v, want false, true",
				tc.url, createResp.Link.IsArticle, createResp.Link.IsSummarized)
		}

		wantCorpus := corpus(tc.url)
		var got model.Link
		deadline := time.Now().Add(5 * time.Second)
		for time.Now().Before(deadline) {
			var getResp struct {
				Link model.Link `json:"link"`
			}
			apitest.New("poll link for corpus").
				Handler(h).
				Get(fmt.Sprintf("/api/links/%s", createResp.Link.ID)).
				Cookie("session_id", usr.SessionID).
				Expect(t).
				Status(http.StatusOK).
				Assert(func(res *http.Response, _ *http.Request) error {
					return json.NewDecoder(res.Body).Decode(&getResp)
				}).
				End()

			got = getResp.Link
			if got.Corpus == wantCorpus {
				break
			}
			time.Sleep(10 * time.Millisecond)
		}

		if got.Corpus != wantCorpus {
			t.Fatalf("%s: corpus = %q, want %q", tc.url, got.Corpus, wantCorpus)
		}
		if got.IsArticle != (tc.url == articleURL) || got.IsSummarized != tc.wantIsSummarized {
			t.Errorf("%s: isArticle=%v isSummarized=%v, want isSummarized=%v",
				tc.url, got.IsArticle, got.IsSummarized, tc.wantIsSummarized)
		}
	}
}

// When a provider read the page that the save could not, the link takes the
// provider's details, except where the user has edited them in the meantime.
func TestCreateLinkCorpusFromProviderRefreshesDetails(t *testing.T) {
	ctx := context.Background()
	h := testutil.Handler()
	usr, _ := testutil.NewUser(t, ctx)

	const (
		untouchedURL = "https://details-refresh.example.com/untouched"
		editedURL    = "https://details-refresh.example.com/edited"
		localURL     = "https://details-refresh.example.com/local"
	)

	release := make(chan struct{})
	var releaseOnce sync.Once
	releaseFetch := func() { releaseOnce.Do(func() { close(release) }) }

	testutil.Analyzer().SetGatherCorpusHook(func(ctx context.Context, url string) (*analyze.Response, error) {
		<-release
		return &analyze.Response{
			URL:          url,
			Corpus:       "<p>Provider corpus.</p>",
			IsArticle:    true,
			FromProvider: url != localURL,
			Title:        "$ Provider Title",
			Description:  "Provider description.",
			Image:        "https://details-refresh.example.com/provider.png",
			Site:         "Provider Site",
			// No favicon: the saved one stays.
		}, nil
	})
	t.Cleanup(func() {
		releaseFetch()
		testutil.Analyzer().SetGatherCorpusHook(nil)
	})

	create := func(url string) string {
		var resp struct {
			Link model.Link `json:"link"`
		}
		apitest.New("create link").
			Handler(h).
			Post("/api/links").
			Header("X-Csrf-Token", testutil.UserCSRF(usr.SessionID)).
			Cookie("session_id", usr.SessionID).
			JSON(map[string]string{"url": url}).
			Expect(t).
			Status(http.StatusCreated).
			Assert(func(res *http.Response, _ *http.Request) error {
				return json.NewDecoder(res.Body).Decode(&resp)
			}).
			End()
		return resp.Link.ID
	}
	get := func(id string) model.Link {
		var resp struct {
			Link model.Link `json:"link"`
		}
		apitest.New("get link").
			Handler(h).
			Get(fmt.Sprintf("/api/links/%s", id)).
			Cookie("session_id", usr.SessionID).
			Expect(t).
			Status(http.StatusOK).
			Assert(func(res *http.Response, _ *http.Request) error {
				return json.NewDecoder(res.Body).Decode(&resp)
			}).
			End()
		return resp.Link
	}

	untouchedID, editedID, localID := create(untouchedURL), create(editedURL), create(localURL)

	// The user renames one link while its corpus is still being gathered.
	apitest.New("edit title").
		Handler(h).
		Patch(fmt.Sprintf("/api/links/%s", editedID)).
		Header("X-Csrf-Token", testutil.UserCSRF(usr.SessionID)).
		Cookie("session_id", usr.SessionID).
		JSON(map[string]string{"title": "My Title"}).
		Expect(t).
		Status(http.StatusOK).
		End()

	releaseFetch()

	waitFor := func(id string, done func(model.Link) bool) model.Link {
		var l model.Link
		for deadline := time.Now().Add(5 * time.Second); time.Now().Before(deadline); time.Sleep(10 * time.Millisecond) {
			if l = get(id); done(l) {
				break
			}
		}
		return l
	}
	refreshed := func(l model.Link) bool { return l.Description == "Provider description." }
	corpusIn := func(l model.Link) bool { return l.Corpus == "<p>Provider corpus.</p>" }

	// TestClient.Do saves every link as "Testing", "It's only a test.",
	// placeholder image and favicon, site "testing.com".
	got := waitFor(untouchedID, refreshed)
	if got.Title != "$ Provider Title" || got.Description != "Provider description." ||
		got.Image != "https://details-refresh.example.com/provider.png" || got.Site != "Provider Site" ||
		got.Favicon != "https://via.placeholder.com/16" {
		t.Errorf("untouched link: %+v", got)
	}

	got = waitFor(editedID, refreshed)
	if got.Title != "My Title" || got.Description != "Provider description." || got.Site != "Provider Site" {
		t.Errorf("edited link: title %q, description %q, site %q", got.Title, got.Description, got.Site)
	}

	// Not from a provider (Diffbot without EXTRACTION_PROVIDER, or a
	// good local result): details stay as saved.
	got = waitFor(localID, corpusIn)
	if !corpusIn(got) || got.Title != "Testing" || got.Description != "It's only a test." || got.Site != "testing.com" {
		t.Errorf("local link: corpus %q, title %q, description %q, site %q", got.Corpus, got.Title, got.Description, got.Site)
	}
}
