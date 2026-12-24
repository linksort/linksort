package appstore

import (
	"crypto/sha256"
	"crypto/x509"
	"encoding/hex"
	"errors"
	"os"
	"testing"
	"time"
)

func readCert(t *testing.T, name string) *x509.Certificate {
	t.Helper()
	der, err := os.ReadFile("testdata/" + name)
	if err != nil {
		t.Fatal(err)
	}
	cert, err := x509.ParseCertificate(der)
	if err != nil {
		t.Fatal(err)
	}

	return cert
}

func TestAppleRootFingerprint(t *testing.T) {
	const want = "63343abfb89a6a03ebb57e9b3f5fa7be7c4f5c756f3017b3a8c488c3653e9179"
	if got := sha256.Sum256(appleRootDER); hex.EncodeToString(got[:]) != want {
		t.Errorf("fingerprint = %x, want %s", got, want)
	}
}

// Apple's own certificates must pass the checks, which the fake ones can't show.
func TestCheckChainAcceptsApplesCertificates(t *testing.T) {
	v, err := NewVerifier(VerifierConfig{
		BundleID: "a", ProductIDs: []string{"b"}, Environments: []Environment{Sandbox},
	})
	if err != nil {
		t.Fatal(err)
	}
	leaf := readCert(t, "apple-signing.cer")
	certs := []*x509.Certificate{leaf, readCert(t, "apple-intermediate-g6.cer"), v.roots[0]}

	if err := v.checkChain(certs, leaf.NotBefore.Add(time.Hour)); err != nil {
		t.Errorf("while valid: %v", err)
	}
	for name, at := range map[string]time.Time{
		"too early": leaf.NotBefore.Add(-time.Hour),
		"too late":  leaf.NotAfter.Add(time.Hour),
	} {
		if err := v.checkChain(certs, at); !errors.Is(err, ErrInvalidSignedData) {
			t.Errorf("%s: err = %v, want ErrInvalidSignedData", name, err)
		}
	}
}
