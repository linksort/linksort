package db

import (
	"slices"
	"testing"
	"time"

	"go.mongodb.org/mongo-driver/bson/primitive"
)

// day returns a creation time; a higher n is newer.
func day(n int) time.Time {
	return time.Date(2026, time.January, n, 0, 0, 0, 0, time.UTC)
}

// rank ranks the rows and returns their titles, best first.
func rank(rows []searchRow, query string, typos bool) []string {
	titles := make(map[primitive.ObjectID]string)

	for i := range rows {
		if rows[i].ID.IsZero() {
			rows[i].ID = primitive.ObjectID{byte(i + 1)}
		}

		titles[rows[i].ID] = rows[i].Title
	}

	var got []string
	for _, id := range rankLinks(newSearchDocs(rows), newSearchQuery(query), typos) {
		got = append(got, titles[id])
	}

	return got
}

func TestMatchQuality(t *testing.T) {
	tests := []struct {
		name  string
		query string
		word  string
		typos bool
		want  float64
	}{
		{"equal", "lantern", "lantern", false, 1},
		{"prefix", "lan", "lantern", false, 0.7},
		{"prefix too short", "la", "lantern", false, 0},
		{"prefix counts characters, not bytes", "éé", "ééa", false, 0},
		{"plural", "lanterns", "lantern", false, 0.9},
		{"plural of a five-letter word", "boats", "boat", false, 0.9},
		{"plural too short", "cats", "cat", false, 0},
		{"different word", "lantern", "kettle", false, 0},
		{"typo without typo matching", "lantren", "lantern", false, 0},
		{"swapped letters", "lantren", "lantern", true, 0.5},
		{"missing letter", "lantrn", "lantern", true, 0.5},
		{"extra letter", "lanntern", "lantern", true, 0.5},
		{"wrong letter", "lontern", "lantern", true, 0.5},
		{"two typos in a long word", "observtaroy", "observatory", true, 0.25},
		{"two typos in a short word", "lnatren", "lantern", true, 0},
		{"typo in a short word", "cet", "cat", true, 0},
		{"typo in the first letter", "mantern", "lantern", true, 0},
		{"typo in a non-Latin word", "фонарк", "фонарь", true, 0.5},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			if got := newWordMatcher(tt.query, tt.typos).match(tt.word); got != tt.want {
				t.Errorf("match(%q, %q) = %v, want %v", tt.query, tt.word, got, tt.want)
			}
		})
	}
}

func TestEditDistance(t *testing.T) {
	tests := []struct {
		a, b        string
		limit, want int
	}{
		{"kettle", "kettle", 2, 0},
		{"kettle", "ketlte", 2, 1},
		{"kettle", "kettles", 2, 1},
		{"kettle", "kttl", 2, 2},
		{"kettle", "kt", 2, 3},
		{"kettle", "basket", 2, 3},
		{"crème", "creme", 2, 1},
	}

	for _, tt := range tests {
		if got := editDistance([]rune(tt.a), []rune(tt.b), tt.limit); got != tt.want {
			t.Errorf("editDistance(%q, %q, %d) = %d, want %d", tt.a, tt.b, tt.limit, got, tt.want)
		}
	}
}

func TestSplitWords(t *testing.T) {
	tests := []struct {
		text string
		want []string
	}{
		{"Paper Lanterns, 2nd ed.", []string{"paper", "lanterns", "2nd", "ed"}},
		{"Crème BRÛLÉE", []string{"creme", "brulee"}},
		{"The baker's dozen", []string{"the", "bakers", "dozen"}},
		{"The baker’s dozen", []string{"the", "bakers", "dozen"}},
		{"東京の喫茶店 案内", []string{"東京の喫茶店", "案内"}},
		{"100% (.*) \\d+", []string{"100", "d"}},
		{" - ", nil},
		{"", nil},
	}

	for _, tt := range tests {
		if got := splitWords(tt.text); !slices.Equal(got, tt.want) {
			t.Errorf("splitWords(%q) = %q, want %q", tt.text, got, tt.want)
		}
	}
}

