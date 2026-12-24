package db

import (
	"context"
	"maps"
	"regexp"
	"slices"
	"strings"
	"unicode"

	"go.mongodb.org/mongo-driver/bson"
	"go.mongodb.org/mongo-driver/bson/primitive"
	"go.mongodb.org/mongo-driver/mongo"
	"go.mongodb.org/mongo-driver/mongo/options"

	"github.com/linksort/linksort/errors"
	"github.com/linksort/linksort/model"
)

// A search falls back to looser matching while it has fewer results than
// these. They are fixed: if they depended on the page or its size, results
// would move between pages.
const (
	minResultsBeforeTypos   = 5
	minResultsBeforeAnyWord = 18
)

// maxTextResults is how many links one text index query can contribute.
const maxTextResults = 1000

// textOperatorPattern matches the syntax with which a user takes control of
// the text index query: double quotes, or a leading "-" on a word.
var textOperatorPattern = regexp.MustCompile(`"|(?:^|\s)-\S`)

// searchLinks returns the requested page of the user's links that match
// both the filter and the search query, best first.
func (s *LinkStore) searchLinks(
	ctx context.Context,
	filter bson.M,
	query string,
	p *model.Pagination,
	projection bson.D,
) ([]*model.Link, error) {
	op := errors.Op("LinkStore.searchLinks")

	ids, err := s.searchLinkIDs(ctx, filter, query)
	if err != nil {
		return nil, errors.E(op, err)
	}

	links, err := s.getLinksInOrder(ctx, filter, pageOf(ids, p), projection)
	if err != nil {
		return nil, errors.E(op, err)
	}

	return links, nil
}

// searchLinkIDs returns the IDs of all links that match, best first and
// without repeats: links whose title, site and URL match every word, then
// links that have every word anywhere, then links that match but for typos,
// then links that have any of the words.
func (s *LinkStore) searchLinkIDs(ctx context.Context, filter bson.M, query string) ([]primitive.ObjectID, error) {
	op := errors.Op("LinkStore.searchLinkIDs")

	pasted := isPastedURL(query)
	if !pasted && textOperatorPattern.MatchString(query) {
		return s.textSearch(ctx, filter, query)
	}

	rows, err := s.getSearchRows(ctx, filter)
	if err != nil {
		return nil, errors.E(op, err)
	}

	if pasted {
		if ids := matchURL(rows, query); len(ids) > 0 {
			return ids, nil
		}
	}

	var found idList

	docs, q := newSearchDocs(rows), newSearchQuery(query)
	found.add(rankLinks(docs, q, false))

	if all := allWordsQuery(query); all != "" {
		ids, err := s.textSearch(ctx, filter, all)
		if err != nil {
			return nil, errors.E(op, err)
		}

		found.add(ids)
	}

	if len(found.ids) < minResultsBeforeTypos {
		found.add(rankLinks(docs, q, true))
	}

	if len(found.ids) < minResultsBeforeAnyWord {
		ids, err := s.textSearch(ctx, filter, query)
		if err != nil {
			return nil, errors.E(op, err)
		}

		found.add(ids)
	}

	return found.ids, nil
}

// getSearchRows reads what rankLinks needs of every link that matches the
// filter. The links_search_meta index holds all of it.
func (s *LinkStore) getSearchRows(ctx context.Context, filter bson.M) ([]searchRow, error) {
	op := errors.Op("LinkStore.getSearchRows")

	cur, err := s.col.Find(ctx, filter, options.Find().SetProjection(bson.D{
		primitive.E{Key: "_id", Value: 1},
		primitive.E{Key: "createdat", Value: 1},
		primitive.E{Key: "title", Value: 1},
		primitive.E{Key: "site", Value: 1},
		primitive.E{Key: "url", Value: 1},
	}))
	if err != nil {
		return nil, errors.E(op, err)
	}

	var rows []searchRow
	if err := cur.All(ctx, &rows); err != nil {
		return nil, errors.E(op, err)
	}

	return rows, nil
}

