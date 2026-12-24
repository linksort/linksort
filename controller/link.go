package controller

import (
	"context"
	"fmt"
	"net/http"
	"reflect"
	"strings"
	"time"

	"github.com/linksort/linksort/analyze"
	"github.com/linksort/linksort/billing"
	"github.com/linksort/linksort/db"
	"github.com/linksort/linksort/errors"
	handler "github.com/linksort/linksort/handler/link"
	"github.com/linksort/linksort/log"
	"github.com/linksort/linksort/model"
	"github.com/linksort/linksort/random"
)

type Link struct {
	Store     model.LinkStore
	UserStore model.UserStore
	Analyzer  interface {
		Do(context.Context, *analyze.Request) (*analyze.Response, error)
		GatherCorpus(context.Context, string) (*analyze.Response, error)
		Summarize(context.Context, string) (string, error)
	}
	Transactor db.Transactor
	// Entitlements gates the AI features. Nil means billing is off.
	Entitlements *billing.Entitlements
}

func (l *Link) CreateLink(
	ctx context.Context,
	u *model.User,
	req *handler.CreateLinkRequest,
) (*model.Link, *model.User, error) {
	op := errors.Op("controller.CreateLink")

	// A save can opt out but cannot grant either consent or Plus.
	autoTags := !bool(req.NoAI) && !u.AIConsent.Declined() && l.Entitlements.Has(u, model.FeatureAutoTags)

	dat, err := l.Analyzer.Do(ctx, &analyze.Request{
		URL:          req.URL,
		Title:        req.Title,
		Favicon:      req.Favicon,
		Site:         req.Site,
		Image:        req.Image,
		Description:  req.Description,
		Corpus:       req.Corpus,
		SkipClassify: !autoTags,
		CanClassify: func(ctx context.Context) bool {
			return currentAIConsent(ctx, l.UserStore, u) == nil
		},
	})
	if err != nil && !errors.Is(err, analyze.ErrNoClassify) {
		return nil, nil, errors.E(op, err)
	}

	if !autoTags {
		dat.Tags = nil
	}

	var link *model.Link
	var user *model.User

	// We use a new context here so that this operation isn't cancelled if the
	// request is cancelled. It keeps the request's logger.
	err = l.Transactor.DoInTransaction(log.Detach(ctx), func(sessCtx context.Context) error {
		innerOp := errors.Opf("%s.innerTxn", op)

		user, err = l.UserStore.GetUserByEmail(sessCtx, u.Email)
		if err != nil {
			return errors.E(innerOp, err)
		}

		link, err = l.Store.CreateLink(sessCtx, &model.Link{
			UserID:      u.ID,
			CreatedAt:   time.Now(),
			UpdatedAt:   time.Now(),
			URL:         dat.URL,
			Image:       dat.Image,
			Favicon:     dat.Favicon,
			Title:       dat.Title,
			Site:        dat.Site,
			Description: dat.Description,
			Corpus:      dat.Corpus,
			TagDetails:  model.ParseTagDetails(dat.Tags),
			TagPaths:    model.ParseTagDetailsToPathList(dat.Tags),
			IsArticle:   dat.IsArticle,
		})
		if err != nil {
			return errors.E(innerOp, err)
		}

		if err := user.TagTree.UpdateWithNewTagDetails(link.TagDetails); err != nil {
			return errors.E(innerOp, err)
		}

		if _, err = l.UserStore.UpdateUser(sessCtx, user); err != nil {
			return errors.E(innerOp, err)
		}

		return nil
	})
	if err != nil {
		return nil, nil, errors.E(op, err)
	}

	linkID, linkURL := link.ID, link.URL
	saved := model.LinkDetails{
		Title:       link.Title,
		Description: link.Description,
		Image:       link.Image,
		Favicon:     link.Favicon,
		Site:        link.Site,
	}
	// The response does not wait for what follows, which logs with the
	// request's ID.
	bg := log.Background(ctx)
	go func() {
		rlog := log.FromContext(bg)

		res, err := l.Analyzer.GatherCorpus(bg, linkURL)
		if err != nil {
			rlog.Printf("async corpus gathering failed for link %s: %v", linkID, err)
			return
		}

		if res.Corpus != "" {
			if err := l.Store.UpdateLinkCorpus(bg, linkID, res.Corpus, res.IsArticle); err != nil {
				rlog.Printf("async corpus update failed for link %s: %v", linkID, err)
			}
		}

		// The save could not read the page (that is why a provider was
		// asked), so its title is often a bot wall's or just the domain.
		if res.FromProvider {
			fresh := model.LinkDetails{
				Title:       res.Title,
				Description: res.Description,
				Image:       res.Image,
				Favicon:     res.Favicon,
				Site:        res.Site,
			}
			if err := l.Store.RefreshLinkDetails(bg, linkID, saved, fresh); err != nil {
				rlog.Printf("async details update failed for link %s: %v", linkID, err)
			}
		}
	}()

	setSummaryStatus(link)
	return link, user, nil
}

