package billing

import (
	"context"

	"github.com/linksort/linksort/model"
)

// UserStore wraps a user store so that every user it returns carries her
// computed plan, features and billing view. The app wires every controller
// to this store, which is how the user object has the same fields in every
// response (GET /api/users, sign-in, the page bootstrap data, and so on).
type UserStore struct {
	model.UserStore
	Entitlements *Entitlements
}

// WithEntitlements wraps s.
func WithEntitlements(s model.UserStore, e *Entitlements) *UserStore {
	return &UserStore{UserStore: s, Entitlements: e}
}

func (s *UserStore) decorate(u *model.User, err error) (*model.User, error) {
	if err == nil {
		s.Entitlements.Decorate(u)
	}

	return u, err
}

func (s *UserStore) GetUserBySessionID(ctx context.Context, id string) (*model.User, error) {
	return s.decorate(s.UserStore.GetUserBySessionID(ctx, id))
}

func (s *UserStore) GetUserByToken(ctx context.Context, t string) (*model.User, error) {
	return s.decorate(s.UserStore.GetUserByToken(ctx, t))
}

func (s *UserStore) GetUserByEmail(ctx context.Context, e string) (*model.User, error) {
	return s.decorate(s.UserStore.GetUserByEmail(ctx, e))
}

func (s *UserStore) CreateUser(ctx context.Context, u *model.User) (*model.User, error) {
	return s.decorate(s.UserStore.CreateUser(ctx, u))
}

func (s *UserStore) UpdateUser(ctx context.Context, u *model.User) (*model.User, error) {
	return s.decorate(s.UserStore.UpdateUser(ctx, u))
}
