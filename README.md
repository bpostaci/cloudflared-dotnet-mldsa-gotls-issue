# Cloudflared to Kestrel: ML-DSA TLS handshake failure

A reproducible investigation of `remote error: tls: handshake failure` when **cloudflared connects to a .NET/OpenSSL HTTPS origin using ML-DSA certificates**. The server-side error is `no suitable signature algorithm`.

The minimal origin is **ASP.NET Core Kestrel on Linux**. The same incoming TLS boundary is relevant to **YARP applications hosted on Kestrel**; the handshake fails before YARP can route an HTTP request. This is an interoperability report with a working diagnostic resolution, not a claim that every .NET, OpenSSL, or YARP deployment is affected.

Investigated on **11 December 2026**. All version claims below refer to the pinned artifacts tested on that date.

## Symptoms

A request through the tunnel receives **HTTP 502**. The local cloudflared connector reports:

```text
Unable to reach the origin service. The service may be down or it may not be responding to traffic from cloudflared: remote error: tls: handshake failure
```

With Kestrel handshake diagnostics enabled, the corresponding origin log contains:

```text
Failed to authenticate HTTPS connection.
System.Security.Authentication.AuthenticationException: Authentication failed, see inner exception.
Interop+OpenSsl+SslException: SSL Handshake failed with OpenSSL error - SSL_ERROR_SSL.
Interop+Crypto+OpenSslCryptographicException: error:0A000076:SSL routines::no suitable signature algorithm
```

These messages are searchable symptoms, not a unique diagnosis. Check the certificate algorithms, the Go version embedded in cloudflared, and the ClientHello before attributing an unrelated TLS failure to this issue. See [how to collect and distinguish the errors](docs/troubleshooting.md).

## Resolution demonstrated here

Rebuilding the **same cloudflared 2026.12.0 source** with the pinned Go development commit gives a verified **HTTP 200** with `GODEBUG=tlssigalgscert=0`. **The same rebuilt binary returns HTTP 502 with `GODEBUG=tlssigalgscert=1`.** The origin, CA and server name are unchanged across these two runs; certificate and hostname verification remain enabled. The official release is a separate baseline:

| Client | Origin connection result |
|---|---|
| Official cloudflared 2026.12.0 / Go 1.27.4 | TLS handshake failure; tunnel returns 502 |
| Rebuilt cloudflared / pinned Go development commit / `tlssigalgscert=0` | Verified ML-DSA origin connection; tunnel returns 200 |
| The same rebuilt binary / `tlssigalgscert=1` | TLS handshake failure returns; tunnel returns 502 |
| OpenSSL restricted to `mldsa65` | Verified TLS 1.3 handshake succeeds |
| OpenSSL offering only RSA handshake signatures | Handshake fails against the ML-DSA-only origin |

