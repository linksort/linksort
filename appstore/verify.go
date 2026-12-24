package appstore

import (
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/sha256"
	"crypto/x509"
	_ "embed" // for appleRootDER
	"encoding/asn1"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"math/big"
	"slices"
	"strings"
	"time"
)

// MaxSignedBytes bounds one piece of signed data. A notification, the largest
// kind, holds two others and is a few tens of kilobytes.
const MaxSignedBytes = 256 << 10

// maxClockSkew is how far Apple's clock may be ahead of ours.
const maxClockSkew = time.Minute

// appleRootDER is "Apple Root CA - G3", which App Store signatures chain to.
// It is valid until 2039-04-30.
//
// Source: https://www.apple.com/certificateauthority/AppleRootCA-G3.cer
// SHA-256: 63343abfb89a6a03ebb57e9b3f5fa7be7c4f5c756f3017b3a8c488c3653e9179
//
//go:embed certs/AppleRootCA-G3.cer
var appleRootDER []byte

// Extensions with which Apple marks what a certificate is for. Apple's root
// also signs certificates for other uses, which must not be accepted.
var (
	oidReceiptSigning = asn1.ObjectIdentifier{1, 2, 840, 113635, 100, 6, 11, 1}
	oidIntermediate   = asn1.ObjectIdentifier{1, 2, 840, 113635, 100, 6, 2, 1}
)

// VerifierConfig says what signed data to accept.
type VerifierConfig struct {
	BundleID string
	// AppAppleID is the app's numeric ID in the App Store. It is required to
	// accept Production.
	AppAppleID int64
	ProductIDs []string
	// Environments lists the accepted environments. A production server needs
	// Sandbox too, because App Review and TestFlight buy there.
	Environments []Environment

	// NonProduction must be set to use the test-only settings: TestCertificates
	// and the Xcode environment.
	NonProduction bool
	// TestCertificates are trusted as well as Apple's root. Each is the root of
	// a fake App Store, or the certificate that Xcode signs local StoreKit
	// purchases with (in Xcode: Editor > Save Public Certificate).
	TestCertificates []*x509.Certificate

	// Now overrides time.Now, for tests.
	Now func() time.Time
}

// Verifier checks that data was signed by the App Store for our app.
//
// It works offline, so it doesn't notice when Apple revokes a certificate, and
// old data stays valid. Use what it returns to find out which subscription to
// ask Apple about with Client, not as proof that a subscription is active.
type Verifier struct {
	cfg   VerifierConfig
	roots []*x509.Certificate
}

// NewVerifier returns an error if a setting is missing, or if a test-only
// setting is used without NonProduction.
func NewVerifier(cfg VerifierConfig) (*Verifier, error) {
	switch {
	case cfg.BundleID == "":
		return nil, errors.New("appstore: BundleID is required")
	case len(cfg.ProductIDs) == 0:
		return nil, errors.New("appstore: ProductIDs is required")
	case len(cfg.Environments) == 0:
		return nil, errors.New("appstore: Environments is required")
	case len(cfg.TestCertificates) > 0 && !cfg.NonProduction:
		return nil, errors.New("appstore: TestCertificates must not be used in production")
	}
	for _, env := range cfg.Environments {
		switch env {
		case Production:
			if cfg.AppAppleID == 0 {
				return nil, errors.New("appstore: AppAppleID is required to accept Production")
			}
		case Sandbox:
		case Xcode:
			if !cfg.NonProduction {
				return nil, errors.New("appstore: the Xcode environment must not be used in production")
			}
		default:
			return nil, fmt.Errorf("appstore: unknown environment %q", env)
		}
	}

	root, err := x509.ParseCertificate(appleRootDER)
	if err != nil {
		return nil, fmt.Errorf("appstore: parse Apple's root certificate: %w", err)
	}
	if cfg.Now == nil {
		cfg.Now = time.Now
	}
	// The caller must not be able to change these after the checks above.
	cfg.ProductIDs = slices.Clone(cfg.ProductIDs)
	cfg.Environments = slices.Clone(cfg.Environments)

	return &Verifier{cfg: cfg, roots: append([]*x509.Certificate{root}, cfg.TestCertificates...)}, nil
}

// Transaction verifies a signed transaction.
func (v *Verifier) Transaction(signed string) (*Transaction, error) {
	t := new(Transaction)
	xcode, err := v.decode(signed, t)
	if err != nil {
		return nil, err
	}
	if t.BundleID != v.cfg.BundleID {
		return nil, ErrWrongApp
	}
	if err := v.checkEnvironment(t.Environment, xcode); err != nil {
		return nil, err
	}
	if err := v.checkProduct(t.ProductID); err != nil {
		return nil, err
	}
	if t.TransactionID == "" || t.OriginalTransactionID == "" {
		return nil, invalid("the transaction has no ID")
	}

	return t, nil
}

