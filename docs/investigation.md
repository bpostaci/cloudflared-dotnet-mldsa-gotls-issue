# Investigation: Go TLS client to a .NET/OpenSSL origin

## The connection under test

```mermaid
flowchart LR
    B[HTTP client] --> E[Cloudflare edge]
    E --> C[cloudflared connector]
    C -->|Origin TLS handshake| K[Kestrel on Linux / OpenSSL]
    K --> A[ASP.NET Core application or YARP]
```

The investigation concerns the **connector-to-origin** TLS handshake. The origin presents an ML-DSA-65 leaf signed by an ML-DSA-65 intermediate and root. With 2026.12.0 the handshake failed before HTTP routing. With 2026.12.2 the same scenario yielded [four verified HTTP 200 responses across two runs](test-results.md#quick-tunnel-retest-on-17-december-2026).

The public fixture is newly written, self-contained Kestrel code. It generates disposable certificates and returns one static response. No application-specific certificate loader or original deployment code is included.

## Two lists with different meanings

| TLS extension | Meaning relevant to this investigation |
|---|---|
| `signature_algorithms` (13 / `0x000d`) | Signature schemes accepted for TLS handshake messages; also constrains certificate signatures when the separate certificate extension is absent |
| `signature_algorithms_cert` (50 / `0x0032`) | Separate constraints on certificate signatures when this extension is present |

The observed stock Go 1.27.4 ClientHello includes ML-DSA codepoints `0x0904`, `0x0905`, `0x0906` in the first list but not the second. This is not equivalent to advertising ML-DSA in both lists. OpenSSL rejects the offered chain with `no suitable signature algorithm` in the tested Kestrel configuration.

The upstream reports have distinct roles:

- [Go #81199](https://github.com/golang/go/issues/81199) is the main middlebox discussion. The maintainers chose a temporary certificate-list restriction for Go 1.27 and removal of the extension for Go 1.28.
- [Go #82536](https://github.com/golang/go/issues/82536) tracks the Go 1.27.4 workaround: retain ML-DSA in `signature_algorithms`, but omit it from `signature_algorithms_cert`.
- [Go #82553](https://github.com/golang/go/issues/82553#issuecomment-6424773777) is a related report closed as a duplicate of those two issues.

These reports explain the upstream compatibility decision; this repository demonstrates its effect on the cloudflared-to-Kestrel origin connection. The restriction was deliberate, rather than proof that the binary lacked all ML-DSA implementation code.

## What changed upstream

The change is [Go commit `a28ebaf`](https://github.com/golang/go/commit/a28ebaf5c59c5b52f03ae5ce31a1058be0cdf10e), **crypto/tls: stop sending signature_algorithms_cert** ([CL 864567](https://go-review.googlesource.com/c/go/+/864567)). It references `Fixes #81199` and explicitly explains that the Go 1.27.4 workaround incorrectly tells peers that ML-DSA-signed certificates are not accepted. This change is included in the development snapshot tested here.

The tested Go development commit is:

```text
24e8bc0b481ecbe03dd253834fb1621796b4ce0c
```

Its [`advertisedSignatureAlgorithms`](https://github.com/golang/go/blob/24e8bc0b481ecbe03dd253834fb1621796b4ce0c/src/crypto/tls/common.go#L1944-L1966) function omits the separate certificate extension under the new behavior. The ML-DSA-capable signature list then applies to certificates too. `GODEBUG=tlssigalgscert=1` restores the older separate-list behavior.

The compatibility setting is declared as [`Changed: 28, Old: "1"`](https://github.com/golang/go/blob/24e8bc0b481ecbe03dd253834fb1621796b4ce0c/src/internal/godebugs/table.go#L74). That detail matters because [cloudflared 2026.12.0 targets Go 1.27.4](https://github.com/cloudflare/cloudflared/blob/2026.12.0/go.mod). Our rebuilt artifact's build metadata still contained `DefaultGODEBUG=...,tlssigalgscert=1,...`. We explicitly used `GODEBUG=tlssigalgscert=0` for the successful test.

The Cloudflared source was not patched. The Go source was not patched either; a `VERSION` metadata file identified the commit in the downloaded source archive. The build script uses `GOTOOLCHAIN=local` and invokes the selected compiler directly, avoiding an automatic return to the module's pinned older compiler.

## How the fix shipped in cloudflared 2026.12.2

For [cloudflared #1827](https://github.com/cloudflare/cloudflared/issues/1827), Cloudflare [backported the Go change in TUN-11701](https://github.com/cloudflare/cloudflared/commit/70f6284b83f502feb6e735c5998de3ddef5ff1d6). The [official release](https://github.com/cloudflare/cloudflared/releases/tag/2026.12.2) we tested embeds Go 1.27.5 with the patch. Our local ClientHello check found that the official binary omitted extension 50 with `GODEBUG` unset.

The patch matters when comparing binaries. A build made with unmodified Go 1.27.5 can report the same Go version. Check the [release artifact and SHA-256](../evidence/build-manifest.json) when repeating the test. Updating Go on the host leaves the TLS implementation embedded in an existing connector unchanged.

## YARP scope

For **YARP hosted on Kestrel on Linux**, inbound HTTPS is terminated by Kestrel's .NET TLS stack. This makes the same handshake boundary relevant to that deployment shape. [Microsoft documents](https://learn.microsoft.com/en-us/aspnet/core/fundamentals/servers/yarp/https-tls?view=aspnetcore-10.0) incoming server-specific TLS and outgoing `HttpClient` TLS separately.

This repository reproduces the inbound Kestrel boundary. It does not load YARP, test YARP's outbound HTTPS connections, or establish a YARP routing defect. Different server hosts, TLS terminators, operating systems or certificate chains require separate verification.

## Key exchange and server authentication

Our [`--pq` Quick Tunnel tests](pq-quick-tunnel.md) measured these properties independently. The default Kestrel listener authenticated with ML-DSA-65 even when a control client offered only X25519. Restricting the listener's OpenSSL groups to `X25519MLKEM768` rejected that client.

`X25519MLKEM768` combines X25519 and ML-KEM-768 for key exchange. ML-DSA provides digital signatures. A connection can also use hybrid key exchange with a classical RSA or ECDSA certificate.

[cloudflared issue #1810](https://github.com/cloudflare/cloudflared/issues/1810) and [PR #1811](https://github.com/cloudflare/cloudflared/pull/1811) concern negotiated key-exchange groups and `PostQuantumStrict`/`PostQuantumPrefer` test coverage. They do not address this ML-DSA certificate-list regression.

The [optional Caddy experiment](caddy-control.md) was a comparison used to isolate the Go-version difference. It is not the primary reproduction or the demonstrated direct-connection resolution.
