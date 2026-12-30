package handler

import (
	"context"
	"net/http"
	"time"

	"github.com/gorilla/handlers"
	"github.com/gorilla/mux"

	"github.com/linksort/linksort/agent"
	"github.com/linksort/linksort/analyze"
	"github.com/linksort/linksort/appstore"
	"github.com/linksort/linksort/assistant"
	"github.com/linksort/linksort/billing"
	"github.com/linksort/linksort/controller"
	"github.com/linksort/linksort/db"
	billinghandler "github.com/linksort/linksort/handler/billing"
	"github.com/linksort/linksort/handler/conversation"
	"github.com/linksort/linksort/handler/docs"
	"github.com/linksort/linksort/handler/folder"
	"github.com/linksort/linksort/handler/frontend"
	"github.com/linksort/linksort/handler/link"
	"github.com/linksort/linksort/handler/mcp"
	"github.com/linksort/linksort/handler/middleware"
	"github.com/linksort/linksort/handler/oauth"
	"github.com/linksort/linksort/handler/user"
	"github.com/linksort/linksort/log"
	"github.com/linksort/linksort/magic"
	"github.com/linksort/linksort/model"
	"github.com/linksort/linksort/payload"
)

type Config struct {
	Transactor        db.Transactor
	UserStore         model.UserStore
	LinkStore         model.LinkStore
	ConversationStore model.ConversationStore
	Magic             *magic.Client
	Email             interface {
		SendForgotPassword(context.Context, *model.User, string) error
	}
	Analyzer interface {
		Do(context.Context, *analyze.Request) (*analyze.Response, error)
		GatherCorpus(context.Context, string) (*analyze.Response, error)
		Summarize(context.Context, string) (string, error)
	}
	BedrockClient         agent.ConverseStreamProvider
	FrontendProxyHostname string
	FrontendProxyPort     string
	IsProd                bool
	Billing               BillingConfig
}

// BillingConfig configures billing. The zero value means billing is off:
// every user has every feature and the billing endpoints answer 404.
type BillingConfig struct {
	// Provider is Stripe or the fake. Nil means billing is off.
	Provider billing.Provider
	// EventStore records processed webhook events.
	EventStore model.BillingEventStore
	// UserStore is the store's billing side; usually the same value as
	// Config.UserStore.
	UserStore         model.BillingUserStore
	PriceID           string
	WebhookSecret     string
	GrandfatherBefore time.Time
	TrialFrom         time.Time
	// AppURL is the scheme and host the provider redirects back to.
	AppURL string
	// Prices caches the price shown to clients. Optional.
	Prices interface{ Price() *model.Price }
	// AppStore configures App Store purchases. Nil means they are off.
	AppStore *controller.AppStore
}

// NewBilling returns the controller that New uses for the same config. It keeps
// no state, so the server's background jobs can have their own.
func NewBilling(c BillingConfig) *controller.Billing {
	b := &controller.Billing{
		Store:         c.UserStore,
		EventStore:    c.EventStore,
		Provider:      c.Provider,
		PriceID:       c.PriceID,
		WebhookSecret: c.WebhookSecret,
		AppURL:        c.AppURL,
		AppStore:      c.AppStore,
	}
	if c.Provider != nil {
		b.Entitlements = &billing.Entitlements{
			Enabled:           true,
			GrandfatherBefore: c.GrandfatherBefore,
			TrialFrom:         c.TrialFrom,
			Prices:            c.Prices,
			AppStore:          c.AppStore != nil,
			RefuseSandbox:     c.AppStore != nil && c.AppStore.Clients[appstore.Sandbox] == nil,
		}
	}

	return b
}