To repeat the cloudflared comparison, complete the [build steps below](#reproduce-with-the-independent-kestrel-fixture), then run:

```bash
bash repro/scripts/run-tunnel.sh --allow-public-test
```

This command checks the three cloudflared results above using temporary public Quick Tunnels. Each connector connects directly to the synthetic Kestrel origin.

See [results and limitations](docs/test-results.md) and the [sanitized handshake summary](evidence/handshake-summary.json). This does not claim ML-DSA authentication on the browser-to-edge or connector-to-edge connections.

## Cause

The tested **cloudflared 2026.12.0** binary embeds **Go 1.27.4**. Its ClientHello advertises ML-DSA in `signature_algorithms`, but omits it from the separate `signature_algorithms_cert` extension. The tested OpenSSL-backed Kestrel origin cannot select its ML-DSA-signed certificate chain under those advertised constraints and rejects the handshake.

Go introduced that certificate-list restriction as a compatibility workaround for certain middleboxes. Parsing an ML-DSA certificate and implementing ML-DSA verification do not, by themselves, mean that the TLS client advertises acceptance of that certificate. The upstream context is [Go issue #82536](https://github.com/golang/go/issues/82536).

The new Go behavior omits `signature_algorithms_cert`; the ML-DSA-capable `signature_algorithms` list then also applies to certificate signatures.

**Important compatibility detail:** cloudflared's unchanged `go.mod` targets Go 1.27.4. Go's compatibility defaults therefore retain `tlssigalgscert=1` even when this source is compiled with the newer toolchain. The explicit `=0` setting is required for this test build. The official Go 1.27.4-based binary does not implement this setting; adding it to that binary does not provide the fix.

This is a **development-toolchain test build**, not an official cloudflared release or a production deployment recommendation. As of the investigation date, the [latest official release was 2026.12.0](https://github.com/cloudflare/cloudflared/releases/tag/2026.12.0), with [`go 1.27.4` in its module](https://github.com/cloudflare/cloudflared/blob/2026.12.0/go.mod). A fix on Go's development branch still needs to be incorporated and tested in a cloudflared release. We do not know the maintainers' release schedule.

## Reproduce with the independent Kestrel fixture

Requirements: **Linux x86-64**, Docker access, Bash, `curl`, `tar`, `sha256sum`, `timeout`, and `getent`. Node.js is only needed for the optional publication check. The build downloads pinned public sources, a Go bootstrap toolchain, Go modules, and public container images. It can take several minutes.

```bash
# 1. Build the upstream Go snapshot, cloudflared and the diagnostic client.
bash repro/scripts/build-cloudflared.sh

# 2. Test the Kestrel TLS boundary locally, including negative controls.
bash repro/scripts/run-local.sh

# 3. Optional: test actual cloudflared through temporary public Quick Tunnels.
bash repro/scripts/run-tunnel.sh --allow-public-test
```

Step 3 briefly exposes **only the synthetic test response**. It requires Internet access but no account token. Each tunnel and each test container is stopped by the script. The origin itself is published only on host loopback. The script tests the official binary, the fixed mode, and the legacy mode separately.

The fixture generates a new ML-DSA-65 root, intermediate and leaf in memory for each run. It serves one TLS 1.3 listener, has no alternative RSA/ECDSA server certificate, and disables session resumption. Only public certificates are written to the local run directory. There are no application credentials, private certificate bundles, production dependencies, or YARP package dependencies in the fixture.

Generated artifacts and raw logs live under `.work/`, which is ignored by Git. Set `REPRO_WORK_DIR` to an absolute directory to place them elsewhere. Do not commit this directory. The scripts remove their own processes and containers, but retain local run outputs for inspection; they do not delete existing services or data.

## Scope: Kestrel and YARP

YARP uses the configured ASP.NET Core server for incoming HTTPS. For a YARP app hosted on Kestrel on Linux, this investigation concerns **cloudflared → Kestrel's OpenSSL-backed TLS listener**, before YARP request processing. It does not test YARP's outgoing `HttpClient` connections, IIS, or Http.Sys. The independent fixture intentionally isolates Kestrel and does not claim a separate YARP integration test. See [Microsoft's YARP HTTPS/TLS documentation](https://learn.microsoft.com/en-us/aspnet/core/fundamentals/servers/yarp/https-tls?view=aspnetcore-10.0).

## Supporting material

- [Investigation, protocol details and upstream references](docs/investigation.md)
- [Symptoms, log collection and diagnosis](docs/troubleshooting.md)
- [Observed results and what they do not prove](docs/test-results.md)
- [Optional Caddy comparison used during diagnosis](docs/caddy-control.md)
- [Upstream cloudflared issue #1827](https://github.com/cloudflare/cloudflared/issues/1827) and [submitted report](docs/upstream-issue-draft.md)
- [Build provenance](evidence/build-manifest.json) and [publication/privacy notes](SECURITY.md)

Caddy is an optional experimental control here, not the main deployment or the proposed permanent resolution.
