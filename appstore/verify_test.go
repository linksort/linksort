package appstore_test

import (
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/x509"
	"encoding/base64"
	"encoding/json"
	"errors"
	"os"
	"strings"
	"testing"
	"time"

	"github.com/linksort/linksort/appstore"
	"github.com/linksort/linksort/appstore/appstoretest"
)

func newVerifier(t *testing.T, cfg appstore.VerifierConfig) *appstore.Verifier {
	t.Helper()
	v, err := appstore.NewVerifier(cfg)
	if err != nil {
		t.Fatal(err)
	}

	return v
}

// checkErr checks that err is want and, so that a case can't pass for the wrong
// reason, that it says reason.
func checkErr(t *testing.T, err, want error, reason string) {
	t.Helper()
	if !errors.Is(err, want) || !strings.Contains(err.Error(), reason) {
		t.Errorf("err = %v, want %v with %q", err, want, reason)
	}
}

func TestVerifyTransaction(t *testing.T) {
	store := appstoretest.New(t)
	v := newVerifier(t, store.VerifierConfig())

	for _, env := range []appstore.Environment{appstore.Production, appstore.Sandbox} {
		want := appstoretest.NewSubscription(env, "1000").Transaction
		got, err := v.Transaction(store.Chain.Sign(want))
		if err != nil {
			t.Fatalf("%s: %v", env, err)
		}
		if got.Environment != env || got.TransactionID != "1000" || !got.ExpiresDate.Equal(want.ExpiresDate.Time) {
			t.Errorf("%s: got %+v, want %+v", env, got, want)
		}
	}
}

func TestVerifyTransactionRefuses(t *testing.T) {
	store := appstoretest.New(t)
	good := *appstoretest.NewSubscription(appstore.Production, "1000").Transaction
	chain := store.Chain
	leaf, intermediate, root := chain.Certs[0], chain.Certs[1], chain.Certs[2]
	signed := chain.Sign(good)
	parts := strings.Split(signed, ".")

	// sign signs a changed copy of good.
	sign := func(change func(*appstore.Transaction)) string {
		tx := good
		change(&tx)
		return chain.Sign(tx)
	}
	header := func(k string, v any) string {
		return chain.SignWithHeader(good, map[string]any{k: v})
	}
	// badChain signs good with certificates that are trusted but altered.
	var extraRoots []*x509.Certificate
	badChain := func(change func(leaf, intermediate *x509.Certificate)) string {
		c := appstoretest.NewChain(t, change)
		extraRoots = append(extraRoots, c.Root())
		return c.Sign(good)
	}
	forged := good
	forged.ExpiresDate.Time = forged.ExpiresDate.AddDate(50, 0, 0)
	forgedJSON, err := json.Marshal(forged)
	if err != nil {
		t.Fatal(err)
	}
	otherKey, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	untrusted := appstoretest.NewChain(t, nil)

	type M = map[string]any
	invalid := appstore.ErrInvalidSignedData
	tests := []struct {
		name   string
		signed string
		want   error
		reason string
	}{
		{"tampered payload", parts[0] + "." + base64.RawURLEncoding.EncodeToString(forgedJSON) + "." + parts[2], invalid, "signature"},
		{"empty signature", parts[0] + "." + parts[1] + ".", invalid, "signature"},
		{"zero signature", parts[0] + "." + parts[1] + "." + base64.RawURLEncoding.EncodeToString(make([]byte, 64)), invalid, "signature"},
		{"signed with another key", (&appstoretest.Chain{Certs: chain.Certs, Key: otherKey}).Sign(good), invalid, "signature"},

		{"other app", sign(func(tx *appstore.Transaction) { tx.BundleID = "com.example.other" }), appstore.ErrWrongApp, ""},
		{"other product", sign(func(tx *appstore.Transaction) { tx.ProductID = "coins" }), appstore.ErrWrongProduct, ""},
		{"no environment", sign(func(tx *appstore.Transaction) { tx.Environment = "" }), appstore.ErrWrongEnvironment, ""},
		{"Xcode environment", sign(func(tx *appstore.Transaction) { tx.Environment = appstore.Xcode }), appstore.ErrWrongEnvironment, ""},
		{"no ID", sign(func(tx *appstore.Transaction) { tx.OriginalTransactionID = "" }), invalid, "no ID"},

		{"untrusted root", untrusted.Sign(good), invalid, "root certificate isn't trusted"},
		{"untrusted chain with our root", untrusted.SignWithHeader(good, M{"x5c": appstoretest.EncodeCerts(untrusted.Certs[0], untrusted.Certs[1], root)}), invalid, "unknown authority"},
		{"signing certificate expired", sign(func(tx *appstore.Transaction) { tx.SignedDate.Time = leaf.NotBefore.Add(-time.Hour) }), invalid, "expired or is not yet valid"},
		{"intermediate expired", badChain(func(_, i *x509.Certificate) { i.NotAfter = time.Now().Add(-time.Hour) }), invalid, "expired or is not yet valid"},
		{"signing certificate has no marker", badChain(func(l, _ *x509.Certificate) { l.ExtraExtensions = nil }), invalid, "isn't meant for"},
		{"intermediate has no marker", badChain(func(_, i *x509.Certificate) { i.ExtraExtensions = nil }), invalid, "isn't meant for"},
		{"intermediate isn't a CA", badChain(func(_, i *x509.Certificate) { i.IsCA = false; i.KeyUsage = 0 }), invalid, "x509"},

		{"no signed date", sign(func(tx *appstore.Transaction) { tx.SignedDate = appstore.Time{} }), invalid, "no signed date"},
		{"signed in the future", sign(func(tx *appstore.Transaction) { tx.SignedDate.Time = time.Now().Add(time.Hour) }), invalid, "future"},

		{"algorithm none", header("alg", "none"), invalid, "ES256"},
		{"algorithm HS256", header("alg", "HS256"), invalid, "ES256"},
		{"algorithm ES384", header("alg", "ES384"), invalid, "ES256"},
		{"critical header", header("crit", []string{"b64"}), invalid, "critical"},
		{"no certificates", header("x5c", nil), invalid, "number of certificates"},
		{"one certificate", header("x5c", appstoretest.EncodeCerts(leaf)), invalid, "number of certificates"},
		{"two certificates", header("x5c", appstoretest.EncodeCerts(leaf, intermediate)), invalid, "number of certificates"},
		{"four certificates", header("x5c", appstoretest.EncodeCerts(leaf, intermediate, root, root)), invalid, "number of certificates"},
		{"certificates out of order", header("x5c", appstoretest.EncodeCerts(leaf, root, intermediate)), invalid, "root certificate isn't trusted"},
		{"garbage certificate", header("x5c", []string{"AAAA", "AAAA", "AAAA"}), invalid, "can't be parsed"},

		{"too large", signed + strings.Repeat("A", appstore.MaxSignedBytes), invalid, "too large"},
		{"empty", "", invalid, "compact form"},
		{"four parts", signed + ".AAAA", invalid, "compact form"},
		{"not base64", "!." + parts[1] + "." + parts[2], invalid, "base64url"},
		{"payload isn't an object", chain.Sign("secret"), invalid, "can't be decoded"},
	}

	cfg := store.VerifierConfig()
	cfg.TestCertificates = append(cfg.TestCertificates, extraRoots...)
	v := newVerifier(t, cfg)
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			tx, err := v.Transaction(tt.signed)
			checkErr(t, err, tt.want, tt.reason)
			if tx != nil {
				t.Errorf("transaction = %+v, want nil", tx)
			}
		})
	}
}