// Web and iOS request a summary when isSummarized is false. Derive that
// signal from the current corpus, not a stored flag: older links can be
// marked "summarized" even though the old article or word gate skipped them.
func setSummaryStatus(link *model.Link) {
	link.IsSummarized = link.Summary != "" || !analyze.SummaryEligible(link.Corpus)
}

func (l *Link) GetLink(ctx context.Context, u *model.User, id string) (*model.Link, error) {
	op := errors.Opf("controller.GetLink(%q)", id)

	link, err := l.Store.GetLinkByID(ctx, id)
	if err != nil {
		return nil, errors.E(op, err)
	}

	if link.UserID != u.ID {
		return nil, errors.E(op, errors.Str("no permission"), http.StatusNotFound)
	}

	setSummaryStatus(link)
	return link, nil
}

func (l *Link) GetLinks(ctx context.Context, u *model.User, req *handler.GetLinksRequest) ([]*model.Link, error) {
	op := errors.Op("controller.GetLinks")

	links, err := l.Store.GetLinksByUser(ctx, u, req.Pagination,
		db.GetLinksSearch(req.Search),
		db.GetLinksSort(req.Sort),
		db.GetLinksFolder(req.FolderID),
		db.GetLinksTag(req.TagPath),
		db.GetLinksUserTag(req.UserTag),
		db.GetLinksFavorites(req.Favorites),
		db.GetLinksAnnotated(req.Annotations))
	if err != nil {
		return nil, errors.E(op, err)
	}

	return links, nil
}

func (l *Link) UpdateLink(
	ctx context.Context,
	u *model.User,
	req *handler.UpdateLinkRequest,
) (*model.Link, *model.User, error) {
	op := errors.Opf("controller.UpdateLink(%q)", req.ID)

	var link *model.Link
	var user *model.User
	var err error

	err = l.Transactor.DoInTransaction(ctx, func(sessCtx context.Context) error {
		innerOp := errors.Opf("%s.innerTxn", op)

		link, err = l.GetLink(sessCtx, u, req.ID)
		if err != nil {
			return errors.E(innerOp, err)
		}

		user, err = l.UserStore.GetUserByEmail(sessCtx, u.Email)
		if err != nil {
			return errors.E(innerOp, err)
		}

		uv := reflect.ValueOf(link).Elem()
		rv := reflect.ValueOf(req).Elem()
		rt := rv.Type()

		for i := 0; i < rv.NumField(); i++ {
			switch rv.Type().Field(i).Name {
			case "ID":
				// skip
			case "IsFavorite":
				if isNil := rv.Field(i).IsNil(); !isNil {
					uv.FieldByName(rt.Field(i).Name).
						Set(reflect.ValueOf(rv.Field(i).Elem().Bool()))
				}
			case "FolderID":
				if isNil := rv.Field(i).IsNil(); !isNil {
					folderID := rv.Field(i).Elem().String()

					if !doesFolderExist(user, folderID) {
						return errors.E(innerOp,
							errors.Str("folder does not exist"),
							errors.M{"folderId": "This folder does not exist."},
							http.StatusBadRequest)
					}

					uv.FieldByName(rt.Field(i).Name).
						Set(reflect.ValueOf(folderID))
				}
			case "UserTags":
				if isNil := rv.Field(i).IsNil(); !isNil {
					reqLinkUserTags := rv.Field(i).Elem().Interface().([]string)
					existingLinkUserTags := link.UserTags

					model.ReconcileUserTags(user, existingLinkUserTags, reqLinkUserTags)

					uv.FieldByName(rt.Field(i).Name).
						Set(reflect.ValueOf(reqLinkUserTags))

				}
			default:
				if isNil := rv.Field(i).IsNil(); !isNil {
					image := rv.Field(i).Elem().String()

					uv.FieldByName(rt.Field(i).Name).
						Set(reflect.ValueOf(image))
				}
			}
		}

		link, err = l.Store.UpdateLink(sessCtx, link)
		if err != nil {
			return errors.E(innerOp, err)
		}

		if user != nil {
			user, err = l.UserStore.UpdateUser(sessCtx, user)
			if err != nil {
				return errors.E(innerOp, err)
			}
		}

		return nil
	})
	if err != nil {
		return nil, nil, errors.E(op, err)
	}

	return link, user, nil
}

