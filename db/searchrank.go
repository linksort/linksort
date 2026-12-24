package db

import (
	"cmp"
	"math"
	"net/url"
	"regexp"
	"slices"
	"strings"
	"time"
	"unicode"
	"unicode/utf8"

	"go.mongodb.org/mongo-driver/bson/primitive"
	"golang.org/x/net/publicsuffix"
	"golang.org/x/text/unicode/norm"
)

// This file ranks a user's links against a search query by title, site and
// URL. It is pure computation: search.go reads the links and combines this
// ranking with the text index.

// Weights of the fields a query word can match in.
const (
	titleWeight = 10
	siteWeight  = 7
	hostWeight  = 7
	pathWeight  = 4
)

// How well a query word matches a word of a link.
const (
	qualityEqual  = 1.0
	qualityPlural = 0.9
	qualityPrefix = 0.7
	// qualityTypo is divided by the edit distance.
	qualityTypo = 0.5
)

// Shortest query words, in characters, that each kind of match applies to.
const (
	minPrefixLen   = 3
	minPluralLen   = 5
	minTypoLen     = 4
	minTwoTyposLen = 8
)

// Added to the score when the query as a whole names the link.
const (
	siteBonus        = 60
	titleBonus       = 100
	titlePhraseBonus = 25
)

// maxQueryWords bounds the work that one very long query can cause. Words
// after it are ignored when ranking.
const maxQueryWords = 32

var (
	pastedURLPattern = regexp.MustCompile(`(?i)^https?://\S+$`)
	// The rest has to be a host name too, so that m.me stays what it is.
	hostPrefixPattern = regexp.MustCompile(`^(?:www|m|mobile|amp)\.(.+\..+)$`)
)

// stopWords are the English words that say nothing about which link is
// meant, without apostrophes, as splitWords returns them. Contractions that
// spell another word without their apostrophe (we'll, she'd) are left out.
var stopWords = newStopWords(`
	a about above after again against all am an and any are arent as at be
	because been before being below between both but by cant could couldnt did
	didnt do does doesnt doing dont down during each few for from further had
	hadnt has hasnt have havent having he her here heres hers herself hes him
	himself his how hows i if im in into is isnt it its itself ive me more
	most mustnt my myself no nor not of off on once only or other ought our
	ours ourselves out over own same shant she shes should shouldnt so some
	such than that thats the their theirs them themselves then there theres
	these they theyd theyll theyre theyve this those through to too under
	until up very was wasnt we were werent weve what whats when whens where
	wheres which while who whom whos why whys with wont would wouldnt you youd
	youll your youre yours yourself yourselves youve`)

func newStopWords(list string) map[string]bool {
	words := make(map[string]bool)
	for _, w := range strings.Fields(list) {
		words[w] = true
	}

	return words
}

// searchRow is the part of a link that is ranked.
type searchRow struct {
	ID        primitive.ObjectID `bson:"_id"`
	CreatedAt time.Time
	Title     string
	Site      string
	URL       string
}

// searchQuery is a query prepared for ranking.
type searchQuery struct {
	// all holds every word of the query in order.
	all []string
	// words holds the distinct words that have to match: no stop words,
	// unless there is nothing else.
	words []string
	// host is the query as a host name without its "www." or the like.
	host string
	// name is the query without spaces, as a site may be named, and
	// shortName is the same without a leading "the".
	name, shortName string
}

func newSearchQuery(raw string) searchQuery {
	q := searchQuery{
		all:  splitWords(raw),
		host: trimHost(strings.TrimSpace(raw)),
	}
	q.name = strings.Join(q.all, "")
	q.shortName = strings.Join(trimThe(q.all), "")

	q.words = distinct(q.all, func(w string) bool { return !stopWords[w] })
	if len(q.words) == 0 {
		q.words = distinct(q.all, func(string) bool { return true })
	}

	q.words = q.words[:min(len(q.words), maxQueryWords)]

	return q
}

// distinct returns the words that keep accepts, in order and without
// repeats.
func distinct(words []string, keep func(string) bool) []string {
	var out []string

	seen := make(map[string]bool, len(words))
	for _, w := range words {
		if !seen[w] && keep(w) {
			seen[w] = true
			out = append(out, w)
		}
	}

	return out
}

// searchDoc is a link's row prepared for ranking.
type searchDoc struct {
	row   *searchRow
	title []string
	site  []string
	path  []string
	// host is the link's host name without its "www." or the like, and
	// hostWords are the words of all but its last label.
	host      string
	hostWords []string
}

func newSearchDocs(rows []searchRow) []searchDoc {
	docs := make([]searchDoc, len(rows))
	for i := range rows {
		docs[i] = newSearchDoc(&rows[i])
	}

	return docs
}

func newSearchDoc(row *searchRow) searchDoc {
	d := searchDoc{
		row:   row,
		title: splitWords(row.Title),
		site:  splitWords(row.Site),
	}

	// A URL that cannot be parsed is not searched; the title still is.
	u, err := url.Parse(row.URL)
	if err != nil {
		return d
	}

	d.path = splitWords(u.Path)
	d.host = trimHost(u.Hostname())

	if i := strings.LastIndexByte(d.host, '.'); i >= 0 {
		d.hostWords = splitWords(d.host[:i])
	}

	return d
}

