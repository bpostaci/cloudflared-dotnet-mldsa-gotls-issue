# cloudflared 2026.12.0 fails TLS handshakes with ML-DSA-only Kestrel origins

> Draft for review; no upstream issue has been submitted. The evidence links below are pinned to a reviewed reproduction commit.

The official cloudflared 2026.12.0 Linux amd64 binary (Go 1.27.4) returns HTTP 502 when connecting to an ML-DSA-only Kestrel origin. Kestrel logs `no suitable signature algorithm`.

Rebuilding the same cloudflared source with the pinned Go development commit gives a verified **HTTP 200 with `GODEBUG=tlssigalgscert=0`**. **The same rebuilt binary returns HTTP 502 with `GODEBUG=tlssigalgscert=1`.** The origin, CA and server name are unchanged across these two runs; certificate and hostname verification remain enabled. The official binary is a separate baseline.

- [Reproduction and build instructions](https://github.com/bpostaci/cloudflared-dotnet-mldsa-gotls-issue/blob/28e177f1b949301472f3aa80e413dbb8240a79cb/README.md)
- [Test results, controls and limitations](https://github.com/bpostaci/cloudflared-dotnet-mldsa-gotls-issue/blob/28e177f1b949301472f3aa80e413dbb8240a79cb/docs/test-results.md)
- [Sanitized handshake summary](https://github.com/bpostaci/cloudflared-dotnet-mldsa-gotls-issue/blob/28e177f1b949301472f3aa80e413dbb8240a79cb/evidence/handshake-summary.json)

## Tested environment (11 December 2026)

- cloudflared source used for the rebuild: `735442ba3f83806cb7e9c350d94b1b3904de1638`.
- Go development source: `24e8bc0b481ecbe03dd253834fb1621796b4ce0c`.
- Origin: Kestrel / ASP.NET Core 10.0.16, Linux, OpenSSL 3.5.5.
- Certificate: ML-DSA-65 leaf signed by an ML-DSA-65 intermediate and root; TLS 1.3 only.
- No alternative classical server certificate; TLS session resumption disabled.

## Reproduction

On Linux x86-64 with Docker and the prerequisites listed in the repository:

```bash
bash repro/scripts/build-cloudflared.sh
bash repro/scripts/run-local.sh
bash repro/scripts/run-tunnel.sh --allow-public-test
```

The last command compares the official artifact and the two modes of the rebuilt artifact through short-lived Quick Tunnels to a synthetic responder. It stops its own processes and containers afterward. The fixture uses freshly generated certificates and no account credentials.

## Observed errors

cloudflared:

```text
Unable to reach the origin service. The service may be down or it may not be responding to traffic from cloudflared: remote error: tls: handshake failure
```

Kestrel's correlated diagnostic output:

```text
Failed to authenticate HTTPS connection.
System.Security.Authentication.AuthenticationException: Authentication failed, see inner exception.
Interop+OpenSsl+SslException: SSL Handshake failed with OpenSSL error - SSL_ERROR_SSL.
Interop+Crypto+OpenSslCryptographicException: error:0A000076:SSL routines::no suitable signature algorithm
```

## Cause and upstream Go change

The affected ClientHello advertises ML-DSA in `signature_algorithms` but omits it from `signature_algorithms_cert` (extension 50). The tested OpenSSL origin rejects its ML-DSA-signed chain under those constraints. [Go #82536](https://github.com/golang/go/issues/82536) documents the compatibility workaround behind this restriction. The pinned [Go development implementation](https://github.com/golang/go/blob/24e8bc0b481ecbe03dd253834fb1621796b4ce0c/src/crypto/tls/common.go#L1944-L1966) omits extension 50 under the new behavior, allowing `signature_algorithms` to apply to certificate signatures too.

The captures show extension 50 absent in fixed mode and present without ML-DSA in legacy mode. TLS 1.3 CertificateVerify is encrypted; the captures were not decrypted, so its signature was not read directly from packet data. The authentication conclusion also relies on the ML-DSA-only certificate context, disabled resumption, verified connection and independent OpenSSL control.

The official release still embeds Go 1.27.4; updating Go or OpenSSL on the connector host does not replace its embedded Go TLS implementation. The rebuild has an additional compatibility default: the unchanged module targets `go 1.27.4`, while the new setting is declared with `Changed: 28, Old: "1"`. It therefore retains `tlssigalgscert=1` in `DefaultGODEBUG` and needs an explicit `GODEBUG=tlssigalgscert=0`. The affected official binary does not implement that setting. The development build is evidence for a resolution, not an official supported release.

## Scope

This concerns **cloudflared → Kestrel's OpenSSL-backed inbound TLS listener**. It is relevant to YARP hosted on Kestrel at that boundary, before HTTP routing; no separate YARP integration test or outbound TLS behavior is claimed. Caddy was an optional diagnostic control and is absent from the successful direct connection. ML-KEM group-negotiation tests in #1810/#1811 concern key exchange, not this ML-DSA certificate issue. No ML-DSA authentication claim is made for the other Cloudflare TLS hops.

## Maintainer question

Is an ML-DSA-only HTTPS origin intended to be supported? If so, can cloudflared track adopting the upstream Go change and add a regression test that exercises the origin TLS handshake?
