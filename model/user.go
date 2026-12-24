package model

import (
	"context"
	"time"

	"go.mongodb.org/mongo-driver/bson/primitive"
	"golang.org/x/crypto/bcrypt"

	"github.com/linksort/linksort/errors"
	"github.com/linksort/linksort/random"
)

type User struct {
	Key                primitive.ObjectID `json:"-" bson:"_id,omitempty"`
	ID                 string             `json:"id"`
	Email              string             `json:"email"`
	FirstName          string             `json:"firstName"`
	LastName           string             `json:"lastName"`
	CreatedAt          time.Time          `json:"createdAt"`
	UpdatedAt          time.Time          `json:"updatedAt"`
	SessionID          string             `json:"-" bson:"sessionId,omitempty"`
	SessionExpiry      time.Time          `json:"-" bson:"sessionExpiry,omitempty"`
	PasswordDigest     string             `json:"-" bson:"passwordDigest"`
	Token              string             `json:"token"`
	FolderTree         *Folder            `json:"folderTree"`
	TagTree            *TagNode           `json:"tagTree"`
	UserTags           UserTags           `json:"userTags"`
	HasSeenWelcomeTour bool               `json:"hasSeenWelcomeTour"`
	LastLinkReviewAt   time.Time          `json:"lastLinkReviewAt" bson:"lastLinkReviewAt,omitempty"`
	AIConsent          *AIConsent         `json:"aiConsent" bson:"aiConsent,omitempty"`
	// BillingState is server-managed and never part of the JSON; see
	// BillingState.
	BillingState *BillingState `json:"-" bson:"billing,omitempty"`
	// AppStore is server-managed and never part of the JSON; see
	// AppStoreState.
	AppStore *AppStoreState `json:"-" bson:"appStore,omitempty"`

	// Plan, Features and Billing are computed from BillingState, AppStore, the
	// account's age and the server's billing configuration by
	// billing.Entitlements.Decorate whenever a user is loaded. They are
	// never stored.
	Plan     Plan             `json:"plan,omitempty" bson:"-"`
	Features map[Feature]bool `json:"features,omitempty" bson:"-"`
	Billing  *BillingView     `json:"billing,omitempty" bson:"-"`
}

type UserStore interface {
	GetAIConsent(context.Context, primitive.ObjectID) (*AIConsent, error)
	SetAIConsent(context.Context, *User, bool) error
	GetUserBySessionID(context.Context, string) (*User, error)
	GetUserByToken(context.Context, string) (*User, error)
	GetUserByEmail(context.Context, string) (*User, error)
	CreateUser(context.Context, *User) (*User, error)
	UpdateUser(context.Context, *User) (*User, error)
	DeleteUser(context.Context, *User) error
}

// AIConsent is nil until the user answers. Older clients don't ask, so
// only an explicit refusal disables AI on the account.
type AIConsent struct {
	Allowed    bool      `json:"allowed" bson:"allowed"`
	AnsweredAt time.Time `json:"answeredAt" bson:"answeredAt"`
}

func (a *AIConsent) Declined() bool {
	return a != nil && !a.Allowed
}

func NewPasswordDigest(passwd string) (string, error) {
	op := errors.Op("model.NewPasswordDigest()")

	hash, err := bcrypt.GenerateFromPassword([]byte(passwd), 10)
	if err != nil {
		return "", errors.E(op, err)
	}

	return string(hash), nil
}

func (u *User) CheckPassword(passwd string) bool {
	err := bcrypt.CompareHashAndPassword([]byte(u.PasswordDigest), []byte(passwd))

	return err == nil
}

func (u *User) IsSessionExpired() bool {
	return u.SessionExpiry.Before(time.Now())
}

func (u *User) RefreshSession() {
	u.SessionID = random.Token()
	u.SessionExpiry = time.Now().Add(time.Hour * time.Duration(24*90))
}