// textSearch runs a text index query and returns the IDs of the links it
// finds, best first.
func (s *LinkStore) textSearch(ctx context.Context, filter bson.M, search string) ([]primitive.ObjectID, error) {
	op := errors.Op("LinkStore.textSearch")

	// The projection comes before the sort so that the database sorts IDs
	// and scores. A find would sort whole links, article text included.
	cur, err := s.col.Aggregate(ctx, mongo.Pipeline{
		{{Key: "$match", Value: with(filter, "$text", bson.M{"$search": search})}},
		{{Key: "$project", Value: bson.D{
			primitive.E{Key: "createdat", Value: 1},
			primitive.E{Key: "score", Value: bson.M{"$meta": "textScore"}},
		}}},
		{{Key: "$sort", Value: bson.D{
			primitive.E{Key: "score", Value: -1},
			primitive.E{Key: "createdat", Value: -1},
			primitive.E{Key: "_id", Value: 1},
		}}},
		{{Key: "$limit", Value: maxTextResults}},
		{{Key: "$project", Value: bson.D{primitive.E{Key: "_id", Value: 1}}}},
	})
	if err != nil {
		return nil, errors.E(op, err)
	}

	var found []struct {
		ID primitive.ObjectID `bson:"_id"`
	}
	if err := cur.All(ctx, &found); err != nil {
		return nil, errors.E(op, err)
	}

	ids := make([]primitive.ObjectID, len(found))
	for i := range found {
		ids[i] = found[i].ID
	}

	return ids, nil
}

// getLinksInOrder reads the links with the given IDs in that order. A link
// that was deleted, or left the filter, since its ID was read is left out.
func (s *LinkStore) getLinksInOrder(
	ctx context.Context,
	filter bson.M,
	ids []primitive.ObjectID,
	projection bson.D,
) ([]*model.Link, error) {
	op := errors.Op("LinkStore.getLinksInOrder")

	links := make([]*model.Link, 0, len(ids))
	if len(ids) == 0 {
		return links, nil
	}

	cur, err := s.col.Find(ctx, with(filter, "_id", bson.M{"$in": ids}),
		options.Find().SetProjection(projection))
	if err != nil {
		return nil, errors.E(op, err)
	}

	if err := cur.All(ctx, &links); err != nil {
		return nil, errors.E(op, err)
	}

	position := make(map[primitive.ObjectID]int, len(ids))
	for i, id := range ids {
		position[id] = i
	}

	for _, l := range links {
		l.ID = l.Key.Hex()
	}

	slices.SortFunc(links, func(a, b *model.Link) int {
		return position[a.Key] - position[b.Key]
	})

	return links, nil
}

// with returns a copy of the filter with one more condition.
func with(filter bson.M, key string, value interface{}) bson.M {
	out := maps.Clone(filter)
	out[key] = value

	return out
}

// pageOf returns the part of the list that is on the requested page.
func pageOf(ids []primitive.ObjectID, p *model.Pagination) []primitive.ObjectID {
	start := p.Offset()
	// A page number large enough to overflow makes a negative offset.
	if start < 0 || start >= len(ids) {
		return nil
	}

	return ids[start:min(start+p.Limit(), len(ids))]
}

// idList is a list of link IDs without repeats.
type idList struct {
	ids  []primitive.ObjectID
	seen map[primitive.ObjectID]bool
}

// add appends the IDs that are not in the list yet.
func (l *idList) add(ids []primitive.ObjectID) {
	if l.seen == nil {
		l.seen = make(map[primitive.ObjectID]bool, len(ids))
	}

	for _, id := range ids {
		if !l.seen[id] {
			l.seen[id] = true
			l.ids = append(l.ids, id)
		}
	}
}

// allWordsQuery returns a text index query that requires every word of the
// user's query, by quoting each, or "" if there are fewer than two distinct
// words that matter.
//
// The quoted text has to occur literally, so unlike the words that rankLinks
// compares, these keep their accents, and of a word with an apostrophe only
// the longest part is used: the article may have a curly one.
func allWordsQuery(query string) string {
	var quoted []string

	seen := make(map[string]bool)

	for _, raw := range strings.FieldsFunc(query, isWordBreak) {
		words := splitWords(raw)
		if len(words) == 0 || stopWords[words[0]] || seen[words[0]] {
			continue
		}

		seen[words[0]] = true

		quoted = append(quoted, `"`+longestPart(raw)+`"`)
		if len(quoted) == maxQueryWords {
			break
		}
	}

	if len(quoted) < 2 {
		return ""
	}

	return strings.Join(quoted, " ")
}

// isWordBreak reports whether a character separates words. This also keeps
// quotes and backslashes out of them.
func isWordBreak(r rune) bool {
	return !unicode.IsLetter(r) && !unicode.IsDigit(r) && !unicode.Is(unicode.M, r) && !isApostrophe(r)
}

func longestPart(word string) string {
	longest := ""

	for _, part := range strings.FieldsFunc(word, isApostrophe) {
		if len(part) > len(longest) {
			longest = part
		}
	}

	return longest
}