func (l *Link) DeleteLink(ctx context.Context, u *model.User, id string) (*model.User, error) {
	op := errors.Opf("controller.DeleteLink(%q)", id)

	var link *model.Link
	var user *model.User
	var err error

	err = l.Transactor.DoInTransaction(ctx, func(sessCtx context.Context) error {
		innerOp := errors.Opf("%s.innerTxn", op)

		user, err = l.UserStore.GetUserByEmail(sessCtx, u.Email)
		if err != nil {
			return errors.E(innerOp, err)
		}

		link, err = l.GetLink(sessCtx, u, id)
		if err != nil {
			return errors.E(op, err)
		}

		if err = user.TagTree.UpdateWithDeletedTagDetails(link.TagDetails); err != nil {
			return errors.E(innerOp, err)
		}

		user.UserTags.UpdateWithRemovedTags(link.UserTags)

		err = l.Store.DeleteLink(sessCtx, link)
		if err != nil {
			return errors.E(op, err)
		}

		if _, err = l.UserStore.UpdateUser(sessCtx, user); err != nil {
			return errors.E(innerOp, err)
		}

		return nil
	})
	if err != nil {
		return nil, errors.E(op, err)
	}

	return user, nil
}

func (l *Link) SummarizeLink(ctx context.Context, u *model.User, id string) (*model.Link, error) {
	op := errors.Opf("controller.SummarizeLink(%q)", id)

	link, err := l.GetLink(ctx, u, id)
	if err != nil {
		return nil, errors.E(op, err)
	}

	if link.IsSummarized {
		return link, nil
	}

	// Only generation is gated. GetLink already ruled out existing
	// summaries and ineligible content, regardless of the article flag.
	if err := l.Entitlements.Require(u, model.FeatureSummaries); err != nil {
		return nil, errors.E(op, err)
	}
	if err := currentAIConsent(ctx, l.UserStore, u); err != nil {
		return nil, errors.E(op, err)
	}

	log.FromContext(ctx).Printf("generating link summary (isArticle=%t, corpusBytes=%d)", link.IsArticle, len(link.Corpus))
	done := log.Step(ctx, "summary model call")
	summary, err := l.Analyzer.Summarize(ctx, link.Corpus)
	done(err)

	if err != nil {
		return nil, errors.E(op, err)
	}
	if strings.TrimSpace(summary) == "" {
		return nil, errors.E(op, errors.Str("empty summary from analyzer"))
	}

	if err := l.Store.SaveLinkSummary(ctx, link, summary); err != nil {
		return nil, errors.E(op, errors.Str("failed to update link with summary"), err)
	}

	return l.GetLink(ctx, u, id)
}

