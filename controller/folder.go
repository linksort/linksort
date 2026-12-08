package controller

import (
	"context"
	"net/http"

	"github.com/linksort/linksort/db"
	"github.com/linksort/linksort/errors"
	handler "github.com/linksort/linksort/handler/folder"
	"github.com/linksort/linksort/model"
)

type Folder struct {
	Store      model.UserStore
	Transactor db.Transactor
}

const maxFolderCount = 100

func (f *Folder) CreateFolder(
	ctx context.Context,
	u *model.User,
	req *handler.CreateFolderRequest,
) (*model.User, error) {
	op := errors.Op("controller.CreateFolder")

	parentID := model.RootFolderID
	if req.ParentID != "" {
		parentID = req.ParentID
	}

	usr, err := f.mutateFolderTree(ctx, u, func(usr *model.User) error {
		if usr.FolderTree.Count() >= maxFolderCount {
			return errors.E(op,
				errors.Str("folder limit reached"),
				errors.M{"message": "You have reached the folder limit of 100 folders."},
				http.StatusBadRequest)
		}

		parent := usr.FolderTree.BFS(parentID)
		if parent == nil {
			return errors.E(op,
				errors.Strf("folder %q not found", req.ParentID),
				errors.M{"message": "The given parent folder was not found."},
				http.StatusBadRequest)
		}

		model.NewFolder(req.Name, parent)

		return nil
	})
	if err != nil {
		return nil, errors.E(op, err)
	}

	return usr, nil
}

func (f *Folder) UpdateFolder(
	ctx context.Context,
	u *model.User,
	req *handler.UpdateFolderRequest,
) (*model.User, error) {
	op := errors.Op("controller.UpdateFolder")

	usr, err := f.mutateFolderTree(ctx, u, func(usr *model.User) error {
		folder := usr.FolderTree.BFS(req.ID)
		if folder == nil {
			return errors.E(op,
				errors.Strf("folder not found"),
				errors.M{"message": "The given folder was not found."},
				http.StatusBadRequest)
		}

		// The REST API always gives a name. Callers that only move the
		// folder leave it out, and the folder keeps the name it has.
		if req.Name != "" {
			folder.Name = req.Name
		}

		if req.ParentID != "" {
			if err := usr.FolderTree.Move(req.ID, req.ParentID, -1); err != nil {
				return errors.E(op, err)
			}
		}

		return nil
	})
	if err != nil {
		return nil, errors.E(op, err)
	}

	return usr, nil
}

func (f *Folder) DeleteFolder(
	ctx context.Context,
	u *model.User,
	folderID string,
) (*model.User, error) {
	op := errors.Op("controller.UpdateFolder")

	usr, err := f.mutateFolderTree(ctx, u, func(usr *model.User) error {
		found := usr.FolderTree.Remove(folderID)
		if found == nil {
			return errors.E(op,
				errors.Strf("folder not found"),
				errors.M{"message": "The given folder was not found."},
				http.StatusBadRequest)
		}

		return nil
	})
	if err != nil {
		return nil, errors.E(op, err)
	}

	return usr, nil
}

// mutateFolderTree re-reads the user inside a transaction, applies fn to the
// fresh copy and saves it, so that concurrent requests don't overwrite each
// other's changes with a stale copy of the user.
func (f *Folder) mutateFolderTree(
	ctx context.Context,
	u *model.User,
	fn func(*model.User) error,
) (*model.User, error) {
	op := errors.Op("controller.mutateFolderTree")

	var usr *model.User

	err := f.Transactor.DoInTransaction(ctx, func(sessCtx context.Context) error {
		innerOp := errors.Opf("%s.innerTxn", op)

		var err error

		usr, err = f.Store.GetUserByEmail(sessCtx, u.Email)
		if err != nil {
			return errors.E(innerOp, err)
		}

		if err := fn(usr); err != nil {
			return errors.E(innerOp, err)
		}

		usr, err = f.Store.UpdateUser(sessCtx, usr)
		if err != nil {
			return errors.E(innerOp, err)
		}

		return nil
	})
	if err != nil {
		return nil, errors.E(op, err)
	}

	return usr, nil
}
