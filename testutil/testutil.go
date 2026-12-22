package testutil

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io/ioutil"
	"log"
	"net/http"
	"os"
	"strings"
	"sync"
	"testing"
	"time"

	raven "github.com/getsentry/raven-go"
	"github.com/icrowley/fake"

	"github.com/linksort/linksort/analyze"
	"github.com/linksort/linksort/controller"
	"github.com/linksort/linksort/db"
	"github.com/linksort/linksort/email"
	"github.com/linksort/linksort/errors"
	"github.com/linksort/linksort/handler"
	"github.com/linksort/linksort/handler/folder"
	"github.com/linksort/linksort/handler/user"
	"github.com/linksort/linksort/magic"
	"github.com/linksort/linksort/model"
	"github.com/linksort/linksort/random"
	"go.mongodb.org/mongo-driver/mongo"
)

// nolint
var (
	_once              sync.Once
	_closer            func() error
	_h                 http.Handler
	_config            *handler.Config
	_mongo             *mongo.Client
	_userStore         model.UserStore
	_linkStore         model.LinkStore
	_conversationStore model.ConversationStore
	_magic             = magic.New("test-secret")
	_email             = email.NewLogger()
	_txnClient         db.Transactor
	_analyzer          = analyze.NewTestClient()
	_mockBedrock       = &MockBedrockClient{}
)

func Handler() http.Handler {
	_once.Do(func() {
		op := errors.Op("testutil.Handler")
		ctx := context.Background()

		mongo, err := db.NewMongoClient(ctx, getenv("DB_CONNECTION", "mongodb://localhost:27017"))
		if err != nil {
			log.Fatal(err)
		}

		if err := mongo.Database("test").Drop(ctx); err != nil {
			log.Print(errors.E(op, err))
		}

		if err := db.SetupIndexes(ctx, mongo); err != nil {
			log.Print(errors.E(op, err))
		}

		_closer = func() error {
			if err := mongo.Database("test").Drop(ctx); err != nil {
				return err
			}

			return mongo.Disconnect(ctx)
		}
		_mongo = mongo
		_txnClient = db.NewTxnClient(mongo)
		_userStore = db.NewUserStore(mongo)
		_linkStore = db.NewLinkStore(mongo)
		_conversationStore = db.NewConversationStore(mongo)
		_config = &handler.Config{
			Transactor:        _txnClient,
			UserStore:         _userStore,
			LinkStore:         _linkStore,
			ConversationStore: _conversationStore,
			Magic:             _magic,
			Email:             _email,
			Analyzer:          _analyzer,
			BedrockClient:     _mockBedrock,
		}
		_h = handler.New(_config)
	})

	return _h
}

// HandlerWith returns a handler that is wired like the shared one except for
// the changes that the given function makes to its config. Tests use it to
// swap a dependency, such as a store, for one that misbehaves on purpose.
func HandlerWith(change func(*handler.Config)) http.Handler {
	_ = Handler()

	c := *_config
	change(&c)

	return handler.New(&c)
}

// CaptureAlarms records the alarms that are raised from now until the end of
// the test instead of sending them anywhere. The returned function waits for
// the alarms raised so far and returns their messages.
func CaptureAlarms(t *testing.T) func() []string {
	t.Helper()

	reports := CaptureReports(t)

	return func() []string {
		packets := reports()
		messages := make([]string, len(packets))

		for i, p := range packets {
			messages[i] = p.Message
		}

		return messages
	}
}

// CaptureReports is like CaptureAlarms, but the returned function returns
// the whole reports that would have gone to Sentry.
func CaptureReports(t *testing.T) func() []*raven.Packet {
	t.Helper()

	// Let alarms that are already on their way out finish first.
	raven.Wait()

	rec := new(alarmRecorder)
	sentry := raven.DefaultClient.Transport
	raven.DefaultClient.Transport = rec

	t.Cleanup(func() {
		raven.Wait()
		raven.DefaultClient.Transport = sentry
	})

	return func() []*raven.Packet {
		raven.Wait()

		rec.mu.Lock()
		defer rec.mu.Unlock()

		return append([]*raven.Packet(nil), rec.packets...)
	}
}

// alarmRecorder is a raven.Transport that keeps the events it is asked to
// send.
type alarmRecorder struct {
	mu      sync.Mutex
	packets []*raven.Packet
}

func (a *alarmRecorder) Send(_, _ string, packet *raven.Packet) error {
	a.mu.Lock()
	defer a.mu.Unlock()

	a.packets = append(a.packets, packet)

	return nil
}