func New(c *Config) http.Handler {
	router := mux.NewRouter()
	router.PathPrefix("/docs").HandlerFunc(docs.Handler()).Methods("GET")

	// Billing. Every controller reads users through a store that adds the
	// computed plan, features and billing view, so the user object looks
	// the same in every response.
	billingC := NewBilling(c.Billing)
	entitlements := billingC.Entitlements

	cfg := *c
	cfg.UserStore = billing.WithEntitlements(c.UserStore, entitlements)
	c = &cfg

	var fakeHandler http.Handler
	if fake, ok := c.Billing.Provider.(*billing.Fake); ok && !c.IsProd {
		fake.Deliver = billingC.HandleWebhook
		fakeHandler = fake.Handler()
	}

	// Controllers
	userC := &controller.User{
		Store:     c.UserStore,
		LinkStore: c.LinkStore,
		Magic:     c.Magic,
		Email:     c.Email,
		Billing:   billingC,
	}
	authC := &controller.Auth{Store: c.UserStore}
	linkC := &controller.Link{
		Store:        c.LinkStore,
		Analyzer:     c.Analyzer,
		UserStore:    c.UserStore,
		Transactor:   c.Transactor,
		Entitlements: entitlements,
	}
	folderC := &controller.Folder{Store: c.UserStore, Transactor: c.Transactor}
	oauthC := &controller.OAuth{Store: c.UserStore}
	sessionC := &controller.Session{Store: c.UserStore}
	conversationC := &controller.Conversation{
		UserStore:         c.UserStore,
		LinkStore:         c.LinkStore,
		ConversationStore: c.ConversationStore,
		Transactor:        c.Transactor,
		Entitlements:      entitlements,
		AssistantClient: &assistant.Client{
			LinkController:   linkC,
			FolderController: folderC,
			BedrockClient:    c.BedrockClient,
		},
	}

	// API Routes
	api := router.PathPrefix("/api").Subrouter()
	api.NotFoundHandler = http.HandlerFunc(notFound)

	api.PathPrefix("/users").Handler(wrap(user.Handler(&user.Config{
		AuthController:    authC,
		UserController:    userC,
		SessionController: sessionC,
		CSRF:              c.Magic,
	})))
	api.PathPrefix("/links").Handler(wrap(link.Handler(&link.Config{
		AuthController: authC,
		LinkController: linkC,
		CSRF:           c.Magic,
	})))
	api.PathPrefix("/folders").Handler(wrap(folder.Handler(&folder.Config{
		AuthController:   authC,
		FolderController: folderC,
		CSRF:             c.Magic,
	})))
	api.PathPrefix("/conversations").Handler(wrap(conversation.Handler(&conversation.Config{
		AuthController:         authC,
		ConversationController: conversationC,
		CSRF:                   c.Magic,
	})))
	api.PathPrefix("/billing").Handler(wrap(billinghandler.Handler(&billinghandler.Config{
		BillingController: billingC,
		AuthController:    authC,
		CSRF:              c.Magic,
		FakeHandler:       fakeHandler,
	})))
	router.PathPrefix("/oauth").Handler(oauth.Handler(&oauth.Config{
		AuthController:  authC,
		OAuthController: oauthC,
		CSRF:            c.Magic,
	}))

	// The MCP endpoint lives at the root, not under /api, because that is
	// where MCP clients expect it. It is matched exactly so that everything
	// else falls through to the frontend.
	router.Path(mcp.Path).Handler(wrapWithCORS(mcp.Handler(&mcp.Config{
		AuthController:   authC,
		LinkController:   linkC,
		FolderController: folderC,
	}), mcp.AllowedHeaders, mcp.IsAllowedOrigin))

	// Frontend Routes
	if c.IsProd {
		router.PathPrefix("/").Handler(frontend.Server(&frontend.Config{
			AuthController: authC,
			Magic:          c.Magic,
		}))
	} else {
		router.PathPrefix("/").Handler(frontend.ReverseProxy(&frontend.Config{
			AuthController:        authC,
			Magic:                 c.Magic,
			FrontendProxyHostname: c.FrontendProxyHostname,
			FrontendProxyPort:     c.FrontendProxyPort,
		}))
	}

	return log.WithAccessLogging(middleware.WithPanicHandling(router))
}

func wrap(h *mux.Router) http.Handler {
	return wrapWithCORS(h, []string{"Content-Type", "Authorization"}, middleware.IsExtensionOrigin)
}

func wrapWithCORS(h *mux.Router, allowedHeaders []string, isAllowedOrigin func(string) bool) http.Handler {
	h.NotFoundHandler = http.HandlerFunc(notFound)
	h.MethodNotAllowedHandler = http.HandlerFunc(methodNotAllowed)

	return handlers.CORS(
		handlers.AllowedHeaders(allowedHeaders),
		handlers.AllowedOriginValidator(isAllowedOrigin),
	)(h)
}

func notFound(w http.ResponseWriter, r *http.Request) {
	payload.Write(w, r, map[string]string{"message": "Not found"}, http.StatusNotFound)
}

func methodNotAllowed(w http.ResponseWriter, r *http.Request) {
	payload.Write(w, r, map[string]string{"message": "Method not allowed"}, http.StatusMethodNotAllowed)
}
