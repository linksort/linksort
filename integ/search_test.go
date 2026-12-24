package integ_test

import (
	"context"
	"fmt"
	"net/http"
	"reflect"
	"slices"
	"strconv"
	"strings"
	"testing"
	"time"

	"github.com/steinfletcher/apitest"
	"go.mongodb.org/mongo-driver/bson"
	"go.mongodb.org/mongo-driver/bson/primitive"
	"go.mongodb.org/mongo-driver/mongo/options"

	"github.com/linksort/linksort/db"
	"github.com/linksort/linksort/model"
	"github.com/linksort/linksort/random"
	"github.com/linksort/linksort/testutil"
)

// saveLinks saves links for the user, each newer than the one before it.
// Links without a URL get a unique one that no query matches.
func saveLinks(t *testing.T, ctx context.Context, u *model.User, links ...model.Link) {
	t.Helper()

	store := db.NewLinkStore(testutil.Mongo())
	start := time.Now().Add(-24 * time.Hour)

	for i := range links {
		l := links[i]
		l.UserID = u.ID
		l.CreatedAt = start.Add(time.Duration(i) * time.Second)
		l.UpdatedAt = l.CreatedAt
		l.IsAnnotated = l.HasAnnotations()

		if l.URL == "" {
			l.URL = fmt.Sprintf("https://%s.example/", random.String(12))
		}

		if _, err := store.CreateLink(ctx, &l); err != nil {
			t.Fatal(err)
		}
	}
}

// searchTitles runs a search through the API and returns the titles of the
// links it lists. Params are pairs of further query parameters.
func searchTitles(t *testing.T, u *model.User, query string, params ...string) []string {
	t.Helper()

	req := apitest.New().
		Handler(testutil.Handler()).
		Get("/api/links").
		Query("search", query).
		Cookie("session_id", u.SessionID)
	for i := 0; i < len(params); i += 2 {
		req = req.Query(params[i], params[i+1])
	}

	var body struct {
		Links []struct {
			Title string `json:"title"`
		} `json:"links"`
	}

	req.Expect(t).Status(http.StatusOK).End().JSON(&body)

	if body.Links == nil {
		t.Errorf("search %q: links is null, want a list", query)
	}

	titles := make([]string, len(body.Links))
	for i, l := range body.Links {
		titles[i] = l.Title
	}

	return titles
}

