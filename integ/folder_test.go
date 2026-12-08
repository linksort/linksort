package integ_test

import (
	"context"
	"fmt"
	"io"
	"net/http"
	"sync"
	"testing"

	"github.com/icrowley/fake"
	"github.com/steinfletcher/apitest"
	jsonpath "github.com/steinfletcher/apitest-jsonpath"

	"github.com/linksort/linksort/analyze"
	"github.com/linksort/linksort/controller"
	"github.com/linksort/linksort/db"
	"github.com/linksort/linksort/errors"
	"github.com/linksort/linksort/handler/folder"
	"github.com/linksort/linksort/handler/link"
	"github.com/linksort/linksort/model"
	"github.com/linksort/linksort/testutil"
)

func TestCreateFolder(t *testing.T) {
	ctx := context.Background()
	usr1, _ := testutil.NewUser(t, ctx)
	limitUser, _ := testutil.NewUser(t, ctx)

	for i := 0; i < 99; i++ {
		testutil.NewFolder(t, ctx, limitUser, "")
	}

	tests := []struct {
		Name           string
		GivenSessionID string
		GivenBody      map[string]string
		ExpectStatus   int
		ExpectBody     string
	}{
		{
			Name:           "success",
			GivenSessionID: usr1.SessionID,
			GivenBody: map[string]string{
				"name": "my new folder",
			},
			ExpectStatus: http.StatusCreated,
		},
		{
			Name:           "name too long",
			GivenSessionID: usr1.SessionID,
			GivenBody: map[string]string{
				"name": fake.CharactersN(129),
			},
			ExpectStatus: http.StatusBadRequest,
			ExpectBody:   `{"name":"This field must be less than 128 characters long."}`,
		},
		{
			Name:           "folder limit reached",
			GivenSessionID: limitUser.SessionID,
			GivenBody: map[string]string{
				"name": "too-many",
			},
			ExpectStatus: http.StatusBadRequest,
			ExpectBody:   `{"message": "You have reached the folder limit of 100 folders."}`,
		},
	}

	for _, tcase := range tests {
		t.Run(tcase.Name, func(t *testing.T) {
			tt := apitest.New(tcase.Name).
				Handler(testutil.Handler()).
				Post("/api/folders").
				Header("X-Csrf-Token", testutil.UserCSRF(tcase.GivenSessionID)).
				JSON(tcase.GivenBody).
				Cookie("session_id", tcase.GivenSessionID).
				Expect(t).
				Status(tcase.ExpectStatus)

			if tcase.ExpectStatus < http.StatusBadRequest {
				tt.Assert(jsonpath.Equal(
					"$.user.folderTree.name",
					"root"))
				tt.Assert(jsonpath.Equal(
					"$.user.folderTree.id",
					"root"))
				tt.Assert(jsonpath.Equal(
					"$.user.folderTree.children[0].name",
					tcase.GivenBody["name"]))
			} else {
				tt.Body(tcase.ExpectBody)
			}

			tt.End()
		})
	}
}

func TestUpdateFolder(t *testing.T) {
	ctx := context.Background()
	usr1, _ := testutil.NewUser(t, ctx)
	folder1 := testutil.NewFolder(t, ctx, usr1, "")
	folder2 := testutil.NewFolder(t, ctx, usr1, "")
	folder3 := testutil.NewFolder(t, ctx, usr1, folder2.ID)

	tests := []struct {
		Name           string
		GivenSessionID string
		GivenFolderID  string
		GivenBody      map[string]string
		ExpectStatus   int
		ExpectBody     string
	}{
		{
			Name:           "rename folder",
			GivenSessionID: usr1.SessionID,
			GivenFolderID:  folder1.ID,
			GivenBody: map[string]string{
				"name": "my-new-name",
			},
			ExpectStatus: http.StatusOK,
		},
		{
			Name:           "move folder",
			GivenSessionID: usr1.SessionID,
			GivenFolderID:  folder3.ID,
			GivenBody: map[string]string{
				"name":     "my-moved-folder",
				"parentId": folder1.ID,
			},
			ExpectStatus: http.StatusOK,
		},
		{
			Name:           "move folder to root",
			GivenSessionID: usr1.SessionID,
			GivenFolderID:  folder3.ID,
			GivenBody: map[string]string{
				"name":     "my-folder-moved-to-root",
				"parentId": "root",
			},
			ExpectStatus: http.StatusOK,
		},
		{
			Name:           "move folder to nowhere",
			GivenSessionID: usr1.SessionID,
			GivenFolderID:  folder3.ID,
			GivenBody: map[string]string{
				"name":     "nothing-name",
				"parentId": "nowhere",
			},
			ExpectStatus: http.StatusBadRequest,
			ExpectBody:   `{"parentId": "This is not valid."}`,
		},
		{
			Name:           "move non-existent folder",
			GivenSessionID: usr1.SessionID,
			GivenFolderID:  "nothing",
			GivenBody: map[string]string{
				"name":     "nothing",
				"parentId": "root",
			},
			ExpectStatus: http.StatusBadRequest,
			ExpectBody:   `{"message": "The given folder was not found."}`,
		},
		{
			Name:           "missing name param",
			GivenSessionID: usr1.SessionID,
			GivenFolderID:  folder2.ID,
			GivenBody: map[string]string{
				"parentId": "root",
			},
			ExpectStatus: http.StatusBadRequest,
			ExpectBody:   `{"name": "This field is required."}`,
		},
	}

	for _, tcase := range tests {
		t.Run(tcase.Name, func(t *testing.T) {
			tt := apitest.New(tcase.Name).
				Handler(testutil.Handler()).
				Patch(fmt.Sprintf("/api/folders/%s", tcase.GivenFolderID)).
				Header("X-Csrf-Token", testutil.UserCSRF(tcase.GivenSessionID)).
				JSON(tcase.GivenBody).
				Cookie("session_id", tcase.GivenSessionID).
				Expect(t).
				Status(tcase.ExpectStatus)

			if tcase.ExpectStatus < http.StatusBadRequest {
				// TODO: Actaully check stuff.
			} else {
				tt.Body(tcase.ExpectBody)
			}

			tt.End()
		})
	}
}