// Apple replaces its signing certificate regularly. What it signed before must
// stay good.
func TestVerifyTransactionAfterCertificateExpires(t *testing.T) {
	store := appstoretest.New(t)
	cfg := store.VerifierConfig()
	cfg.Now = func() time.Time { return time.Now().AddDate(3, 0, 0) }
	v := newVerifier(t, cfg)

	tx := appstoretest.NewSubscription(appstore.Production, "1000").Transaction
	if _, err := v.Transaction(store.Chain.Sign(tx)); err != nil {
		t.Errorf("signed while valid: %v", err)
	}
	tx.SignedDate.Time = time.Now().AddDate(2, 0, 0)
	_, err := v.Transaction(store.Chain.Sign(tx))
	checkErr(t, err, appstore.ErrInvalidSignedData, "expired")
}

func TestVerifyWithoutTestCertificates(t *testing.T) {
	store := appstoretest.New(t)
	cfg := store.VerifierConfig()
	cfg.NonProduction, cfg.TestCertificates = false, nil
	v := newVerifier(t, cfg)

	_, err := v.Transaction(store.Chain.Sign(appstoretest.NewSubscription(appstore.Production, "1").Transaction))
	checkErr(t, err, appstore.ErrInvalidSignedData, "root certificate isn't trusted")
	_, err = v.Transaction(xcodeSample(t))
	checkErr(t, err, appstore.ErrInvalidSignedData, "number of certificates")
}

func TestVerifySandboxOnlyIfAccepted(t *testing.T) {
	store := appstoretest.New(t)
	cfg := store.VerifierConfig()
	cfg.Environments = []appstore.Environment{appstore.Production}
	v := newVerifier(t, cfg)

	_, err := v.Transaction(store.Chain.Sign(appstoretest.NewSubscription(appstore.Sandbox, "1").Transaction))
	checkErr(t, err, appstore.ErrWrongEnvironment, "")
}