// RenewalInfo verifies signed renewal information. Apple doesn't put the bundle
// ID in it, so on its own it isn't proof that it is for our app.
func (v *Verifier) RenewalInfo(signed string) (*RenewalInfo, error) {
	r := new(RenewalInfo)
	xcode, err := v.decode(signed, r)
	if err != nil {
		return nil, err
	}
	if err := v.checkEnvironment(r.Environment, xcode); err != nil {
		return nil, err
	}
	if err := v.checkProduct(r.ProductID); err != nil {
		return nil, err
	}

	return r, nil
}

// Notification verifies the signedPayload of a notification, and the
// transaction and renewal information in it.
func (v *Verifier) Notification(signedPayload string) (*Notification, error) {
	type target struct {
		appIdentity
		SignedTransactionInfo string `json:"signedTransactionInfo"`
		SignedRenewalInfo     string `json:"signedRenewalInfo"`
	}
	var p struct {
		UUID       string `json:"notificationUUID"`
		Type       string `json:"notificationType"`
		Subtype    string `json:"subtype"`
		SignedDate Time   `json:"signedDate"`
		// Apple sets one of these. The other kinds it has are for features we
		// don't use.
		Data    *target `json:"data"`
		Summary *target `json:"summary"`
		AppData *target `json:"appData"`
	}
	xcode, err := v.decode(signedPayload, &p)
	if err != nil {
		return nil, err
	}

	var about *target
	for _, t := range []*target{p.Data, p.Summary, p.AppData} {
		if t == nil {
			continue
		}
		if about != nil {
			return nil, invalid("the notification is about more than one thing")
		}
		about = t
	}
	if about == nil {
		return nil, invalid("the notification doesn't say which app it is for")
	}
	if p.UUID == "" {
		return nil, invalid("the notification has no UUID")
	}
	if err := v.checkApp(about.appIdentity, xcode); err != nil {
		return nil, err
	}

	n := &Notification{
		UUID:        p.UUID,
		Type:        p.Type,
		Subtype:     p.Subtype,
		Environment: about.Environment,
		SignedDate:  p.SignedDate.Time,
	}
	n.Transaction, n.RenewalInfo, err = v.pair(about.SignedTransactionInfo, about.SignedRenewalInfo, about.Environment)
	if err != nil {
		return nil, err
	}

	return n, nil
}

// pair verifies a transaction and the renewal information that came with it.
// Either may be absent. Both must be from env and about the same subscription.
func (v *Verifier) pair(signedTransaction, signedRenewal string, env Environment) (*Transaction, *RenewalInfo, error) {
	var (
		t   *Transaction
		r   *RenewalInfo
		err error
	)
	if signedTransaction != "" {
		if t, err = v.Transaction(signedTransaction); err != nil {
			return nil, nil, fmt.Errorf("transaction: %w", err)
		}
		if t.Environment != env {
			return nil, nil, fmt.Errorf("transaction: %w", ErrWrongEnvironment)
		}
	}
	if signedRenewal != "" {
		if r, err = v.RenewalInfo(signedRenewal); err != nil {
			return nil, nil, fmt.Errorf("renewal info: %w", err)
		}
		if r.Environment != env {
			return nil, nil, fmt.Errorf("renewal info: %w", ErrWrongEnvironment)
		}
	}
	if t != nil && r != nil && t.OriginalTransactionID != r.OriginalTransactionID {
		return nil, nil, invalid("the transaction and renewal info are about different subscriptions")
	}

	return t, r, nil
}

// appIdentity is how Apple says which app something is for.
type appIdentity struct {
	AppAppleID  int64       `json:"appAppleId"`
	BundleID    string      `json:"bundleId"`
	Environment Environment `json:"environment"`
}

func (v *Verifier) checkApp(id appIdentity, xcode bool) error {
	if id.BundleID != v.cfg.BundleID {
		return ErrWrongApp
	}
	if err := v.checkEnvironment(id.Environment, xcode); err != nil {
		return err
	}
	// Apple leaves the app ID out in the sandbox.
	if id.Environment == Production && id.AppAppleID != v.cfg.AppAppleID {
		return ErrWrongApp
	}

	return nil
}

// checkEnvironment also makes sure that Xcode's certificate, and nothing else,
// signs for the Xcode environment.
func (v *Verifier) checkEnvironment(env Environment, xcode bool) error {
	if !slices.Contains(v.cfg.Environments, env) || (env == Xcode) != xcode {
		return ErrWrongEnvironment
	}

	return nil
}

func (v *Verifier) checkProduct(id string) error {
	if !slices.Contains(v.cfg.ProductIDs, id) {
		return ErrWrongProduct
	}

	return nil
}