func TestRankLinks(t *testing.T) {
	tests := []struct {
		name  string
		rows  []searchRow
		query string
		typos bool
		want  []string
	}{
		{
			name:  "every word has to match",
			rows:  []searchRow{{Title: "Paper Boats"}, {Title: "Paper Lanterns"}},
			query: "paper lanterns",
			want:  []string{"Paper Lanterns"},
		},
		{
			name: "fields count in the order title, site, path",
			rows: []searchRow{
				{Title: "Path", URL: "https://a.example/kettle"},
				{Title: "Site", Site: "Kettle Weekly"},
				{Title: "Kettle care"},
			},
			query: "kettle",
			want:  []string{"Kettle care", "Site", "Path"},
		},
		{
			name:  "a host word counts, its last label does not",
			rows:  []searchRow{{Title: "One", URL: "https://blog.tidepool.example/x"}},
			query: "blog",
			want:  []string{"One"},
		},
		{
			name:  "the last label of a host is not searched",
			rows:  []searchRow{{Title: "One", URL: "https://tidepool.example/x"}},
			query: "example",
			want:  nil,
		},
		{
			name: "a rare word outweighs a common one",
			rows: []searchRow{
				{Title: "Garden kettle", URL: "https://a.example/sundial"},
				{Title: "Garden sundial", URL: "https://a.example/kettle"},
				{Title: "Kettle one"}, {Title: "Kettle two"}, {Title: "Kettle three"},
			},
			query: "kettle sundial",
			want:  []string{"Garden sundial", "Garden kettle"},
		},
		{
			name: "the full title comes first",
			rows: []searchRow{
				{Title: "Paper lanterns for beginners", CreatedAt: day(3)},
				{Title: "Paper Lanterns", CreatedAt: day(1)},
			},
			query: "paper lanterns",
			want:  []string{"Paper Lanterns", "Paper lanterns for beginners"},
		},
		{
			name: "words in title order come before the same words apart",
			rows: []searchRow{
				{Title: "Lanterns made of paper", CreatedAt: day(3)},
				{Title: "How paper lanterns glow", CreatedAt: day(1)},
			},
			query: "paper lant",
			want:  []string{"How paper lanterns glow", "Lanterns made of paper"},
		},
		{
			name:  "a passage starts at a word boundary",
			rows:  []searchRow{{Title: "Newspaper lanterns paper", CreatedAt: day(1)}, {Title: "Lanterns, paper", CreatedAt: day(2)}},
			query: "paper lanterns",
			want:  []string{"Lanterns, paper", "Newspaper lanterns paper"},
		},
		{
			name:  "accents in the title",
			rows:  []searchRow{{Title: "Crème brûlée at home"}},
			query: "creme brulee",
			want:  []string{"Crème brûlée at home"},
		},
		{
			name:  "accents in the query",
			rows:  []searchRow{{Title: "Creme brulee at home"}},
			query: "crème brûlée",
			want:  []string{"Creme brulee at home"},
		},
		{
			name:  "non-Latin title",
			rows:  []searchRow{{Title: "東京の喫茶店 案内"}, {Title: "Чайник и фонарь"}},
			query: "фонарь",
			want:  []string{"Чайник и фонарь"},
		},
		{
			name:  "stop words in the query need not match",
			rows:  []searchRow{{Title: "Lanterns: a history"}},
			query: "the history of lanterns",
			want:  []string{"Lanterns: a history"},
		},
		{
			name:  "a query of only stop words",
			rows:  []searchRow{{Title: "To Be Or Not"}, {Title: "Kettle"}},
			query: "to be",
			want:  []string{"To Be Or Not"},
		},
		{
			name:  "an empty title",
			rows:  []searchRow{{Title: "", Site: "Kettle Weekly"}},
			query: "weekly",
			want:  []string{""},
		},
		{
			name:  "an invalid URL",
			rows:  []searchRow{{Title: "Kettle", URL: "http://[broken/kettle"}},
			query: "kettle",
			want:  []string{"Kettle"},
		},
		{
			name:  "typos are ignored unless asked for",
			rows:  []searchRow{{Title: "Paper Lanterns"}},
			query: "paper lantrens",
			want:  nil,
		},
		{
			name:  "typos",
			rows:  []searchRow{{Title: "Paper Lanterns"}, {Title: "Paper Boats"}},
			query: "paper lantrens",
			typos: true,
			want:  []string{"Paper Lanterns"},
		},
		{
			name: "ties go to the newer link, then the lower ID",
			rows: []searchRow{
				{ID: primitive.ObjectID{3}, Title: "Kettle c", CreatedAt: day(1)},
				{ID: primitive.ObjectID{1}, Title: "Kettle a", CreatedAt: day(1)},
				{ID: primitive.ObjectID{2}, Title: "Kettle b", CreatedAt: day(2)},
			},
			query: "kettle",
			want:  []string{"Kettle b", "Kettle a", "Kettle c"},
		},
		{
			name:  "no words",
			rows:  []searchRow{{Title: "Kettle"}, {Title: ""}},
			query: "% -- .",
			want:  nil,
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			if got := rank(tt.rows, tt.query, tt.typos); !slices.Equal(got, tt.want) {
				t.Errorf("got %q, want %q", got, tt.want)
			}
		})
	}
}