func xcodeSample(t *testing.T) string {
	t.Helper()
	b, err := os.ReadFile("testdata/xcode-signed-transaction.txt")
	if err != nil {
		t.Fatal(err)
	}

	return strings.TrimSpace(string(b))
}

func TestVerifyXcodeTransaction(t *testing.T) {
	signed := xcodeSample(t)
	rawHeader, err := base64.RawURLEncoding.DecodeString(strings.Split(signed, ".")[0])
	if err != nil {
		t.Fatal(err)
	}
	var header struct{ X5c [][]byte }
	if err := json.Unmarshal(rawHeader, &header); err != nil {
		t.Fatal(err)
	}
	cert, err := x509.ParseCertificate(header.X5c[0])
	if err != nil {
		t.Fatal(err)
	}
	cfg := appstore.VerifierConfig{
		BundleID:         "com.example.naturelab.backyardbirds.example",
		ProductIDs:       []string{"pass.premium"},
		Environments:     []appstore.Environment{appstore.Xcode},
		NonProduction:    true,
		TestCertificates: []*x509.Certificate{cert},
	}

	tx, err := newVerifier(t, cfg).Transaction(signed)
	if err != nil {
		t.Fatal(err)
	}
	if tx.Environment != appstore.Xcode || tx.SignedDate.UnixMilli() != 1697679936056 {
		t.Errorf("transaction = %+v", tx)
	}

	// Another Mac's certificate isn't trusted.
	cfg.TestCertificates = []*x509.Certificate{appstoretest.NewChain(t, nil).Root()}
	_, err = newVerifier(t, cfg).Transaction(signed)
	checkErr(t, err, appstore.ErrInvalidSignedData, "number of certificates")
}

func TestVerifyNotification(t *testing.T) {
	store := appstoretest.New(t)
	v := newVerifier(t, store.VerifierConfig())
	sub := appstoretest.NewSubscription(appstore.Production, "1000")

	n, err := v.Notification(store.Notify("uuid-1", "DID_RENEW", sub))
	if err != nil {
		t.Fatal(err)
	}
	if n.UUID != "uuid-1" || n.Type != "DID_RENEW" || n.Environment != appstore.Production || n.SignedDate.IsZero() ||
		n.Transaction.OriginalTransactionID != "1000" || n.RenewalInfo.AutoRenewStatus != 1 {
		t.Errorf("notification = %+v", n)
	}
}

func TestVerifyNotificationTargets(t *testing.T) {
	store := appstoretest.New(t)
	v := newVerifier(t, store.VerifierConfig())
	prod := appstoretest.NewSubscription(appstore.Production, "1000")
	sandbox := appstoretest.NewSubscription(appstore.Sandbox, "1000")
	other := appstoretest.NewSubscription(appstore.Production, "2000")

	type M = map[string]any
	app := func(extra M) M {
		m := M{"bundleId": appstoretest.BundleID, "appAppleId": appstoretest.AppAppleID, "environment": "Production"}
		for k, v := range extra {
			m[k] = v
		}
		return m
	}
	tests := []struct {
		name   string
		fields M
		want   error
		reason string
	}{
		{"test notification", M{"data": app(nil)}, nil, ""},
		{"summary", M{"summary": app(nil)}, nil, ""},
		{"app data", M{"appData": app(nil)}, nil, ""},
		{"sandbox without app ID", M{"data": M{"bundleId": appstoretest.BundleID, "environment": "Sandbox"}}, nil, ""},
		{"production without app ID", M{"data": M{"bundleId": appstoretest.BundleID, "environment": "Production"}}, appstore.ErrWrongApp, ""},
		{"other app ID", M{"data": app(M{"appAppleId": 1})}, appstore.ErrWrongApp, ""},
		{"other bundle ID", M{"data": app(M{"bundleId": "x"})}, appstore.ErrWrongApp, ""},
		{"unknown environment", M{"data": app(M{"environment": "LocalTesting"})}, appstore.ErrWrongEnvironment, ""},
		{"no target", M{}, appstore.ErrInvalidSignedData, "which app"},
		{"two targets", M{"data": app(nil), "summary": app(nil)}, appstore.ErrInvalidSignedData, "more than one"},
		{"no UUID", M{"data": app(nil), "notificationUUID": ""}, appstore.ErrInvalidSignedData, "UUID"},
		{"transaction from the sandbox", M{"data": app(M{"signedTransactionInfo": store.Chain.Sign(sandbox.Transaction)})}, appstore.ErrWrongEnvironment, "transaction"},
		{"renewal info from the sandbox", M{"data": app(M{"signedRenewalInfo": store.Chain.Sign(sandbox.RenewalInfo)})}, appstore.ErrWrongEnvironment, "renewal info"},
		{"unsigned transaction", M{"data": app(M{"signedTransactionInfo": "a.b.c"})}, appstore.ErrInvalidSignedData, "transaction"},
		{"mismatched transaction and renewal info", M{"data": app(M{
			"signedTransactionInfo": store.Chain.Sign(prod.Transaction),
			"signedRenewalInfo":     store.Chain.Sign(other.RenewalInfo),
		})}, appstore.ErrInvalidSignedData, "different subscriptions"},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			payload := M{"notificationUUID": "u", "notificationType": "TEST", "signedDate": time.Now().UnixMilli()}
			for k, v := range tt.fields {
				payload[k] = v
			}
			_, err := v.Notification(store.Chain.Sign(payload))
			if tt.want == nil {
				if err != nil {
					t.Error(err)
				}
				return
			}
			checkErr(t, err, tt.want, tt.reason)
		})
	}
}