// decode checks the signature on a JWS in compact form and decodes its payload
// into dst. It reports whether Xcode signed it.
func (v *Verifier) decode(signed string, dst any) (xcode bool, err error) {
	if len(signed) > MaxSignedBytes {
		return false, invalid("too large")
	}
	parts := strings.Split(signed, ".")
	if len(parts) != 3 {
		return false, invalid("not a JWS in compact form")
	}
	var raw [3][]byte
	for i, part := range parts {
		if raw[i], err = base64.RawURLEncoding.Strict().DecodeString(part); err != nil {
			return false, invalid("not base64url")
		}
	}

	// Errors from encoding/json can quote the input, so they are left out.
	var header struct {
		Alg  string          `json:"alg"`
		X5c  []string        `json:"x5c"`
		Crit json.RawMessage `json:"crit"`
	}
	if json.Unmarshal(raw[0], &header) != nil {
		return false, invalid("the header can't be decoded")
	}
	if header.Alg != "ES256" {
		return false, invalid("the algorithm isn't ES256")
	}
	if header.Crit != nil {
		return false, invalid("the header has critical extensions")
	}

	if len(header.X5c) != 3 && len(header.X5c) != 1 {
		return false, invalid("wrong number of certificates")
	}
	certs := make([]*x509.Certificate, len(header.X5c))
	for i, s := range header.X5c {
		der, err := base64.StdEncoding.Strict().DecodeString(s)
		if err != nil {
			return false, invalid("a certificate isn't base64")
		}
		if certs[i], err = x509.ParseCertificate(der); err != nil {
			return false, invalid("a certificate can't be parsed")
		}
	}

	if !verifyES256(certs[0].PublicKey, parts[0]+"."+parts[1], raw[2]) {
		return false, invalid("the signature doesn't match")
	}

	// The certificates must have been valid when the data was signed. Checking
	// against today instead would refuse good purchases whenever Apple replaces
	// its signing certificate, which it does about every two years.
	var date struct {
		SignedDate Time `json:"signedDate"`
	}
	if json.Unmarshal(raw[1], &date) != nil || json.Unmarshal(raw[1], dst) != nil {
		return false, invalid("the payload can't be decoded")
	}
	signedDate := date.SignedDate.Time
	if signedDate.IsZero() {
		return false, invalid("no signed date")
	}
	if signedDate.After(v.cfg.Now().Add(maxClockSkew)) {
		return false, invalid("signed in the future")
	}

	if len(certs) == 1 {
		return true, v.checkXcodeCertificate(certs[0], signedDate)
	}

	return false, v.checkChain(certs, signedDate)
}

// checkChain checks that certs are a signing certificate, an intermediate and a
// trusted root, all valid at the given time.
func (v *Verifier) checkChain(certs []*x509.Certificate, at time.Time) error {
	leaf, intermediate, root := certs[0], certs[1], certs[2]
	if !slices.ContainsFunc(v.roots, root.Equal) {
		return invalid("the root certificate isn't trusted")
	}
	if !hasExtension(leaf, oidReceiptSigning) || !hasExtension(intermediate, oidIntermediate) {
		return invalid("a certificate isn't meant for App Store receipts")
	}

	opts := x509.VerifyOptions{
		Roots:         x509.NewCertPool(),
		Intermediates: x509.NewCertPool(),
		CurrentTime:   at,
		KeyUsages:     []x509.ExtKeyUsage{x509.ExtKeyUsageAny},
	}
	opts.Roots.AddCert(root)
	opts.Intermediates.AddCert(intermediate)
	chains, err := leaf.Verify(opts)
	if err != nil {
		return fmt.Errorf("%w: %w", ErrInvalidSignedData, err)
	}
	// The root must not have signed the leaf directly, which would leave the
	// intermediate unchecked.
	for _, chain := range chains {
		if len(chain) == 3 && chain[1].Equal(intermediate) {
			return nil
		}
	}

	return invalid("the certificates don't form a chain")
}

// checkXcodeCertificate checks a lone certificate, which is how Xcode signs.
// The App Store always sends three.
func (v *Verifier) checkXcodeCertificate(cert *x509.Certificate, at time.Time) error {
	if !slices.ContainsFunc(v.cfg.TestCertificates, cert.Equal) {
		return invalid("wrong number of certificates")
	}
	if at.Before(cert.NotBefore) || at.After(cert.NotAfter) {
		return invalid("Xcode's certificate wasn't valid when it signed")
	}

	return nil
}

func hasExtension(cert *x509.Certificate, oid asn1.ObjectIdentifier) bool {
	for _, ext := range cert.Extensions {
		if ext.Id.Equal(oid) {
			return true
		}
	}

	return false
}

// verifyES256 checks a JWS signature, which is R and S as 32 bytes each.
func verifyES256(key any, signingInput string, sig []byte) bool {
	pub, ok := key.(*ecdsa.PublicKey)
	if !ok || pub.Curve != elliptic.P256() || len(sig) != 64 {
		return false
	}
	hash := sha256.Sum256([]byte(signingInput))

	return ecdsa.Verify(pub, hash[:], new(big.Int).SetBytes(sig[:32]), new(big.Int).SetBytes(sig[32:]))
}

func invalid(reason string) error {
	return fmt.Errorf("%w: %s", ErrInvalidSignedData, reason)
}