func TestDeleteFolder(t *testing.T) {
	ctx := context.Background()
	usr1, _ := testutil.NewUser(t, ctx)
	folder1 := testutil.NewFolder(t, ctx, usr1, "")
	folder2 := testutil.NewFolder(t, ctx, usr1, "")
	_ = testutil.NewFolder(t, ctx, usr1, folder2.ID)

	tests := []struct {
		Name           string
		GivenSessionID string
		GivenFolderID  string
		GivenBody      map[string]string
		ExpectStatus   int
		ExpectBody     string
	}{
		{
			Name:           "delete folder",
			GivenSessionID: usr1.SessionID,
			GivenFolderID:  folder1.ID,
			ExpectStatus:   http.StatusOK,
		},
		{
			Name:           "delete folder with children",
			GivenSessionID: usr1.SessionID,
			GivenFolderID:  folder2.ID,
			ExpectStatus:   http.StatusOK,
		},
		{
			Name:           "delete root folder",
			GivenSessionID: usr1.SessionID,
			GivenFolderID:  "root",
			ExpectStatus:   http.StatusBadRequest,
		},
		{
			Name:           "bad id",
			GivenSessionID: usr1.SessionID,
			GivenFolderID:  "blurg",
			ExpectStatus:   http.StatusBadRequest,
		},
	}

	for _, tcase := range tests {
		t.Run(tcase.Name, func(t *testing.T) {
			tt := apitest.New(tcase.Name).
				Handler(testutil.Handler()).
				Delete(fmt.Sprintf("/api/folders/%s", tcase.GivenFolderID)).
				Header("X-Csrf-Token", testutil.UserCSRF(tcase.GivenSessionID)).
				Cookie("session_id", tcase.GivenSessionID).
				Expect(t)

			if tcase.ExpectStatus < http.StatusBadRequest {
				// TODO: Actaully check stuff.
			} else {
				tt.Body(tcase.ExpectBody)
			}

			tt.End()
		})
	}
}

// folderRequest sends one folder API request and returns its status and body.
// It makes no assertions so that it can be called from many goroutines.
func folderRequest(t *testing.T, sessionID, method, path string, body map[string]string) (int, string) {
	req := apitest.New().
		Handler(testutil.Handler()).
		Method(method).
		URL(path).
		Header("X-Csrf-Token", testutil.UserCSRF(sessionID)).
		Cookie("session_id", sessionID)
	if body != nil {
		req = req.JSON(body)
	}

	res := req.Expect(t).End().Response
	b, _ := io.ReadAll(res.Body)

	return res.StatusCode, string(b)
}

// runConcurrently starts every fn at the same time and waits for all of them.
func runConcurrently(fns ...func()) {
	var wg sync.WaitGroup
	start := make(chan struct{})

	for _, fn := range fns {
		wg.Add(1)
		go func(fn func()) {
			defer wg.Done()
			<-start
			fn()
		}(fn)
	}

	close(start)
	wg.Wait()
}

func TestCreateFolderConcurrent(t *testing.T) {
	ctx := context.Background()
	usr, _ := testutil.NewUser(t, ctx)

	const n = 20
	statuses := make([]int, n)
	bodies := make([]string, n)
	fns := make([]func(), n)
	for i := range fns {
		i := i
		fns[i] = func() {
			statuses[i], bodies[i] = folderRequest(t, usr.SessionID,
				http.MethodPost, "/api/folders",
				map[string]string{"name": fmt.Sprintf("concurrent-%d", i)})
		}
	}

	runConcurrently(fns...)

	stored := testutil.GetUser(t, ctx, usr.Email).FolderTree
	for i := 0; i < n; i++ {
		name := fmt.Sprintf("concurrent-%d", i)
		if statuses[i] != http.StatusCreated {
			t.Errorf("create %q: got status %d, want %d: %s",
				name, statuses[i], http.StatusCreated, bodies[i])

			continue
		}

		if stored.FindByName(name) == nil {
			t.Errorf("create %q reported success but the folder is not stored", name)
		}
	}

	if got := stored.Count(); got != n+1 {
		t.Errorf("stored folder count: got %d want %d (including root)", got, n+1)
	}
}