func TestVerifyRenewalInfo(t *testing.T) {
	store := appstoretest.New(t)
	v := newVerifier(t, store.VerifierConfig())
	info := appstoretest.NewSubscription(appstore.Sandbox, "1000").RenewalInfo

	got, err := v.RenewalInfo(store.Chain.Sign(info))
	if err != nil {
		t.Fatal(err)
	}
	if got.Environment != appstore.Sandbox || !got.RenewalDate.Equal(info.RenewalDate.Time) {
		t.Errorf("got %+v, want %+v", got, info)
	}
	info.ProductID = "coins"
	_, err = v.RenewalInfo(store.Chain.Sign(info))
	checkErr(t, err, appstore.ErrWrongProduct, "")
}

func TestNewVerifierRefuses(t *testing.T) {
	store := appstoretest.New(t)
	tests := []struct {
		name   string
		change func(*appstore.VerifierConfig)
		reason string
	}{
		{"test certificates in production", func(c *appstore.VerifierConfig) { c.NonProduction = false }, "TestCertificates must not"},
		{"Xcode in production", func(c *appstore.VerifierConfig) {
			c.NonProduction, c.TestCertificates = false, nil
			c.Environments = []appstore.Environment{appstore.Xcode}
		}, "Xcode environment must not"},
		{"production without app ID", func(c *appstore.VerifierConfig) { c.AppAppleID = 0 }, "AppAppleID"},
		{"no bundle ID", func(c *appstore.VerifierConfig) { c.BundleID = "" }, "BundleID"},
		{"no products", func(c *appstore.VerifierConfig) { c.ProductIDs = nil }, "ProductIDs"},
		{"no environments", func(c *appstore.VerifierConfig) { c.Environments = nil }, "Environments"},
		{"unknown environment", func(c *appstore.VerifierConfig) { c.Environments = []appstore.Environment{"LocalTesting"} }, "unknown environment"},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			cfg := store.VerifierConfig()
			tt.change(&cfg)
			if _, err := appstore.NewVerifier(cfg); err == nil || !strings.Contains(err.Error(), tt.reason) {
				t.Errorf("err = %v, want one with %q", err, tt.reason)
			}
		})
	}
}

// Xcode signs with one certificate and the App Store with three. Neither may
// sign for the other's environment.
func TestVerifyKeepsXcodeApart(t *testing.T) {
	store := appstoretest.New(t)
	xcode := &appstoretest.Chain{Certs: store.Chain.Certs[:1], Key: store.Chain.Key}
	cfg := store.VerifierConfig()
	cfg.Environments = append(cfg.Environments, appstore.Xcode)
	cfg.TestCertificates = append(cfg.TestCertificates, xcode.Root())
	v := newVerifier(t, cfg)
	prod := appstoretest.NewSubscription(appstore.Production, "1").Transaction
	local := appstoretest.NewSubscription(appstore.Xcode, "1").Transaction

	if _, err := v.Transaction(xcode.Sign(local)); err != nil {
		t.Errorf("Xcode signing for Xcode: %v", err)
	}
	_, err := v.Transaction(xcode.Sign(prod))
	checkErr(t, err, appstore.ErrWrongEnvironment, "")
	_, err = v.Transaction(store.Chain.Sign(local))
	checkErr(t, err, appstore.ErrWrongEnvironment, "")

	local.SignedDate.Time = xcode.Root().NotBefore.Add(-time.Hour)
	_, err = v.Transaction(xcode.Sign(local))
	checkErr(t, err, appstore.ErrInvalidSignedData, "wasn't valid")
}
