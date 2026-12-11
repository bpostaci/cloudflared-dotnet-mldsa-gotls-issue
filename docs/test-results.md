# Test results and limits

The main question is whether cloudflared can authenticate and reach an **ML-DSA-only Kestrel HTTPS origin**, without an intermediate proxy and without disabling certificate verification.

## Tested environment

| Component | Version / identity |
|---|---|
| Official cloudflared, Linux amd64 | 2026.12.0, embedded Go 1.27.4 |
| Rebuilt cloudflared source | Commit `735442ba3f83806cb7e9c350d94b1b3904de1638` |
| Rebuilt Go toolchain | Development commit `24e8bc0b481ecbe03dd253834fb1621796b4ce0c` |
| .NET / ASP.NET Core runtime | 10.0.16 |
| Public fixture SDK | 10.0.404 |
| Native TLS library | OpenSSL 3.5.5 |
| Origin OS | Linux, Ubuntu 26.04.1 |
| Certificate chain | ML-DSA-65 leaf, intermediate and root |
| Origin TLS policy | TLS 1.3 only; session resumption disabled |

See [build provenance](../evidence/build-manifest.json) for immutable source and public image identities. Versions are observations from the tested artifacts, not claims about every supported platform.

## Direct cloudflared-to-Kestrel experiment

| Case | Result | Interpretation |
|---|---|---|
| Official cloudflared 2026.12.0 | 502; `remote error: tls: handshake failure` | Reproduces the affected origin handshake |
| Rebuilt binary, `tlssigalgscert=0` | 200; exact expected synthetic body | Direct ML-DSA origin connection works with the new advertisement behavior |
| Same rebuilt binary, `tlssigalgscert=1` | 502; same handshake error | Changing only the compatibility setting restores the failure |

CA trust and server-name validation remain enabled. The root certificate, SNI, server certificate context and listener remain the same across the fixed/legacy comparison. No Caddy process is used in this experiment.

The independent public fixture is also exercised by `run-local.sh` and `run-tunnel.sh`. Its validation record is [fixture-validation.json](../evidence/fixture-validation.json). The public fixture replaces application-specific setup from the original investigation; none of that application code or configuration is redistributed.

## Controls

| Control | Observed result |
|---|---|
| OpenSSL offering only `mldsa65`, with CA and hostname checks | TLS 1.3 succeeds; `Signature type: mldsa65`; `Verification: OK` |
| OpenSSL offering only RSA handshake signatures | Handshake failure |
| Diagnostic Go client built with the fixed toolchain, `tlssigalgscert=0` | Verified 200; leaf public key is ML-DSA |
| Same Go client, `tlssigalgscert=1` | Handshake failure |
| Fixed Go client with an unrelated CA | Certificate verification rejected |
| Optional Caddy / Go 1.27.3 comparison | Correct CA succeeds; unrelated CA fails |

Earlier investigation controls also found that the affected official client still failed with its certificate-verification bypass enabled. The provided reproduction scripts do not use a verification bypass.

## What the packet summary establishes

[handshake-summary.json](../evidence/handshake-summary.json) is a curated extract from the original synthetic-origin packet observations, rather than a raw capture. It deliberately omits endpoints, ports, random values, session identifiers, tunnel addresses and timestamps.

- Stock Go 1.27.4: ML-DSA in extension 13, absent from extension 50.
- Rebuilt cloudflared with `tlssigalgscert=0`: ML-DSA in extension 13; extension 50 absent; ServerHello selects X25519MLKEM768.
- Same rebuilt cloudflared with `tlssigalgscert=1`: extension 50 returns without ML-DSA; the server rejects the handshake.

TLS 1.3 CertificateVerify is encrypted. These captures were **not decrypted**, so this repository does not claim to read that signature directly from the packet data. The successful ML-DSA authentication conclusion also uses the single ML-DSA-key server certificate context, the absence of alternative classical certificates, disabled resumption, the verified connection, and the independent OpenSSL control.

`ConnectionState.CurveID` identifies key exchange. The X.509 certificate's signature algorithm identifies its issuer's signature. Neither should be mislabeled as a direct observation of the TLS CertificateVerify message.

## Build and test coverage

The original successful Linux artifact was cross-compiled on Windows from unpatched cloudflared and Go source. The same pinned Go toolchain passed these Go TLS tests on that build host:

- `TestAdvertisedSignatureAlgorithms`
- `TestSupportedSignatureAlgorithmsMLDSAGating`
- `TestHandshakeMLDSA`

The cloudflared `./tlsconfig` and `./crypto` package tests also passed on the Windows build host. This is **not** a claim that the complete Linux test suite passes with upstream Go.

The Linux source-build script provided here runs the TLS configuration package plus selected portable crypto tests. It does not run `TestSupportedCurvesNegotiation`, whose existing Linux branch expects the draft group `P256Kyber768Draft00` (`0xfe32`) to be advertised. The upstream Go toolchain used here does not implement that draft group. This separate environment-dependent test issue is discussed in [cloudflared #1810](https://github.com/cloudflare/cloudflared/issues/1810) and [PR #1811](https://github.com/cloudflare/cloudflared/pull/1811); it is not the ML-DSA certificate failure.

See the fixture validation record for exactly which public scripts were executed. A full cloudflared test/lint suite, performance study, production rollout and separate YARP integration test are outside this reproduction.

## Limits of the conclusion

This demonstrates a specific Go-to-OpenSSL certificate-advertisement interoperability issue with the stated versions and ML-DSA chain. It does not establish that all .NET/OpenSSL applications are affected, that every TLS failure has this cause, or that ML-DSA authentication is used on Cloudflare's other TLS hops. The development build is evidence for the fix, not an official supported cloudflared release.
