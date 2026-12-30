package main

import (
	"context"
	"fmt"
	"net/http"
	"os"
	"os/signal"
	"time"

	"github.com/aws/aws-sdk-go-v2/config"
	"github.com/aws/aws-sdk-go-v2/credentials/stscreds"
	"github.com/aws/aws-sdk-go-v2/service/bedrockruntime"
	"github.com/aws/aws-sdk-go-v2/service/cloudwatchlogs"
	"github.com/aws/aws-sdk-go-v2/service/sts"
	"github.com/getsentry/raven-go"

	"github.com/linksort/linksort/agent"
	"github.com/linksort/linksort/analyze"
	"github.com/linksort/linksort/appstore"
	"github.com/linksort/linksort/db"
	"github.com/linksort/linksort/email"
	"github.com/linksort/linksort/errors"
	"github.com/linksort/linksort/handler"
	"github.com/linksort/linksort/log"
	"github.com/linksort/linksort/magic"
)

// @title					Linksort API
// @version					1.0
// @description				Linksort API documentation
// @termsOfService			https://linksort.com/terms

// @license.name				Elastic License 2.0
// @license.url				https://github.com/linksort/linksort/blob/main/LICENSE

// @contact.name				Linksort Support
// @contact.url				https://linksort.com
// @contact.email				alex@linksort.com

// @host					linksort.com
// @BasePath				/api
// @schemes					https
// @accept					json
// @produce					json

// @securityDefinitions.apikey	ApiKeyAuth
// @in					header
// @name					Authorization
// @description				Bearer token. Your token can be found on Linksort's account page. Example: Bearer \<token\>
func main() {
	ctx := context.Background()
	isProd := getenv("PRODUCTION", "1") == "1"

	// Setup AWS creds
	awsCfg, err := config.LoadDefaultConfig(ctx, config.WithRegion("us-east-1"))
	if err != nil {
		panic(err)
	}
	// When LOG_PUTTER is set, assume that role for CloudWatch Logs and
	// Bedrock; otherwise (e.g. local development) use the default credential
	// chain directly.
	var withCreds func(o *bedrockruntime.Options)
	var withCredsLogs func(o *cloudwatchlogs.Options)
	if roleARN := os.Getenv("LOG_PUTTER"); roleARN != "" {
		stsC := sts.NewFromConfig(awsCfg)
		provider := stscreds.NewAssumeRoleProvider(stsC, roleARN)
		withCreds = func(o *bedrockruntime.Options) { o.Credentials = provider }
		withCredsLogs = func(o *cloudwatchlogs.Options) { o.Credentials = provider }
	} else {
		withCreds = func(o *bedrockruntime.Options) {}
		withCredsLogs = func(o *cloudwatchlogs.Options) {}
	}

	// Setup CloudwatchLogs
	cwlogsClient := cloudwatchlogs.NewFromConfig(awsCfg, withCredsLogs)

	// Setup Bedrock
	bedrockClient := bedrockruntime.NewFromConfig(awsCfg, withCreds)

	// Configure the logger
	log.ConfigureGlobalLogger(ctx, isProd, cwlogsClient)
	defer log.CleanUp()

	// Setup Sentry for error reporting
	raven.SetDSN(getenv("SENTRY_DSN", ""))
	raven.SetRelease(getenv("RELEASE", ""))

	// Bootstrap the database
	mongo, err := db.NewMongoClient(ctx, getenv("DB_CONNECTION", "mongodb://localhost"))
	if err != nil {
		log.Fatal(err)
	}
	defer mongo.Disconnect(ctx)

	// Bootstrap the analyzer
	analyzer, err := analyze.New(ctx, bedrockClient)
	if err != nil {
		log.Fatal(err)
	}
	defer analyzer.Close()

	// Create the server instance
	port := getenv("PORT", "8080")
	userStore := db.NewUserStore(mongo)

	// Configure billing (off unless a provider is configured)
	billingCfg, err := billingConfig(getenv, isProd, port, userStore, mongo)
	if err != nil {
		log.Fatal(err)
	}

	if billingCfg.Provider == nil {
		log.Print("Billing is off; every user has every feature")
	} else if billingCfg.GrandfatherBefore.IsZero() {
		log.Print("WARNING: Billing is on with no grandfathering (BILLING_GRANDFATHER_BEFORE is unset); existing users without a subscription are on the free plan")
	} else {
		log.Printf("Billing is on; accounts created before %s are grandfathered",
			billingCfg.GrandfatherBefore.UTC().Format(time.RFC3339))
	}

	if !billingCfg.TrialFrom.IsZero() {
		log.Printf("Accounts created from %s on start with a free trial",
			billingCfg.TrialFrom.UTC().Format(time.RFC3339))
	}

	jobs, stopJobs := context.WithCancel(ctx)
	defer stopJobs()

	if billingCfg.AppStore != nil {
		_, sandbox := billingCfg.AppStore.Clients[appstore.Sandbox]
		log.Printf("App Store purchases are on (sandbox accepted: %t)", sandbox)

		go handler.NewBilling(billingCfg).RunAppStoreResync(jobs)
	}

	srv := http.Server{
		Handler: handler.New(&handler.Config{
			Transactor:            db.NewTxnClient(mongo),
			UserStore:             userStore,
			LinkStore:             db.NewLinkStore(mongo),
			ConversationStore:     db.NewConversationStore(mongo),
			Magic:                 magic.New(getenv("APP_SECRET", "")),
			Email:                 email.New(getenv("MAILGUN_KEY", "")),
			Analyzer:              analyzer,
			BedrockClient:         agent.AdaptBedrock(bedrockClient),
			FrontendProxyHostname: getenv("FRONTEND_HOSTNAME", "localhost"),
			FrontendProxyPort:     getenv("FRONTEND_PORT", "3000"),
			IsProd:                isProd,
			Billing:               billingCfg,
		}),
		ReadTimeout:  time.Duration(5 * time.Second),
		WriteTimeout: time.Duration(120 * time.Second),
		Addr:         fmt.Sprintf(":%s", port),
	}

	// Handle shutdown properly
	go func() {
		signalC := make(chan os.Signal, 1)
		signal.Notify(signalC, os.Interrupt)
		defer signal.Stop(signalC)

		<-signalC
		srv.Shutdown(ctx)
	}()

	log.Printf("Listening on port :%s", port)

	// Start serving
	if err := srv.ListenAndServe(); !errors.Is(err, http.ErrServerClosed) {
		log.Alarm(err)
		log.Panicf("ListenAndServe: %v", err)
	}

	log.Print("Bye")
}

func getenv(name, fallback string) string {
	if val, ok := os.LookupEnv(name); ok {
		return val
	}

	return fallback
}