func TestNamesSiteOf(t *testing.T) {
	theTidePool := searchRow{Site: "The Tide Pool", URL: "https://www.tidepool.com/essays/1"}

	tests := []struct {
		name  string
		row   searchRow
		query string
		want  bool
	}{
		{"site name without the", theTidePool, "tide pool", true},
		{"site name with the", theTidePool, "The Tide Pool", true},
		{"site name without spaces", theTidePool, "tidepool", true},
		{"host", theTidePool, "tidepool.com", true},
		{"host with www", theTidePool, "www.tidepool.com", true},
		{"part of the name", theTidePool, "tide", false},
		{"name and another word", theTidePool, "tide pool essays", false},
		{"main label", searchRow{URL: "https://news.tidepool.co.uk/"}, "tidepool", true},
		{"main label without the", searchRow{URL: "https://tidepool.com/"}, "the tide pool", true},
		{"main label with the", searchRow{URL: "https://thetidepool.com/"}, "the tide pool", true},
		{"public suffix is not the main label", searchRow{URL: "https://tidepool.co.uk/"}, "co", false},
		{"mobile host", searchRow{URL: "https://m.tidepool.com/"}, "tidepool.com", true},
		{"short host that looks like a prefix", searchRow{URL: "https://m.me/"}, "m.me", true},
		{"hyphenated host", searchRow{URL: "https://tide-pool.com/"}, "tide pool", true},
		{"site named only the", searchRow{Site: "The"}, "tide", false},
		{"no site and no URL", searchRow{}, "tide pool", false},
		{"no words", searchRow{}, "%", false},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			q, d := newSearchQuery(tt.query), newSearchDoc(&tt.row)
			if got := q.namesSiteOf(&d); got != tt.want {
				t.Errorf("got %v, want %v", got, tt.want)
			}
		})
	}
}

func TestTitleBonus(t *testing.T) {
	tests := []struct {
		title, query string
		want         float64
	}{
		{"Paper Lanterns", "paper lanterns", 100},
		{"The Paper Lanterns", "the paper lanterns", 100},
		{"Lantern", "lantern", 100},
		{"How Paper Lanterns Glow", "paper lant", 25},
		{"How Paper Lanterns Glow", "paper", 0},
		{"Newspaper lanterns", "paper lanterns", 0},
		{"Lanterns of paper", "paper lanterns", 0},
		{"", "paper lanterns", 0},
	}

	for _, tt := range tests {
		q, d := newSearchQuery(tt.query), newSearchDoc(&searchRow{Title: tt.title})
		if got := q.titleBonus(&d); got != tt.want {
			t.Errorf("titleBonus(%q, %q) = %v, want %v", tt.query, tt.title, got, tt.want)
		}
	}
}

func TestMatchURL(t *testing.T) {
	rows := []searchRow{
		{ID: primitive.ObjectID{1}, URL: "https://www.tidepool.example/essays/1/?utm_source=mail&page=2#top", CreatedAt: day(1)},
		{ID: primitive.ObjectID{2}, URL: "http://tidepool.example/essays/1?page=2", CreatedAt: day(2)},
		{ID: primitive.ObjectID{3}, URL: "https://www.youtube.com/watch?v=aaaaaaaaaaa", CreatedAt: day(3)},
		{ID: primitive.ObjectID{4}, URL: "https://www.youtube.com/watch?v=bbbbbbbbbbb", CreatedAt: day(4)},
		{ID: primitive.ObjectID{5}, URL: "http://[broken", CreatedAt: day(5)},
	}

	tests := []struct {
		name, query string
		want        []byte
	}{
		{"exact match alone", "http://tidepool.example/essays/1?page=2", []byte{2}},
		{"other forms of the page, newest first", "https://tidepool.example/essays/1?page=2&utm_medium=x", []byte{2, 1}},
		{"another parameter is another page", "https://tidepool.example/essays/1?page=3", nil},
		{"video", " https://youtube.com/watch?v=aaaaaaaaaaa ", []byte{3}},
		{"path case matters", "https://tidepool.example/Essays/1?page=2", nil},
		{"invalid URL", "http://[broken2", nil},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			var got []byte
			for _, id := range matchURL(rows, tt.query) {
				got = append(got, id[0])
			}

			if !slices.Equal(got, tt.want) {
				t.Errorf("got %v, want %v", got, tt.want)
			}
		})
	}
}

func TestIsPastedURL(t *testing.T) {
	for query, want := range map[string]bool{
		"https://tidepool.example/a":        true,
		" HTTP://tidepool.example ":         true,
		"tidepool.example/a":                false,
		"https://tidepool.example/a lamp":   false,
		"see https://tidepool.example/a":    false,
		"https://":                          false,
		"ftp://tidepool.example/directory/": false,
	} {
		if got := isPastedURL(query); got != want {
			t.Errorf("isPastedURL(%q) = %v, want %v", query, got, want)
		}
	}
}

func TestAllWordsQuery(t *testing.T) {
	for query, want := range map[string]string{
		"paper lanterns":           `"paper" "lanterns"`,
		"the history of lanterns":  `"history" "lanterns"`,
		"paper Paper":              "",
		"paper":                    "",
		"the of":                   "",
		`pa\per lan"terns`:         `"pa" "per" "lan" "terns"`,
		"the baker’s crème brûlée": `"baker" "crème" "brûlée"`,
		"100% (rye)":               `"100" "rye"`,
		"' %":                      "",
	} {
		if got := allWordsQuery(query); got != want {
			t.Errorf("allWordsQuery(%q) = %s, want %s", query, got, want)
		}
	}
}