func TestSearchRanking(t *testing.T) {
	ctx := context.Background()
	usr, _ := testutil.NewUser(t, ctx)

	saveLinks(t, ctx, usr,
		model.Link{Title: "Paper Lanterns", Description: "Folding and lighting them."},
		model.Link{Title: "A garden diary", Corpus: "<p>" + strings.Repeat("lanterns and more lanterns ", 200) + "</p>"},
		model.Link{Title: "Harbor Observatory Opening Hours", Site: "Harborside", URL: "https://www.harborside.com/visit/hours"},
		model.Link{Title: "Tuning a Cedar Canoe", Site: "The Tide Pool", URL: "https://www.tidepool.com/essays/canoe"},
		model.Link{Title: "Knots for Small Boats", Site: "tidepool.com", URL: "https://m.tidepool.com/essays/knots"},
		model.Link{Title: "Why tide tables drift", Site: "Almanac", URL: "https://almanac.example/tables"},
		model.Link{Title: "Canoe rental prices", Site: "Riverbend", URL: "https://riverbend.example/rental"},
		model.Link{Title: "Quiet kitchens", URL: "https://kitchens.example/quiet/?room=2"},
		model.Link{Title: "First video", URL: "https://www.youtube.com/watch?v=aaaaaaaaaaa"},
		model.Link{Title: "Second video", URL: "https://www.youtube.com/watch?v=bbbbbbbbbbb"},
		model.Link{Title: "Only a note", Annotation: "ask about the marzipan recipe"},
		model.Link{Title: "Only a highlight", Highlights: model.HighlightList{{ID: "h1", Exact: "a turquoise door"}}},
		model.Link{Title: "Only an article", Corpus: "<p>The velocipede leaned on the wall.</p>"},
		model.Link{Title: "All three words", Corpus: "<p>Copper wire, a walnut box and beeswax.</p>"},
		model.Link{Title: "Just copper", Corpus: "<p>" + strings.Repeat("copper ", 50) + "</p>"},
		model.Link{Title: "Just walnut", Corpus: "<p>" + strings.Repeat("walnut ", 50) + "</p>"},
		model.Link{Title: "Saving 20% on rye flour"},
		model.Link{Title: "Crème brûlée without a torch"},
	)

	first := []struct {
		name  string
		query string
		want  []string
	}{
		{"exact title before an article that repeats a word", "paper lanterns", []string{"Paper Lanterns"}},
		{"two title words", "observatory hours", []string{"Harbor Observatory Opening Hours"}},
		{"unfinished last word", "harbor observ", []string{"Harbor Observatory Opening Hours"}},
		{"one typo", "harbor obsrvatory", []string{"Harbor Observatory Opening Hours"}},
		{"title word and site name", "canoe tide pool", []string{"Tuning a Cedar Canoe"}},
		{"all three body words before links with one", "copper walnut beeswax", []string{"All three words"}},
		{"accents", "creme brulee", []string{"Crème brûlée without a torch"}},
		{"percent sign", "20% on rye", []string{"Saving 20% on rye flour"}},
		{"site name", "tide pool", []string{"Tuning a Cedar Canoe", "Knots for Small Boats"}},
		{"site name with the", "the tide pool", []string{"Tuning a Cedar Canoe", "Knots for Small Boats"}},
		{"host without .com", "tidepool", []string{"Knots for Small Boats", "Tuning a Cedar Canoe"}},
		{"host", "tidepool.com", []string{"Knots for Small Boats", "Tuning a Cedar Canoe"}},
	}
	for _, tt := range first {
		t.Run(tt.name, func(t *testing.T) {
			got := searchTitles(t, usr, tt.query)
			if len(got) < len(tt.want) || !slices.Equal(got[:len(tt.want)], tt.want) {
				t.Errorf("search %q starts with %q, want %q", tt.query, got, tt.want)
			}
		})
	}

	exactly := []struct {
		name  string
		query string
		want  []string
	}{
		{"pasted URL", "https://kitchens.example/quiet/?room=2", []string{"Quiet kitchens"}},
		{"pasted URL with utm parameters", "http://www.kitchens.example/quiet?utm_source=mail&room=2&utm_medium=x#top", []string{"Quiet kitchens"}},
		{"one of two videos", "https://www.youtube.com/watch?v=aaaaaaaaaaa", []string{"First video"}},
		{"the other video, with utm", "https://youtube.com/watch?v=bbbbbbbbbbb&utm_source=share", []string{"Second video"}},
		{"word in a note", "marzipan", []string{"Only a note"}},
		{"word in a highlight", "turquoise", []string{"Only a highlight"}},
		{"word in an article", "velocipede", []string{"Only an article"}},
		{"quoted phrase", `"walnut box"`, []string{"All three words"}},
		{"quoted phrase that does not occur", `"box walnut"`, []string{}},
		{"excluded word", "copper -walnut", []string{"Just copper"}},
		{"percent sign alone", "%", []string{}},
		{"regular expression", ".*", []string{}},
		{"unbalanced regular expression", "marzipan(.*[", []string{"Only a note"}},
		{"backslash", `marzipan\`, []string{"Only a note"}},
		{"only spaces", "   ", []string{}},
		{"no match", "xylophone", []string{}},
	}
	for _, tt := range exactly {
		t.Run(tt.name, func(t *testing.T) {
			if got := searchTitles(t, usr, tt.query); !slices.Equal(got, tt.want) {
				t.Errorf("search %q lists %q, want %q", tt.query, got, tt.want)
			}
		})
	}

	t.Run("an empty query lists everything, newest first", func(t *testing.T) {
		got := searchTitles(t, usr, "", "size", "100")
		if len(got) != 18 || got[0] != "Crème brûlée without a torch" {
			t.Errorf("got %d links: %q", len(got), got)
		}
	})
}

// TestSearchFilters checks that every filter also holds for every way in
// which a search finds links: by title, all words, typo and any word.
func TestSearchFilters(t *testing.T) {
	ctx := context.Background()
	usr, _ := testutil.NewUser(t, ctx)
	other, _ := testutil.NewUser(t, ctx)

	const folderID = "7d3f9a52-0c1e-4b86-a7c4-5e2d8f6b1a90"

	filters := []struct {
		name         string
		param, value string
		apply        func(*model.Link)
	}{
		{"folder", "folder", folderID, func(l *model.Link) { l.FolderID = folderID }},
		{"tag", "tag", "Hobbies/Crafts", func(l *model.Link) { l.TagPaths = model.JSONStringArray{"Hobbies/Crafts"} }},
		{"user tag", "usertag", "weekend", func(l *model.Link) { l.UserTags = model.JSONStringArray{"weekend"} }},
		{"favorite", "favorite", "1", func(l *model.Link) { l.IsFavorite = true }},
		{"annotated", "annotated", "1", func(l *model.Link) { l.Annotation = "a note" }},
	}

	// Four links per filter, one for each way to be found, and the same four
	// outside every filter and for another user.
	group := func(name string, apply func(*model.Link)) []model.Link {
		links := []model.Link{
			{Title: name + " in title: Paper Lanterns"},
			{Title: name + " in article", Corpus: "<p>lanterns of paper</p>"},
			{Title: name + " typo: papr lanterns"},
			{Title: name + " one word", Corpus: "<p>lanterns</p>"},
		}
		for i := range links {
			apply(&links[i])
		}

		return links
	}

	var links []model.Link
	for _, f := range filters {
		links = append(links, group(f.name, f.apply)...)
	}

	links = append(links, group("unfiltered", func(*model.Link) {})...)
	saveLinks(t, ctx, usr, links...)
	saveLinks(t, ctx, other, group("other user", func(l *model.Link) {
		for _, f := range filters {
			f.apply(l)
		}
	})...)

	for _, f := range filters {
		t.Run(f.name, func(t *testing.T) {
			want := []string{
				f.name + " in title: Paper Lanterns",
				f.name + " in article",
				f.name + " typo: papr lanterns",
				f.name + " one word",
			}
			if got := searchTitles(t, usr, "paper lanterns", f.param, f.value); !slices.Equal(got, want) {
				t.Errorf("got %q, want %q", got, want)
			}
		})
	}

	t.Run("another user", func(t *testing.T) {
		queries := []string{"paper lanterns", "papr lanternz", `"lanterns"`, "other user"}
		for _, query := range queries {
			for _, title := range searchTitles(t, usr, query, "size", "100") {
				if strings.HasPrefix(title, "other user") {
					t.Errorf("search %q lists another user's link %q", query, title)
				}
			}
		}
	})

	t.Run("a pasted URL", func(t *testing.T) {
		const url = "https://lanterns.example/shared"
		saveLinks(t, ctx, other, model.Link{Title: "other user's page", URL: url})

		if got := searchTitles(t, usr, url); slices.Contains(got, "other user's page") {
			t.Errorf("lists another user's link: %q", got)
		}

		saveLinks(t, ctx, usr, model.Link{Title: "my page", URL: url})

		if got := searchTitles(t, usr, url); !slices.Equal(got, []string{"my page"}) {
			t.Errorf("got %q", got)
		}

		if got := searchTitles(t, usr, url, "favorite", "1"); slices.Contains(got, "my page") {
			t.Errorf("lists a link outside the filter: %q", got)
		}
	})
}

func TestSearchPages(t *testing.T) {
	ctx := context.Background()
	usr, _ := testutil.NewUser(t, ctx)

	// Results from every step: 20 titles, then 25 articles with both words.
	var links []model.Link
	for i := range 20 {
		links = append(links, model.Link{Title: fmt.Sprintf("Cedar kettle %d", i)})
	}

	for i := range 25 {
		links = append(links, model.Link{Title: fmt.Sprintf("Article %d", i), Corpus: "<p>a kettle of cedar</p>"})
	}

	saveLinks(t, ctx, usr, links...)

	want := searchTitles(t, usr, "cedar kettle", "size", "100")
	if len(want) != len(links) {
		t.Fatalf("got %d results, want %d", len(want), len(links))
	}

	if want[0] != "Cedar kettle 19" || want[20] != "Article 24" {
		t.Errorf("equal results are not listed newest first: %q", want)
	}

	for _, size := range []int{18, 7} {
		var got []string
		for page := range 3 {
			got = append(got, searchTitles(t, usr, "cedar kettle",
				"page", strconv.Itoa(page), "size", strconv.Itoa(size))...)
		}

		if end := min(3*size, len(want)); !slices.Equal(got, want[:end]) {
			t.Errorf("pages of %d: got %q, want %q", size, got, want[:end])
		}
	}

	for _, page := range []string{"3", "1000000", "1024819115206086200"} {
		if got := searchTitles(t, usr, "cedar kettle", "page", page); len(got) != 0 {
			t.Errorf("page %s lists %q, want nothing", page, got)
		}
	}
}

// TestSearchThroughMCP checks that MCP clients get the same order as the API.
func TestSearchThroughMCP(t *testing.T) {
	ctx := context.Background()
	usr, _ := testutil.NewUser(t, ctx)

	saveLinks(t, ctx, usr,
		model.Link{Title: "Paper Lanterns"},
		model.Link{Title: "A garden diary", Corpus: "<p>" + strings.Repeat("lanterns ", 100) + "paper</p>"},
		model.Link{Title: "Lanterns made of paper"},
	)

	want := []string{"Paper Lanterns", "Lanterns made of paper", "A garden diary"}
	if got := searchTitles(t, usr, "paper lanterns"); !slices.Equal(got, want) {
		t.Fatalf("API: got %q, want %q", got, want)
	}

	res := toolJSON(t, usr, "get_links", obj{"search": "paper lanterns"})

	var got []string
	for _, l := range res["links"].([]interface{}) {
		got = append(got, l.(obj)["title"].(string))
	}

	if !slices.Equal(got, want) {
		t.Errorf("MCP: got %q, want %q", got, want)
	}
}

// TestSearchReadsTitlesFromIndex checks that ranking titles does not load
// the links, which hold the article text.
func TestSearchReadsTitlesFromIndex(t *testing.T) {
	ctx := context.Background()
	usr, _ := testutil.NewUser(t, ctx)

	var links []model.Link
	for i := range 30 {
		links = append(links, model.Link{Title: fmt.Sprintf("Kettle %d", i)})
	}

	saveLinks(t, ctx, usr, links...)

	// The read in LinkStore.getSearchRows.
	var plan bson.M

	err := testutil.Mongo().Database("test").RunCommand(ctx, bson.D{
		primitive.E{Key: "explain", Value: bson.D{
			primitive.E{Key: "find", Value: "links"},
			primitive.E{Key: "filter", Value: bson.M{"userid": usr.ID}},
			primitive.E{Key: "projection", Value: bson.M{"_id": 1, "createdat": 1, "title": 1, "site": 1, "url": 1}},
		}},
		primitive.E{Key: "verbosity", Value: "executionStats"},
	}, options.RunCmd()).Decode(&plan)
	if err != nil {
		t.Fatal(err)
	}

	if winner := fmt.Sprint(plan["queryPlanner"].(bson.M)["winningPlan"]); !strings.Contains(winner, db.LinkSearchIndexName) {
		t.Errorf("plan does not use %s: %s", db.LinkSearchIndexName, winner)
	}

	stats := plan["executionStats"].(bson.M)
	if stats["totalDocsExamined"] != int32(0) || stats["nReturned"] != int32(30) {
		t.Errorf("examined %v documents for %v links, want 0 for 30", stats["totalDocsExamined"], stats["nReturned"])
	}
}

func TestSetupIndexesTwiceChangesNothing(t *testing.T) {
	ctx := context.Background()
	client := testutil.Mongo()
	col := client.Database("test").Collection("links")

	if err := db.SetupIndexes(ctx, client); err != nil {
		t.Fatal(err)
	}

	// $indexStats counts from when an index was built, so a rebuild shows
	// even if the definition is the same.
	builtAt := func() map[string]interface{} {
		cur, err := col.Aggregate(ctx, bson.A{bson.M{"$indexStats": bson.M{}}})
		if err != nil {
			t.Fatal(err)
		}

		var stats []bson.M
		if err := cur.All(ctx, &stats); err != nil {
			t.Fatal(err)
		}

		built := make(map[string]interface{})
		for _, s := range stats {
			built[s["name"].(string)] = s["accesses"].(bson.M)["since"]
		}

		return built
	}

	specs, built := listIndexes(t, ctx, col), builtAt()
	for _, name := range []string{db.LinkTextIndexName, db.LinkSearchIndexName} {
		if built[name] == nil {
			t.Fatalf("index %s is missing: %v", name, built)
		}
	}

	if err := db.SetupIndexes(ctx, client); err != nil {
		t.Fatal(err)
	}

	if got := listIndexes(t, ctx, col); !reflect.DeepEqual(got, specs) {
		t.Errorf("the second run changed the indexes from %v to %v", specs, got)
	}

	if got := builtAt(); !reflect.DeepEqual(got, built) {
		t.Errorf("the second run rebuilt an index: %v, then %v", built, got)
	}
}
