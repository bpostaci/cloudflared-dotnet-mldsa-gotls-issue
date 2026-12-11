// A small verified HTTPS client, built with the same Go toolchain as cloudflared.
package main

import (
	"crypto/tls"
	"crypto/x509"
	"encoding/json"
	"flag"
	"fmt"
	"io"
	"net/http"
	"os"
	"runtime"
	"time"
)

func main() {
	url := flag.String("url", "https://127.0.0.1:28443/", "Synthetic origin URL")
	ca := flag.String("ca", "", "Public root certificate file")
	flag.Parse()
	result := map[string]any{"go_version": runtime.Version()}
	fail := func(err error) {
		result["error"] = err.Error()
		if writeErr := json.NewEncoder(os.Stdout).Encode(result); writeErr != nil {
			fmt.Fprintln(os.Stderr, writeErr)
		}
		os.Exit(1)
	}
	pem, err := os.ReadFile(*ca)
	if err != nil {
		fail(err)
	}
	roots := x509.NewCertPool()
	if !roots.AppendCertsFromPEM(pem) {
		fail(fmt.Errorf("no parseable CA certificate"))
	}
	transport := &http.Transport{
		DisableKeepAlives: true,
		TLSClientConfig: &tls.Config{
			RootCAs: roots, ServerName: "origin.example.test",
			MinVersion: tls.VersionTLS13, MaxVersion: tls.VersionTLS13,
		},
	}
	defer transport.CloseIdleConnections()
	client := &http.Client{
		Transport: transport, Timeout: 10 * time.Second,
		CheckRedirect: func(_ *http.Request, _ []*http.Request) error { return http.ErrUseLastResponse },
	}
	response, err := client.Get(*url)
	if err != nil {
		fail(err)
	}
	defer response.Body.Close()
	body, err := io.ReadAll(io.LimitReader(response.Body, 1024))
	if err != nil {
		fail(err)
	}
	if response.TLS == nil || len(response.TLS.VerifiedChains) == 0 {
		fail(fmt.Errorf("no verified TLS chain"))
	}
	state := response.TLS
	result["status"] = response.StatusCode
	result["tls_version"] = tls.VersionName(state.Version)
	result["key_exchange_group"] = state.CurveID.String()
	result["verified_chains"] = len(state.VerifiedChains)
	result["leaf_public_key"] = state.PeerCertificates[0].PublicKeyAlgorithm.String()
	result["leaf_certificate_signature"] = state.PeerCertificates[0].SignatureAlgorithm.String()
	// The certificate signature is not the TLS CertificateVerify signature.
	if response.StatusCode != http.StatusOK || string(body) != "mldsa-origin-repro-ok\n" {
		fail(fmt.Errorf("unexpected fixture response"))
	}
	if result["leaf_public_key"] != "ML-DSA" {
		fail(fmt.Errorf("expected an ML-DSA public key"))
	}
	result["result"] = "PASS"
	if err := json.NewEncoder(os.Stdout).Encode(result); err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
}
