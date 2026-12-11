# Draft: cloudflared 2026.12.0 cannot connect to ML-DSA Kestrel origins — "remote error: tls: handshake failure"

> Submission status: this file is an issue draft. No upstream issue has been submitted. The reproduction and evidence links below are pinned to reviewed commit `7232fb8ae6d59400f58feccd190a54e64b637136`.

## Summary

**Symptoms:** cloudflared 2026.12.0 returns HTTP 502 when connecting to an ML-DSA-only ASP.NET Core Kestrel origin on Linux. The connector logs `remote error: tls: handshake failure`; Kestrel/OpenSSL logs `error:0A000076:SSL routines::no suitable signature algorithm`.

**Cause identified in the reproduction:** the Go 1.27.4-based binary advertises ML-DSA in `signature_algorithms` but omits it from `signature_algorithms_cert`. The tested OpenSSL origin rejects its ML-DSA-signed chain under those advertised constraints.

**Resolution demonstrated:** rebuilding the same cloudflared source with a pinned Go development commit and running it with `GODEBUG=tlssigalgscert=0` produces a verified direct connection and HTTP 200. The same rebuilt binary fails again with `tlssigalgscert=1`.

## Public reproduction and evidence

Repository: [cloudflared-dotnet-mldsa-gotls-issue](https://github.com/bpostaci/cloudflared-dotnet-mldsa-gotls-issue)

Reproduction and evidence:

- [Symptoms, cause and resolution](https://github.com/bpostaci/cloudflared-dotnet-mldsa-gotls-issue/blob/7232fb8ae6d59400f58feccd190a54e64b637136/README.md)
- [Independent Kestrel fixture](https://github.com/bpostaci/cloudflared-dotnet-mldsa-gotls-issue/blob/7232fb8ae6d59400f58feccd190a54e64b637136/repro/kestrel/Program.cs)
- [Actual cloudflared comparison script](https://github.com/bpostaci/cloudflared-dotnet-mldsa-gotls-issue/blob/7232fb8ae6d59400f58feccd190a54e64b637136/repro/scripts/run-tunnel.sh)
- [Test results and limitations](https://github.com/bpostaci/cloudflared-dotnet-mldsa-gotls-issue/blob/7232fb8ae6d59400f58feccd190a54e64b637136/docs/test-results.md)
- [Sanitized handshake summary](https://github.com/bpostaci/cloudflared-dotnet-mldsa-gotls-issue/blob/7232fb8ae6d59400f58feccd190a54e64b637136/evidence/handshake-summary.json)
- [Independent fixture validation](https://github.com/bpostaci/cloudflared-dotnet-mldsa-gotls-issue/blob/7232fb8ae6d59400f58feccd190a54e64b637136/evidence/fixture-validation.json)

The repository contains an independent synthetic Kestrel origin, repeatable scripts and sanitized evidence. It contains no production certificate bundles, private keys, endpoint addresses or account credentials.

## Versions and scope

- Official cloudflared: `2026.12.0`, Linux amd64, embedded `go1.27.4`.
- cloudflared source used for the rebuild: `735442ba3f83806cb7e9c350d94b1b3904de1638`.
- Go development source: `24e8bc0b481ecbe03dd253834fb1621796b4ce0c`.
- Origin: Kestrel / ASP.NET Core 10.0.16, Linux, OpenSSL 3.5.5.
- Certificate: ML-DSA-65 leaf signed by an ML-DSA-65 intermediate and root; TLS 1.3 only.
- Certificate and hostname verification enabled; no alternative classical server certificate; no TLS resumption.

The affected boundary is **cloudflared → .NET/OpenSSL inbound HTTPS**. It is also relevant to YARP applications hosted on Kestrel with that TLS configuration, because the handshake fails before YARP processes the HTTP request. The minimal reproduction isolates Kestrel and does not claim a separate YARP integration test or a YARP routing bug.

## Reproduction

On Linux x86-64 with Docker and the prerequisites listed in the repository:

```bash
bash repro/scripts/build-cloudflared.sh
bash repro/scripts/run-local.sh
bash repro/scripts/run-tunnel.sh --allow-public-test
```

The last command creates short-lived Quick Tunnels to the synthetic responder only. It compares the official artifact and the two modes of the rebuilt artifact, and stops its own processes and containers afterward.

## Expected behavior

An ML-DSA-capable TLS client with the correct origin CA and SNI should be able to connect to this supported ML-DSA origin configuration. If the official distribution deliberately does not support that configuration, please document the limitation and the intended path to support it.

## Actual behavior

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

## Controlled results

| Client / setting | Result |
|---|---|
| Official 2026.12.0 / Go 1.27.4 | 502; TLS handshake failure |
| Same source, rebuilt with the pinned Go development commit; `tlssigalgscert=0` | 200; correct synthetic response |
| Same rebuilt binary; `tlssigalgscert=1` | 502; original handshake failure returns |
| OpenSSL restricted to `mldsa65`, CA and hostname verification enabled | Successful TLS 1.3 handshake |
| RSA-only handshake signatures against the same origin | Handshake rejected |
| Fixed diagnostic client with an unrelated CA | Verification rejected |

For the fixed cloudflared connection, the ClientHello contains the ML-DSA signature schemes and no extension 50. In legacy mode, extension 50 is present without those schemes. The packet summary does not claim to decrypt TLS 1.3 CertificateVerify.

## Upstream fix versus the official cloudflared release

[Go #82536](https://github.com/golang/go/issues/82536) documents the Go 1.27 workaround. The pinned [Go development implementation](https://github.com/golang/go/blob/24e8bc0b481ecbe03dd253834fb1621796b4ce0c/src/crypto/tls/common.go#L1944-L1966) instead omits the separate certificate extension under the new behavior.

The presence of that upstream fix does not mean it is in the official cloudflared binary. The tested release still embeds Go 1.27.4. Updating OpenSSL or Go on the connector host does not replace its embedded Go TLS implementation.

There is also a compatibility-default detail: the unchanged cloudflared module targets `go 1.27.4`, and the new Go setting is declared with `Changed: 28, Old: "1"`. The rebuilt artifact therefore still lists `tlssigalgscert=1` in `DefaultGODEBUG`. Explicitly setting `GODEBUG=tlssigalgscert=0` is necessary in this test. That setting is not implemented by the affected official Go 1.27.4 binary.

Could the maintainers confirm the intended support for ML-DSA origin certificate chains and track incorporating the upstream correction into the official build, including the module-version compatibility default and an origin-handshake regression test?

Caddy was used only as an additional diagnostic comparison with a different Go version. It is not required for the successful direct connection and is not the requested resolution. ML-KEM group-negotiation tests in #1810/#1811 address a different part of TLS.
