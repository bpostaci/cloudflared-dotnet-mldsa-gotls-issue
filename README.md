# ML-DSA TLS handshake failure between cloudflared and ASP.NET Core Kestrel

**Resolved in [cloudflared 2026.12.2](https://github.com/cloudflare/cloudflared/releases/tag/2026.12.2) for the tested Linux amd64 setup.** The official release restored verified HTTPS to an **ML-DSA-65-only ASP.NET Core Kestrel** origin. We tested the release first without `--pq`, then measured both TLS connections in [two separate runs with `--pq`](docs/pq-quick-tunnel.md).

| Official Linux amd64 binary | Kestrel on .NET 10 and OpenSSL 3.5.5 | Public response |
|---|---|---|
| 2026.12.0 · Go 1.27.4 | TLS handshake failed with `no suitable signature algorithm` | **502** |
| 2026.12.2 · Go 1.27.5 with Cloudflare's TLS patch | Certificate chain and hostname verified | **200 on 4/4 GETs** |
| 2026.12.2 · `--pq` | Default and hybrid-only Kestrel group policies | **200 on 4/4 additional GETs** |

## Resolution

Upgrade the connector to the tested official build and keep origin CA and hostname verification enabled. We used the release binary directly with `GODEBUG` unset. Kestrel had no RSA or ECDSA fallback certificate. The same inbound TLS boundary applies to YARP hosted on Kestrel.

[End-to-end results](docs/test-results.md#quick-tunnel-retest-on-17-december-2026) · [Cloudflare fix](https://github.com/cloudflare/cloudflared/commit/70f6284b83f502feb6e735c5998de3ddef5ff1d6) · [Retest reported in #1827](https://github.com/cloudflare/cloudflared/issues/1827#issuecomment-7816523067)

## Prevent classical key exchange fallback on Kestrel

**`--pq` enforces hybrid key exchange between cloudflared and Cloudflare's edge. Kestrel needs its own group policy.** In our tests, cloudflared still offered classical groups to the origin. All six data handshakes selected `X25519MLKEM768`, but the default Kestrel listener also accepted an independent client offering only `X25519` with ML-DSA-65 authentication.

| TLS connection with `--pq` | Server authentication | Negotiated key exchange |
|---|---|---|
| cloudflared → Cloudflare edge | ML-DSA-44 | X25519MLKEM768 (2/2) |
| cloudflared → .NET Kestrel | ML-DSA-65 | X25519MLKEM768 (4/4) |

To reject classical-only key exchange, we mounted the following [`pqonly.cnf`](repro/kestrel/pqonly.cnf) read-only at `/etc/pqonly.cnf` in the Kestrel container and set **`OPENSSL_CONF=/etc/pqonly.cnf` before starting .NET**.

```ini
openssl_conf = init

[init]
ssl_conf = defaults

[defaults]
system_default = pq_only

[pq_only]
MinProtocol = TLSv1.3
Groups = X25519MLKEM768
```

**Keep the group list to that single value.** Adding `X25519` or `P-256` as alternatives permits classical key exchange. The ML-DSA-only certificate chain separately controls server authentication. This process-wide configuration can also affect outbound TLS from the same .NET process.

On Linux x86-64 with Docker, run the positive and negative controls locally without opening a tunnel.

```bash
bash repro/scripts/check-kestrel-groups.sh
```

See the [Docker settings, Quick Tunnel commands and measurement limits](docs/pq-quick-tunnel.md) and the [sanitized measurements](evidence/pq-2026.12.2.json). Startup still involved public WebPKI. Visitor-to-edge TLS was outside this test.

## Symptoms

With 2026.12.0 the request returned **HTTP 502**. The local connector logged the following error.

```text
Unable to reach the origin service. The service may be down or it may not be responding to traffic from cloudflared: remote error: tls: handshake failure
```

The Kestrel handshake diagnostics identified the signature selection failure.

```text
Failed to authenticate HTTPS connection.
System.Security.Authentication.AuthenticationException: Authentication failed, see inner exception.
Interop+OpenSsl+SslException: SSL Handshake failed with OpenSSL error - SSL_ERROR_SSL.
Interop+Crypto+OpenSslCryptographicException: error:0A000076:SSL routines::no suitable signature algorithm
```

Other TLS problems can produce similar errors. Check the certificate algorithms, the cloudflared build and the ClientHello. See [how to collect and distinguish the errors](docs/troubleshooting.md).

## Cause

The tested **cloudflared 2026.12.0** binary embeds **Go 1.27.4**. Its ClientHello advertises ML-DSA in `signature_algorithms`, but omits it from the separate `signature_algorithms_cert` extension. The tested OpenSSL-backed Kestrel origin cannot select its ML-DSA-signed certificate chain under those advertised constraints and rejects the handshake.

Go introduced that certificate-list restriction as a compatibility workaround for certain middleboxes. Parsing an ML-DSA certificate and implementing ML-DSA verification do not, by themselves, mean that the TLS client advertises acceptance of that certificate. The upstream context is [Go issue #82536](https://github.com/golang/go/issues/82536).

Cloudflare [backported the upstream Go change](https://github.com/cloudflare/cloudflared/commit/70f6284b83f502feb6e735c5998de3ddef5ff1d6) into the toolchain used for 2026.12.2. The client omits `signature_algorithms_cert`, so the ML-DSA-capable `signature_algorithms` list also applies to certificate signatures. The embedded Go version alone cannot identify this patch.

## Verify the official release

On Linux x86-64 with Docker, Bash, `curl`, `sha256sum`, `timeout`, `getent` and `cmp`, run the following command from the repository root. It downloads and verifies the pinned release, starts a disposable Kestrel origin and **temporarily exposes its synthetic response through a public Quick Tunnel**. It requires Internet access. No Cloudflare account token or Go build is needed.

```bash
bash repro/scripts/run-tunnel.sh --allow-public-test --release-only
```

Each run expects two **HTTP 200** responses with `mldsa-origin-repro-ok` followed by a newline. Check the [sanitized evidence](evidence/release-2026.12.2.json) for the response checks and connector counters. The temporary hostname can take several minutes to resolve. See [troubleshooting](docs/troubleshooting.md) if a request fails before reaching the connector.

## Reproduce the original investigation

On 11 December we rebuilt the 2026.12.0 source with a pinned Go development snapshot. **The same rebuilt binary returned 200 with `GODEBUG=tlssigalgscert=0` and 502 with `GODEBUG=tlssigalgscert=1`.** The CA, server name and origin stayed fixed. The official 2026.12.0 binary does not recognize that setting. See the [original comparison](docs/test-results.md#original-investigation-on-11-december-2026) and [handshake summary](evidence/handshake-summary.json).

The historical comparison also requires `tar`. It downloads pinned sources, a Go bootstrap toolchain and Go modules. The build can take several minutes.

```bash
# 1. Build the upstream Go snapshot, cloudflared and the diagnostic client.
bash repro/scripts/build-cloudflared.sh

# 2. Test the Kestrel TLS boundary locally, including negative controls.
bash repro/scripts/run-local.sh

# 3. Optional: test actual cloudflared through temporary public Quick Tunnels.
bash repro/scripts/run-tunnel.sh --allow-public-test
```

Step 3 opens temporary public tunnels for the 2026.12.0 official binary and both modes of the rebuild. Both tunnel commands bind the origin to host loopback and stop their own tunnels and test containers on exit.

The fixture generates a new ML-DSA-65 root, intermediate and leaf in memory for each run. It serves one TLS 1.3 listener, has no alternative RSA/ECDSA server certificate, and disables session resumption. Only public certificates are written to the local run directory. There are no application credentials, private certificate bundles, production dependencies, or YARP package dependencies in the fixture.

Generated artifacts and raw logs live under `.work/`, which is ignored by Git. Set `REPRO_WORK_DIR` to an absolute directory to place them elsewhere. Do not commit this directory. The scripts remove their own processes and containers, but retain local run outputs for inspection; they do not delete existing services or data.

## Kestrel and YARP scope

YARP uses the configured ASP.NET Core server for incoming HTTPS. For a YARP app hosted on Kestrel on Linux, this investigation concerns **cloudflared → Kestrel's OpenSSL-backed TLS listener**, before YARP request processing. It does not test YARP's outgoing `HttpClient` connections, IIS, or Http.Sys. The independent fixture intentionally isolates Kestrel and does not claim a separate YARP integration test. See [Microsoft's YARP HTTPS/TLS documentation](https://learn.microsoft.com/en-us/aspnet/core/fundamentals/servers/yarp/https-tls?view=aspnetcore-10.0).

## Supporting material

- [Investigation, protocol details and upstream references](docs/investigation.md)
- [Symptoms, log collection and diagnosis](docs/troubleshooting.md)
- [Observed results and what they do not prove](docs/test-results.md)
- [Optional Caddy comparison used during diagnosis](docs/caddy-control.md)
- [Upstream cloudflared issue #1827](https://github.com/cloudflare/cloudflared/issues/1827) and [original report](docs/upstream-issue-draft.md)
- [Build provenance](evidence/build-manifest.json) and [publication/privacy notes](SECURITY.md)