// Mongo returns the shared Mongo client so tests can inspect collections and
// indexes directly.
func Mongo() *mongo.Client {
	_ = Handler()

	return _mongo
}

// Bedrock returns the shared mock Bedrock client so tests can script replies.
// Call its Reset method when done to restore default behavior.
func Bedrock() *MockBedrockClient {
	return _mockBedrock
}

// Analyzer returns the shared test analyzer so tests can intercept async
// GatherCorpus calls. Clear any installed hook when done.
func Analyzer() *analyze.TestClient {
	return _analyzer
}

// GetUser re-fetches a user from the store.
func GetUser(t *testing.T, ctx context.Context, email string) *model.User {
	t.Helper()

	u, err := _userStore.GetUserByEmail(ctx, email)
	if err != nil {
		t.Fatal(err)
	}

	return u
}

func CleanUp() {
	if err := _closer(); err != nil {
		log.Print(errors.E(errors.Op("testutil.CleanUp"), err))
	}
}

func NewUser(t *testing.T, ctx context.Context) (*model.User, string) {
	t.Helper()

	c := controller.User{Store: _userStore}
	pw := fake.Password(8, 20, true, true, true)

	u, err := c.CreateUser(ctx, &user.CreateUserRequest{
		Email:     strings.ToLower(fake.EmailAddress()),
		FirstName: fake.FirstName(),
		LastName:  fake.Language(),
		Password:  pw,
	})
	if err != nil {
		t.Error(err)
	}

	return u, pw
}

func NewLink(t *testing.T, ctx context.Context, u *model.User) *model.Link {
	t.Helper()

	l, err := _linkStore.CreateLink(ctx, &model.Link{
		UserID:      u.ID,
		CreatedAt:   time.Now(),
		UpdatedAt:   time.Now(),
		URL:         fmt.Sprintf("https://%s/%s", fake.DomainName(), random.String(8)),
		Title:       fake.ProductName(),
		Favicon:     fmt.Sprintf("https://%s/favicon.ico", fake.DomainName()),
		Corpus:      fake.Paragraphs(),
		Description: fake.Paragraph(),
		Site:        fake.Company(),
		IsArticle:   true,
	})
	if err != nil {
		t.Error(err)
	}

	return l
}

func NewFolder(
	t *testing.T,
	ctx context.Context,
	u *model.User,
	parentID string,
) *model.Folder {
	t.Helper()

	// fake.Words() repeats itself often enough that a test with several
	// folders would now and then get two with the same name, and the lookup
	// by name below would return the wrong one.
	name := fmt.Sprintf("%s %s", fake.Words(), random.String(8))
	c := controller.Folder{Store: _userStore, Transactor: _txnClient}

	u, err := c.CreateFolder(ctx, u, &folder.CreateFolderRequest{
		ParentID: parentID,
		Name:     name,
	})
	if err != nil {
		t.Error(err)
	}

	return u.FolderTree.FindByName(name)
}

func UpdateUser(t *testing.T, ctx context.Context, u *model.User) *model.User {
	t.Helper()

	u, err := _userStore.UpdateUser(ctx, u)
	if err != nil {
		t.Error(err)
	}

	return u
}

func Magic(t *testing.T) *magic.Client {
	t.Helper()

	return _magic
}

func Email(t *testing.T) *email.Logger {
	t.Helper()

	return _email
}

func getenv(name, fallback string) string {
	if val, ok := os.LookupEnv(name); ok {
		return val
	}

	return fallback
}

func CSRF() string {
	return string(_magic.CSRF())
}

func UserCSRF(sessionID string) string {
	return string(_magic.UserCSRF(sessionID))
}

func NewConversation(t *testing.T, ctx context.Context, u *model.User) (*model.Conversation, error) {
	conv := &model.Conversation{
		UserID:    u.ID,
		CreatedAt: time.Now(),
		UpdatedAt: time.Now(),
		Length:    0,
	}

	conv, err := _conversationStore.CreateConversation(ctx, conv)
	if err != nil {
		return nil, err
	}

	return conv, nil
}

func PrintResponse(t *testing.T) func(*http.Response, *http.Request) error {
	t.Helper()

	return func(res *http.Response, req *http.Request) error {
		op := errors.Op("testutil.PrintResponse")

		b, err := ioutil.ReadAll(res.Body)
		if err != nil {
			return errors.E(op, err)
		}

		err = res.Body.Close()
		if err != nil {
			return errors.E(op, err)
		}

		buf := new(bytes.Buffer)

		err = json.Indent(buf, b, "", "  ")
		if err != nil {
			return errors.E(op, err)
		}

		t.Log(buf.String())

		return nil
	}
}