// CreateHighlight appends a highlight to the link. The whole link document is
// read, mutated, and replaced inside a transaction so two highlights created
// in quick succession cannot overwrite each other.
func (l *Link) CreateHighlight(
	ctx context.Context,
	u *model.User,
	req *handler.CreateHighlightRequest,
) (*model.Link, error) {
	op := errors.Opf("controller.CreateHighlight(%q)", req.LinkID)

	exact := strings.TrimSpace(req.Exact)
	if exact == "" {
		return nil, errors.E(op,
			errors.Str("empty highlight"),
			errors.M{"exact": "Select some text to highlight."},
			http.StatusBadRequest)
	}

	now := time.Now()
	highlight := model.Highlight{
		ID:        random.UUID(),
		Exact:     exact,
		Prefix:    req.Prefix,
		Suffix:    req.Suffix,
		Start:     req.Start,
		End:       req.End,
		Note:      req.Note,
		CreatedAt: now,
		UpdatedAt: now,
	}

	link, err := l.mutateHighlights(ctx, u, req.LinkID, func(link *model.Link) error {
		if len(link.Highlights) >= model.HighlightMaxPerLink {
			return errors.E(op,
				errors.Str("too many highlights"),
				errors.M{"message": fmt.Sprintf("A link can have at most %d highlights.", model.HighlightMaxPerLink)},
				http.StatusBadRequest)
		}

		link.Highlights = append(link.Highlights, highlight)

		return nil
	})
	if err != nil {
		return nil, errors.E(op, err)
	}

	return link, nil
}

// UpdateHighlight replaces the note on an existing highlight.
func (l *Link) UpdateHighlight(
	ctx context.Context,
	u *model.User,
	req *handler.UpdateHighlightRequest,
) (*model.Link, error) {
	op := errors.Opf("controller.UpdateHighlight(%q, %q)", req.LinkID, req.HighlightID)

	link, err := l.mutateHighlights(ctx, u, req.LinkID, func(link *model.Link) error {
		idx := findHighlight(link, req.HighlightID)
		if idx < 0 {
			return errors.E(op, errors.Str("highlight not found"), http.StatusNotFound)
		}

		if req.Note != nil {
			link.Highlights[idx].Note = *req.Note
		}

		link.Highlights[idx].UpdatedAt = time.Now()

		return nil
	})
	if err != nil {
		return nil, errors.E(op, err)
	}

	return link, nil
}

// DeleteHighlight removes a highlight from the link.
func (l *Link) DeleteHighlight(
	ctx context.Context,
	u *model.User,
	linkID, highlightID string,
) (*model.Link, error) {
	op := errors.Opf("controller.DeleteHighlight(%q, %q)", linkID, highlightID)

	link, err := l.mutateHighlights(ctx, u, linkID, func(link *model.Link) error {
		idx := findHighlight(link, highlightID)
		if idx < 0 {
			return errors.E(op, errors.Str("highlight not found"), http.StatusNotFound)
		}

		link.Highlights = append(link.Highlights[:idx], link.Highlights[idx+1:]...)

		return nil
	})
	if err != nil {
		return nil, errors.E(op, err)
	}

	return link, nil
}

// mutateHighlights loads the user's link inside a transaction, applies fn, and
// saves it. fn may return an error carrying an HTTP status to abort.
func (l *Link) mutateHighlights(
	ctx context.Context,
	u *model.User,
	linkID string,
	fn func(*model.Link) error,
) (*model.Link, error) {
	op := errors.Opf("controller.mutateHighlights(%q)", linkID)

	var link *model.Link

	err := l.Transactor.DoInTransaction(ctx, func(sessCtx context.Context) error {
		innerOp := errors.Opf("%s.innerTxn", op)

		var err error

		link, err = l.GetLink(sessCtx, u, linkID)
		if err != nil {
			return errors.E(innerOp, err)
		}

		if err := fn(link); err != nil {
			return errors.E(innerOp, err)
		}

		if link.Highlights == nil {
			link.Highlights = model.HighlightList{}
		}

		link, err = l.Store.UpdateLink(sessCtx, link)
		if err != nil {
			return errors.E(innerOp, err)
		}

		return nil
	})
	if err != nil {
		return nil, errors.E(op, err)
	}

	return link, nil
}

func findHighlight(link *model.Link, id string) int {
	for i := range link.Highlights {
		if link.Highlights[i].ID == id {
			return i
		}
	}

	return -1
}

func doesFolderExist(u *model.User, folderID string) bool {
	if folderID == model.RootFolderID {
		return true
	}

	found := u.FolderTree.BFS(folderID)

	return found != nil
}