func TestFolderConcurrentMutations(t *testing.T) {
	ctx := context.Background()
	usr, _ := testutil.NewUser(t, ctx)

	// Each kind of operation touches its own folders, so the final tree is
	// the same whatever order the requests are applied in.
	const n = 5
	toRename := make([]*model.Folder, n)
	toDelete := make([]*model.Folder, n)
	for i := 0; i < n; i++ {
		toRename[i] = testutil.NewFolder(t, ctx, usr, "")
		toDelete[i] = testutil.NewFolder(t, ctx, usr, "")
	}
	usr = testutil.GetUser(t, ctx, usr.Email)

	type result struct {
		desc   string
		want   int
		status int
		body   string
	}
	results := make([]*result, 0, 3*n)
	fns := make([]func(), 0, 3*n)
	add := func(desc, method, path string, body map[string]string, want int) {
		r := &result{desc: desc, want: want}
		results = append(results, r)
		fns = append(fns, func() {
			r.status, r.body = folderRequest(t, usr.SessionID, method, path, body)
		})
	}

	for i := 0; i < n; i++ {
		add(fmt.Sprintf("create created-%d", i), http.MethodPost, "/api/folders",
			map[string]string{"name": fmt.Sprintf("created-%d", i)}, http.StatusCreated)
		add(fmt.Sprintf("rename %s", toRename[i].ID), http.MethodPatch,
			fmt.Sprintf("/api/folders/%s", toRename[i].ID),
			map[string]string{"name": fmt.Sprintf("renamed-%d", i)}, http.StatusOK)
		add(fmt.Sprintf("delete %s", toDelete[i].ID), http.MethodDelete,
			fmt.Sprintf("/api/folders/%s", toDelete[i].ID), nil, http.StatusOK)
	}

	runConcurrently(fns...)

	for _, r := range results {
		if r.status != r.want {
			t.Errorf("%s: got status %d want %d: %s", r.desc, r.status, r.want, r.body)
		}
	}

	stored := testutil.GetUser(t, ctx, usr.Email).FolderTree
	for i := 0; i < n; i++ {
		if stored.FindByName(fmt.Sprintf("created-%d", i)) == nil {
			t.Errorf("folder created-%d is missing", i)
		}

		if f := stored.BFS(toRename[i].ID); f == nil {
			t.Errorf("renamed folder %s is missing", toRename[i].ID)
		} else if want := fmt.Sprintf("renamed-%d", i); f.Name != want {
			t.Errorf("folder %s: got name %q want %q", f.ID, f.Name, want)
		}

		if stored.BFS(toDelete[i].ID) != nil {
			t.Errorf("deleted folder %s is still stored", toDelete[i].ID)
		}
	}

	if got := stored.Count(); got != 2*n+1 {
		t.Errorf("stored folder count: got %d want %d (including root)", got, 2*n+1)
	}
}

// TestFolderThenLinkWithSharedUser mirrors the assistant, which passes one
// *model.User to every tool call in a conversation turn: folder changes must
// be visible to later link updates even though the caller's user is stale.
func TestFolderThenLinkWithSharedUser(t *testing.T) {
	ctx := context.Background()
	usr, _ := testutil.NewUser(t, ctx)
	linkID := testutil.NewLink(t, ctx, usr).ID
	existing := testutil.NewFolder(t, ctx, usr, "")
	u := testutil.GetUser(t, ctx, usr.Email)

	m := testutil.Mongo()
	txn := db.NewTxnClient(m)
	userStore := db.NewUserStore(m)
	folderC := &controller.Folder{Store: userStore, Transactor: txn}
	linkC := &controller.Link{
		Store:      db.NewLinkStore(m),
		UserStore:  userStore,
		Analyzer:   analyze.NewTestClient(),
		Transactor: txn,
	}

	t.Run("create folder then move link into it", func(t *testing.T) {
		fresh, err := folderC.CreateFolder(ctx, u, &folder.CreateFolderRequest{Name: "new-folder"})
		if err != nil {
			t.Fatal(err)
		}

		id := fresh.FolderTree.FindByName("new-folder").ID
		if _, _, err := linkC.UpdateLink(ctx, u, &link.UpdateLinkRequest{
			ID:       linkID,
			FolderID: &id,
		}); err != nil {
			t.Fatalf("moving link into the new folder: %v", err)
		}
	})

	t.Run("delete folder then move link into it", func(t *testing.T) {
		if _, err := folderC.DeleteFolder(ctx, u, existing.ID); err != nil {
			t.Fatal(err)
		}

		_, _, err := linkC.UpdateLink(ctx, u, &link.UpdateLinkRequest{
			ID:       linkID,
			FolderID: &existing.ID,
		})

		var e *errors.Error
		if !errors.As(err, &e) || e.Status() != http.StatusBadRequest ||
			e.Message()["folderId"] != "This folder does not exist." {
			t.Fatalf("moving link into a deleted folder: got %v, want 400 folder does not exist", err)
		}
	})
}
