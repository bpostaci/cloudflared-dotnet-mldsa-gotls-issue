# cloudflared 2026.12.0 fails TLS handshakes with ML-DSA-only Kestrel origins

> Submitted on 11 December 2026 as [cloudflare/cloudflared #1827](https://github.com/cloudflare/cloudflared/issues/1827). The body below records the submitted report; evidence links are pinned to the reviewed reproduction commit.
>
> **17 December 2026 update.** We [reported two successful responses with 2026.12.2](https://github.com/cloudflare/cloudflared/issues/1827#issuecomment-7816523067). A [second Quick Tunnel run](test-results.md#quick-tunnel-retest-on-17-december-2026) reproduced both HTTP 200 responses with verification enabled and `GODEBUG` unset.

The official cloudflared 2026.12.0 Linux amd64 binary (Go 1.27.4) returns HTTP 502 when connecting to an ML-DSA-only Kestrel origin on Linux.

Rebuilding the same cloudflared source with the pinned Go development commit gives **HTTP 200 with `GODEBUG=tlssigalgscert=0`**. **The same rebuilt binary returns HTTP 502 with `GODEBUG=tlssigalgscert=1`.** The origin, CA and server name are unchanged; certificate and hostname verification remain enabled. The official binary is a separate baseline.

The diagnostic errors are:

```text
cloudflared: remote error: tls: handshake failure
Kestrel/OpenSSL: error:0A000076:SSL routines::no suitable signature algorithm
```

The repository contains the minimal Kestrel fixture, commands, exact versions, full error messages and test controls:

- [Reproduction and build instructions](https://github.com/bpostaci/cloudflared-dotnet-mldsa-gotls-issue/blob/c723da7f949bc9f3c66ce8dc8e4b73b5b9f8b512/README.md)
- [Results and limitations](https://github.com/bpostaci/cloudflared-dotnet-mldsa-gotls-issue/blob/c723da7f949bc9f3c66ce8dc8e4b73b5b9f8b512/docs/test-results.md)
- [Sanitized handshake summary](https://github.com/bpostaci/cloudflared-dotnet-mldsa-gotls-issue/blob/c723da7f949bc9f3c66ce8dc8e4b73b5b9f8b512/evidence/handshake-summary.json)

## Upstream cause

[Go #82536](https://github.com/golang/go/issues/82536) tracks the Go 1.27.4 workaround discussed in [#81199](https://github.com/golang/go/issues/81199): ML-DSA remains in `signature_algorithms` but is omitted from `signature_algorithms_cert`. [Go commit a28ebaf / CL 864567](https://github.com/golang/go/commit/a28ebaf5c59c5b52f03ae5ce31a1058be0cdf10e) fixes this advertisement by removing the separate extension. Our pinned Go development build includes that change.

Because cloudflared's unchanged module targets Go 1.27.4, the rebuilt binary retains the old compatibility default and needs explicit `GODEBUG=tlssigalgscert=0`. The affected official binary does not implement that setting. The rebuild is a development test artifact.

## Scope and request

This concerns Kestrel's OpenSSL-backed inbound TLS, including that boundary for Kestrel-hosted YARP; no separate YARP integration test is claimed. CertificateVerify was not decrypted from captures; the authentication conclusion also relies on the verified connection and ML-DSA-only origin controls documented in the repository.

Please incorporate the upstream Go TLS correction and publish an official cloudflared build that resolves this ML-DSA origin handshake failure. Address the module compatibility default so the fix is active without a `GODEBUG` override, and add an origin TLS handshake regression test with certificate and hostname verification enabled.