// rankLinks returns the IDs of the links that every word of the query
// matches, or whose site the query names, best first. With typos set, words
// that are nearly the same match as well.
func rankLinks(docs []searchDoc, q searchQuery, typos bool) []primitive.ObjectID {
	if len(q.words) == 0 {
		return nil
	}

	// First how well each word matches each link, because what a word is
	// worth depends on how many links it matches.
	matches := make([]wordMatch, len(docs)*len(q.words))
	idf := make([]float64, len(q.words))

	for w, word := range q.words {
		m := newWordMatcher(word, typos)
		df := 0

		for d := range docs {
			match := m.matchDoc(&docs[d])
			matches[d*len(q.words)+w] = match

			if match.quality >= qualityPrefix {
				df++
			}
		}

		idf[w] = math.Log(1 + float64(len(docs))/float64(1+df))
	}

	type result struct {
		row   *searchRow
		score float64
	}

	var results []result

	for d := range docs {
		doc := &docs[d]
		score, qualifies := 0.0, true

		for w, match := range matches[d*len(q.words) : (d+1)*len(q.words)] {
			score += match.score * idf[w]
			qualifies = qualifies && match.score > 0
		}

		if q.namesSiteOf(doc) {
			score += siteBonus
			qualifies = true
		}

		if !qualifies {
			continue
		}

		results = append(results, result{row: doc.row, score: score + q.titleBonus(doc)})
	}

	slices.SortFunc(results, func(a, b result) int {
		return cmp.Or(cmp.Compare(b.score, a.score), compareRows(a.row, b.row))
	})

	ids := make([]primitive.ObjectID, len(results))
	for i, r := range results {
		ids[i] = r.row.ID
	}

	return ids
}

// compareRows orders links that are equally good: newest first, then by ID
// so that the order never changes between pages.
func compareRows(a, b *searchRow) int {
	return cmp.Or(
		b.CreatedAt.Compare(a.CreatedAt),
		strings.Compare(string(a.ID[:]), string(b.ID[:])))
}

// namesSiteOf reports whether the query as a whole is the name of the link's
// site, its host, or the main label of its host ("newyorker" in
// www.newyorker.com), ignoring spaces and a leading "the".
func (q *searchQuery) namesSiteOf(d *searchDoc) bool {
	if d.host != "" && q.host == d.host {
		return true
	}

	if q.name == "" {
		return false
	}

	label := mainLabel(d.host)

	return q.name == strings.Join(d.site, "") || q.name == label ||
		q.shortName == strings.Join(trimThe(d.site), "") || q.shortName == label
}

func trimThe(words []string) []string {
	if len(words) > 1 && words[0] == "the" {
		return words[1:]
	}

	return words
}

// titleBonus rewards a query that is the link's title or a passage of it.
func (q *searchQuery) titleBonus(d *searchDoc) float64 {
	if slices.Equal(q.all, d.title) {
		return titleBonus
	}

	// The passage starts at a word but may stop within one, as it does while
	// the last word is still being typed.
	if len(q.all) > 1 && strings.Contains(
		" "+strings.Join(d.title, " "), " "+strings.Join(q.all, " ")) {
		return titlePhraseBonus
	}

	return 0
}

// wordMatch is a query word's best match in a link.
type wordMatch struct {
	// score is the highest field weight times quality.
	score float64
	// quality is the highest quality in any field.
	quality float64
}

// wordMatcher compares one query word with the words of links.
type wordMatcher struct {
	word string
	// singular is the word without its final "s", or empty.
	singular string
	isPrefix bool
	// maxDistance is how many edits a typo may be away; 0 allows none.
	maxDistance int
	runes       []rune
	buf         []rune
}

func newWordMatcher(word string, typos bool) *wordMatcher {
	m := &wordMatcher{word: word, runes: []rune(word)}
	n := len(m.runes)
	m.isPrefix = n >= minPrefixLen

	if n >= minPluralLen && strings.HasSuffix(word, "s") {
		m.singular = strings.TrimSuffix(word, "s")
	}

	switch {
	case !typos || n < minTypoLen:
	case n < minTwoTyposLen:
		m.maxDistance = 1
	default:
		m.maxDistance = 2
	}

	return m
}

func (m *wordMatcher) matchDoc(d *searchDoc) wordMatch {
	var best wordMatch

	for _, f := range [...]struct {
		words  []string
		weight float64
	}{
		{d.title, titleWeight},
		{d.site, siteWeight},
		{d.hostWords, hostWeight},
		{d.path, pathWeight},
	} {
		for _, v := range f.words {
			quality := m.match(v)
			best.quality = max(best.quality, quality)
			best.score = max(best.score, f.weight*quality)
		}
	}

	return best
}

