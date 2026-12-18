# Test results and limits

**The official [cloudflared 2026.12.2 Linux amd64 binary](https://github.com/cloudflare/cloudflared/releases/tag/2026.12.2) reached the ML-DSA-65-only Kestrel origin with verification enabled.** The 2026.12.0 baseline returned HTTP 502.

| Experiment on 17 December 2026 | Public GETs | Evidence |
|---|---|---|
| Release retest without `--pq` | 4/4 HTTP 200 | [Exact responses and request counters](../evidence/release-2026.12.2.json) |
| Separate `--pq` comparison of two Kestrel group policies | 4/4 HTTP 200 | [Handshake selections and negative controls](../evidence/pq-2026.12.2.json) |

The [`--pq` follow-up](pq-quick-tunnel.md) recorded two edge and four Kestrel handshakes. All selected `X25519MLKEM768`. A separate client offering only classical X25519 succeeded against the default listener and failed against the listener using [the restricted OpenSSL configuration](../repro/kestrel/pqonly.cnf).

## Quick Tunnel retest on 17 December 2026

An HTTPS client on the test host requested the **public** Quick Tunnel hostname. Each request went through the Cloudflare edge and the connector to [ASP.NET Core Kestrel](../repro/kestrel/Program.cs) over verified HTTPS. We set the fixture's root CA and server name on the connector, left `GODEBUG` unset and used no intermediate proxy. The TLS 1.3 listener offered only the ML-DSA-65 server chain with session resumption disabled.

| Run | First GET | Second GET | Exact body matches | Connector total requests | Connector HTTP 200 count |
|---|---|---|---|---|---|
| Initial retest [reported in #1827](https://github.com/cloudflare/cloudflared/issues/1827#issuecomment-7816523067) | 200 | 200 | 2/2 | 0 → 2 | 2 |
| Fresh tunnel using the [repository script](../repro/scripts/run-tunnel.sh) with `--release-only` | 200 | 200 | 2/2 | 0 → 2 | 2 |

Each run used a fresh connector and Kestrel instance. The two GETs in each run used different query strings with `Cache-Control: no-cache`. Every response matched `mldsa-origin-repro-ok\n` byte for byte, including the final newline, and included `CF-Ray` and `CF-Cache-Status: DYNAMIC`. The counters confirm two forwarded requests per run. The connector could reuse its HTTPS connection for the second request.

The initial tunnel's hostname resolved after 181 seconds. In the script run we observed `NXDOMAIN` during setup, and the first HTTP 200 arrived 428 seconds after registration. Both tunnels stopped after their checks.

Earlier HTTP 530 responses with Cloudflare error 1016 occurred before requests reached the connector. A separate network probe received HTTP 530 with error 1033 five seconds after the initial tunnel stopped. We excluded these probes from the counts above. All four successful requests came from the test host through the public URLs.

See the [sanitized run records](../evidence/release-2026.12.2.json) and the [command to repeat the release test](../README.md#verify-the-official-release).

### Separate local TLS check

To inspect the ClientHello independently of tunnel DNS, we pointed each binary's `--quick-service` at the same local Kestrel fixture and supplied a trust root through `SSL_CERT_FILE`. This exercises the provisioning client. The public GETs above establish the forwarding result.

| Client | `signature_algorithms` (13) | `signature_algorithms_cert` (50) | Local result |
|---|---|---|---|
| 2026.12.0 | Includes ML-DSA-44, 65 and 87 | Present without ML-DSA | TLS handshake failure |
| 2026.12.2 | Includes ML-DSA-44, 65 and 87 | Absent | Verified TLS, then HTTP 404 for `POST /tunnel` |
| 2026.12.2 with an unrelated CA | Includes ML-DSA-44, 65 and 87 | Absent | Certificate rejected with `unknown authority` |

The local 404 was expected because the fixture only maps `GET /`. OpenSSL also verified the server with `mldsa65` and failed when restricted to RSA signatures. We did not decrypt TLS 1.3 `CertificateVerify`. The authentication evidence comes from the verified connection, the single server certificate and these controls.

## Tested environment

| Component | Version / identity |
|---|---|
| Official Linux amd64 retest | 2026.12.2, Go 1.27.5 with [Cloudflare's TLS backport](https://github.com/cloudflare/cloudflared/commit/70f6284b83f502feb6e735c5998de3ddef5ff1d6) |
| Official Linux amd64 baseline | 2026.12.0, Go 1.27.4 |
| Rebuilt cloudflared source | Commit `735442ba3f83806cb7e9c350d94b1b3904de1638` |
| Rebuilt Go toolchain | Development commit `24e8bc0b481ecbe03dd253834fb1621796b4ce0c` |
| Original lab .NET / ASP.NET Core runtime | 10.0.16 |
| Public Kestrel fixture .NET / ASP.NET Core runtime | 10.0.15 |
| Public fixture SDK | 10.0.404 |
| Native TLS library | OpenSSL 3.5.5 |
| Original lab OS | Linux, Ubuntu 26.04.1 |
| Certificate chain | ML-DSA-65 leaf, intermediate and root |
| Origin TLS policy | TLS 1.3 only; session resumption disabled |

See [build provenance](../evidence/build-manifest.json) for immutable source and public image identities. Versions are observations from the tested artifacts, not claims about every supported platform.

## Original investigation on 11 December 2026

| Case | Result | Interpretation |
|---|---|---|
| Official cloudflared 2026.12.0 | 502; `remote error: tls: handshake failure` | Reproduces the affected origin handshake |
| Rebuilt binary, `tlssigalgscert=0` | 200; exact expected synthetic body | Direct ML-DSA origin connection works with the new advertisement behavior |
| Same rebuilt binary, `tlssigalgscert=1` | 502; same handshake error | Changing only the compatibility setting restores the failure |

CA trust and server-name validation remain enabled. The root certificate, SNI, server certificate context and listener remain the same across the fixed/legacy comparison. No Caddy process is used in this experiment.

The independent public fixture is also exercised by `run-local.sh` and `run-tunnel.sh`. Its validation record is [fixture-validation.json](../evidence/fixture-validation.json). The public fixture replaces application-specific setup from the original investigation; none of that application code or configuration is redistributed.

### Original controls

| Control | Observed result |
|---|---|
| OpenSSL offering only `mldsa65`, with CA and hostname checks | TLS 1.3 succeeds; `Signature type: mldsa65`; `Verification: OK` |
| OpenSSL offering only RSA handshake signatures | Handshake failure |
| Diagnostic Go client built with the fixed toolchain, `tlssigalgscert=0` | Verified 200; leaf public key is ML-DSA |
| Same Go client, `tlssigalgscert=1` | Handshake failure |
| Fixed Go client with an unrelated CA | Certificate verification rejected |
| Optional Caddy / Go 1.27.3 comparison | Correct CA succeeds; unrelated CA fails |

Earlier investigation controls also found that the affected official client still failed with its certificate-verification bypass enabled. The provided reproduction scripts do not use a verification bypass.

### What the original packet summary establishes

[handshake-summary.json](../evidence/handshake-summary.json) is a curated extract from the original synthetic-origin packet observations, rather than a raw capture. It deliberately omits endpoints, ports, random values, session identifiers, tunnel addresses and timestamps.

- Stock Go 1.27.4: ML-DSA in extension 13, absent from extension 50.
- Rebuilt cloudflared with `tlssigalgscert=0`: ML-DSA in extension 13; extension 50 absent; ServerHello selects X25519MLKEM768.
- Same rebuilt cloudflared with `tlssigalgscert=1`: extension 50 returns without ML-DSA; the server rejects the handshake.

TLS 1.3 CertificateVerify is encrypted. These captures were **not decrypted**, so this repository does not claim to read that signature directly from the packet data. The successful ML-DSA authentication conclusion also uses the single ML-DSA-key server certificate context, the absence of alternative classical certificates, disabled resumption, the verified connection, and the independent OpenSSL control.

`ConnectionState.CurveID` identifies key exchange. The X.509 certificate's signature algorithm identifies its issuer's signature. Neither should be mislabeled as a direct observation of the TLS CertificateVerify message.

### Original build and test coverage

The original successful Linux artifact was cross-compiled on Windows from unpatched cloudflared and Go source. The same pinned Go toolchain passed these Go TLS tests on that build host:

- `TestAdvertisedSignatureAlgorithms`
- `TestSupportedSignatureAlgorithmsMLDSAGating`
- `TestHandshakeMLDSA`

The cloudflared `./tlsconfig` and `./crypto` package tests also passed on the Windows build host. This is **not** a claim that the complete Linux test suite passes with upstream Go.

The Linux source-build script provided here runs the TLS configuration package plus selected portable crypto tests. It does not run `TestSupportedCurvesNegotiation`, whose existing Linux branch expects the draft group `P256Kyber768Draft00` (`0xfe32`) to be advertised. The upstream Go toolchain used here does not implement that draft group. This separate environment-dependent test issue is discussed in [cloudflared #1810](https://github.com/cloudflare/cloudflared/issues/1810) and [PR #1811](https://github.com/cloudflare/cloudflared/pull/1811); it is not the ML-DSA certificate failure.

See the fixture validation record for exactly which public scripts were executed. A full cloudflared test/lint suite, performance study, production rollout and separate YARP integration test are outside this reproduction.

## Limits of the conclusion

The release retest covers the tested Linux amd64 binary and Kestrel's incoming TLS connection. The separate [`--pq` report](pq-quick-tunnel.md) also covers the connector's edge tunnel. Other platforms, independently compiled binaries, YARP routing and the visitor-to-edge TLS connection require separate verification.
