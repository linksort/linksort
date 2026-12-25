package main

import (
	"crypto/x509"
	"encoding/pem"
	"fmt"
	"os"
	"strconv"
	"strings"

	"github.com/linksort/linksort/appstore"
	"github.com/linksort/linksort/controller"
)

// appStoreConfig reads the settings for App Store purchases:
//
//	APPLE_BUNDLE_ID        the app's bundle ID
//	APPLE_APP_ID           the app's numeric ID (App Store Connect calls it Apple ID)
//	APPLE_PRODUCT_IDS      every product ID ever sold, separated by commas; the first is on sale
//	APPLE_IAP_ISSUER_ID    issuer ID of the In-App Purchase key
//	APPLE_IAP_KEY_ID       its key ID
//	APPLE_IAP_PRIVATE_KEY  contents of its .p8 file; \n may stand for a line break
//	APPLE_ACCEPT_SANDBOX   true or false: accept purchases by App Review, TestFlight and testers
//
// Two more are for tests, and refused in production:
//
//	APPLE_TEST_CERTIFICATE_FILE  certificate of Xcode's local store or of a fake App Store
//	APPLE_TEST_API_URL           server to use instead of Apple's
//
// It returns nil if none is set, and an error if only some are.
func appStoreConfig(getenv func(string, string) string, isProd bool) (*controller.AppStore, error) {
	env := map[string]string{}
	var missing []string
	for _, name := range []string{
		"APPLE_BUNDLE_ID", "APPLE_APP_ID", "APPLE_PRODUCT_IDS", "APPLE_IAP_ISSUER_ID",
		"APPLE_IAP_KEY_ID", "APPLE_IAP_PRIVATE_KEY", "APPLE_ACCEPT_SANDBOX",
	} {
		if v := strings.TrimSpace(getenv(name, "")); v != "" {
			env[name] = v
		} else {
			missing = append(missing, name)
		}
	}
	certFile, apiURL := getenv("APPLE_TEST_CERTIFICATE_FILE", ""), getenv("APPLE_TEST_API_URL", "")

	switch {
	case isProd && (certFile != "" || apiURL != ""):
		return nil, fmt.Errorf("billing: APPLE_TEST_CERTIFICATE_FILE and APPLE_TEST_API_URL are not allowed when PRODUCTION=1")
	case len(env) == 0 && certFile == "" && apiURL == "":
		return nil, nil
	case len(missing) > 0:
		return nil, fmt.Errorf("billing: App Store purchases need %s", strings.Join(missing, ", "))
	}

	appID, err := strconv.ParseInt(env["APPLE_APP_ID"], 10, 64)
	if err != nil || appID <= 0 {
		return nil, fmt.Errorf("billing: APPLE_APP_ID must be a number, got %q", env["APPLE_APP_ID"])
	}

	var productIDs []string
	for _, id := range strings.Split(env["APPLE_PRODUCT_IDS"], ",") {
		if id = strings.TrimSpace(id); id == "" {
			return nil, fmt.Errorf("billing: APPLE_PRODUCT_IDS has an empty product ID")
		}
		productIDs = append(productIDs, id)
	}

	servers := []appstore.Environment{appstore.Production}
	switch strings.ToLower(env["APPLE_ACCEPT_SANDBOX"]) {
	case "true":
		servers = append(servers, appstore.Sandbox)
	case "false":
	default:
		return nil, fmt.Errorf("billing: APPLE_ACCEPT_SANDBOX must be true or false, got %q", env["APPLE_ACCEPT_SANDBOX"])
	}

	cfg := appstore.VerifierConfig{
		BundleID:      env["APPLE_BUNDLE_ID"],
		AppAppleID:    appID,
		ProductIDs:    productIDs,
		Environments:  servers,
		NonProduction: !isProd,
	}
	if certFile != "" {
		cert, err := readCertificate(certFile)
		if err != nil {
			return nil, fmt.Errorf("billing: APPLE_TEST_CERTIFICATE_FILE: %w", err)
		}
		cfg.TestCertificates = []*x509.Certificate{cert}
		cfg.Environments = append(cfg.Environments[:len(servers):len(servers)], appstore.Xcode)
	}
	verifier, err := appstore.NewVerifier(cfg)
	if err != nil {
		return nil, fmt.Errorf("billing: %w", err)
	}

	clients := map[appstore.Environment]*appstore.Client{}
	for _, server := range servers {
		clients[server], err = appstore.NewClient(appstore.ClientConfig{
			Environment: server,
			IssuerID:    env["APPLE_IAP_ISSUER_ID"],
			KeyID:       env["APPLE_IAP_KEY_ID"],
			PrivateKey:  []byte(strings.ReplaceAll(env["APPLE_IAP_PRIVATE_KEY"], `\n`, "\n")),
			BaseURL:     apiURL,
		}, verifier)
		if err != nil {
			return nil, fmt.Errorf("billing: APPLE_IAP_PRIVATE_KEY: %w", err)
		}
	}

	return &controller.AppStore{ProductID: productIDs[0], Verifier: verifier, Clients: clients}, nil
}

// readCertificate reads a certificate in PEM or, as Xcode saves it, DER.
func readCertificate(file string) (*x509.Certificate, error) {
	b, err := os.ReadFile(file)
	if err != nil {
		return nil, err
	}
	if block, _ := pem.Decode(b); block != nil {
		b = block.Bytes
	}

	return x509.ParseCertificate(b)
}