// match returns how well the query word matches v, or 0 if it does not.
func (m *wordMatcher) match(v string) float64 {
	switch {
	case v == m.word:
		return qualityEqual
	case m.isPrefix && strings.HasPrefix(v, m.word):
		return qualityPrefix
	case m.singular != "" && v == m.singular:
		return qualityPlural
	case m.maxDistance == 0:
		return 0
	}

	if first, _ := utf8.DecodeRuneInString(v); first != m.runes[0] {
		return 0
	}

	m.buf = m.buf[:0]
	for _, r := range v {
		m.buf = append(m.buf, r)
	}

	if d := editDistance(m.runes, m.buf, m.maxDistance); d <= m.maxDistance {
		return qualityTypo / float64(d)
	}

	return 0
}

// editDistance returns how many characters have to be inserted, deleted,
// replaced or swapped with their neighbor to turn a into b. It gives up and
// returns limit+1 when that is more than limit.
func editDistance(a, b []rune, limit int) int {
	if len(a)-len(b) > limit || len(b)-len(a) > limit {
		return limit + 1
	}

	// The last three rows of the usual table.
	before, prev, cur := make([]int, len(b)+1), make([]int, len(b)+1), make([]int, len(b)+1)
	for j := range prev {
		prev[j] = j
	}

	for i := 1; i <= len(a); i++ {
		cur[0] = i
		least := i

		for j := 1; j <= len(b); j++ {
			cost := 1
			if a[i-1] == b[j-1] {
				cost = 0
			}

			cur[j] = min(prev[j]+1, cur[j-1]+1, prev[j-1]+cost)
			if i > 1 && j > 1 && a[i-1] == b[j-2] && a[i-2] == b[j-1] {
				cur[j] = min(cur[j], before[j-2]+1)
			}

			least = min(least, cur[j])
		}

		if least > limit {
			return limit + 1
		}

		before, prev, cur = prev, cur, before
	}

	return min(prev[len(b)], limit+1)
}

// splitWords splits text into lowercase words of letters and digits.
// Accents and apostrophes are dropped, so "Proust’s café" is "prousts" and
// "cafe".
func splitWords(s string) []string {
	return strings.FieldsFunc(normalize(s), isWordBreak)
}

// normalize returns text in lowercase without accents and apostrophes.
func normalize(s string) string {
	return strings.Map(func(r rune) rune {
		if isApostrophe(r) || unicode.Is(unicode.M, r) {
			return -1
		}

		return unicode.ToLower(r)
	}, norm.NFKD.String(s))
}

func isApostrophe(r rune) bool {
	return r == '\'' || r == '’'
}

// trimHost returns a host name in lowercase without the prefix that marks
// its default or mobile version.
func trimHost(host string) string {
	return hostPrefixPattern.ReplaceAllString(strings.ToLower(host), "$1")
}

// mainLabel returns the part of a host name that its owner chose:
// "newyorker" for newyorker.com and "bbc" for news.bbc.co.uk.
func mainLabel(host string) string {
	domain, err := publicsuffix.EffectiveTLDPlusOne(host)
	if err != nil {
		return ""
	}

	label, _, _ := strings.Cut(domain, ".")

	return normalize(strings.ReplaceAll(label, "-", ""))
}

// isPastedURL reports whether the query is a single web address.
func isPastedURL(raw string) bool {
	return pastedURLPattern.MatchString(strings.TrimSpace(raw))
}

// matchURL returns the IDs of the links that a pasted URL points to, newest
// first: the exact URL if it was saved, or else the same page under a
// slightly different URL.
func matchURL(rows []searchRow, raw string) []primitive.ObjectID {
	pasted := strings.TrimSpace(raw)

	ids := rowsWhere(rows, func(r *searchRow) bool { return r.URL == pasted })
	if len(ids) > 0 {
		return ids
	}

	page, ok := pageKey(pasted)
	if !ok {
		return nil
	}

	return rowsWhere(rows, func(r *searchRow) bool {
		key, ok := pageKey(r.URL)

		return ok && key == page
	})
}

// rowsWhere returns the IDs of the matching links, newest first.
func rowsWhere(rows []searchRow, match func(*searchRow) bool) []primitive.ObjectID {
	var found []*searchRow

	for i := range rows {
		if match(&rows[i]) {
			found = append(found, &rows[i])
		}
	}

	slices.SortFunc(found, compareRows)

	ids := make([]primitive.ObjectID, len(found))
	for i, r := range found {
		ids[i] = r.ID
	}

	return ids
}

// pageKey reduces a URL to what identifies the page: it leaves out the
// scheme, "www.", the fragment, a trailing slash and utm_* parameters. Other
// parameters stay, because on some sites they are what identifies the page.
func pageKey(raw string) (string, bool) {
	u, err := url.Parse(raw)
	if err != nil || u.Host == "" {
		return "", false
	}

	var params []string

	for _, p := range strings.Split(u.RawQuery, "&") {
		if p != "" && !strings.HasPrefix(strings.ToLower(p), "utm_") {
			params = append(params, p)
		}
	}

	host := strings.TrimPrefix(strings.ToLower(u.Host), "www.")

	return host + strings.TrimRight(u.EscapedPath(), "/") + "?" + strings.Join(params, "&"), true
}
