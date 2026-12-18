# Enforcing hybrid key exchange on ASP.NET Core Kestrel

**An ML-DSA-65 certificate alone still allowed classical X25519 key exchange.** To require ML-KEM on the origin connection, we restricted Kestrel's OpenSSL group list to `X25519MLKEM768`. The [Cloudflare Tunnel `--pq` flag](https://developers.cloudflare.com/tunnel/configuration/#post-quantum-authentication-beta) applies to the connector's separate TLS connection to Cloudflare.

On 17 December 2026 we ran two fresh Quick Tunnels with the official [cloudflared 2026.12.2 Linux amd64 binary](https://github.com/cloudflare/cloudflared/releases/tag/2026.12.2), ASP.NET Core 10.0.15 and OpenSSL 3.5.5. Each listener used a single ML-DSA-65 certificate chain, TLS 1.3 and no resumption. The connector verified the origin CA and hostname with `GODEBUG` unset.

| Test | Default Kestrel groups | Only X25519MLKEM768 |
|---|---|---|
| Public GETs via `--pq` | 200, 200 | 200, 200 |
| Edge tunnel group | X25519MLKEM768 | X25519MLKEM768 |
| Kestrel group on both GETs | X25519MLKEM768 | X25519MLKEM768 |
| OpenSSL client offering ML-DSA-65 and X25519MLKEM768 | Verified | Verified |
| OpenSSL client offering ML-DSA-65 and **X25519 only** | **Verified** | **Handshake rejected** |
| OpenSSL client offering only RSA signatures | Handshake rejected | Handshake rejected |

The X25519-only control shows which policy prevents fallback. Both listeners selected the hybrid group when cloudflared offered it. Only the restricted listener rejected a client that offered no hybrid group.

## Configure OpenSSL for the Kestrel process

Use the complete [tested file](../repro/kestrel/pqonly.cnf). The first three sections tell OpenSSL to apply the final section when it creates a TLS context.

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

1. Mount the file read-only in the **Kestrel container**. The [fixture launcher](../repro/scripts/common.sh) uses these Docker options from the repository root.

   ```bash
   -v "$PWD/repro/kestrel/pqonly.cnf:/etc/pqonly.cnf:ro" \
   -e OPENSSL_CONF=/etc/pqonly.cnf
   ```

2. Start a fresh .NET process with that environment. For a Linux process outside Docker, set the variable on the application command, for example `OPENSSL_CONF="$PWD/repro/kestrel/pqonly.cnf" dotnet MyApp.dll` from the repository root, substituting your application path.
3. Keep the server certificate selection separate. The [Kestrel fixture](../repro/kestrel/Program.cs) supplies only an ML-DSA-65 server chain. The `Groups` directive controls key exchange and leaves certificate selection to the application.

OpenSSL applies [`system_default`](https://docs.openssl.org/3.5/man5/config/) to new TLS contexts in the process. **This can also affect outbound connections from a Kestrel-hosted YARP application.** The file is a minimal example for the isolated Linux fixture. Preserve existing provider and security settings when adapting it. Avoid replacing the host's global configuration. Clients without the required group will fail to connect.

The [`Groups` directive](https://docs.openssl.org/3.5/man3/SSL_CONF_cmd/) must contain only the hybrid group for this policy. For example, `X25519MLKEM768:X25519` still permits classical key exchange. `MinProtocol = TLSv1.3` alone also allows classical groups.

## Verify the policy locally

Run from the repository root on Linux x86-64 with Docker, Bash and `timeout`. The first run obtains the pinned SDK image. No public tunnel or Go build is needed.

```bash
bash repro/scripts/check-kestrel-groups.sh
```

The script starts the two Kestrel listeners in turn on loopback. Each OpenSSL client runs with `OPENSSL_CONF` cleared so it can offer X25519 independently of the server's policy. The script checks for successful ML-DSA authentication with the hybrid group, a TLS alert for RSA-only signatures and opposite results for the X25519-only control. It treats an unrelated transport error as a failed test.

## Repeat the public Quick Tunnel comparison

These opt-in commands each expose the fixture's static response through one temporary public Quick Tunnel. See the [release prerequisites](../README.md#verify-the-official-release) and allow [Cloudflare's bootstrap and tunnel traffic](https://developers.cloudflare.com/tunnel/configuration/#firewall-rules).

```bash
# Keep Kestrel's default groups.
bash repro/scripts/run-tunnel.sh --allow-public-test --pq

# Mount the restricted policy in Kestrel.
bash repro/scripts/run-tunnel.sh --allow-public-test --pq --kestrel-hybrid-only
```

`--kestrel-hybrid-only` is an option of this repository's script. Both commands use cloudflared's `--pq --protocol http2 --proxy-keepalive-timeout 2s`. The script checks the local controls, the edge connection metric before and after the GETs, the two exact HTTP responses and the connector counters. It waits five seconds between requests.

The public script uses no packet capture or process tracing. The [recorded experiment](../evidence/pq-2026.12.2.json) included additional handshake observations described below. A successful script run alone does not identify the origin's negotiated group when several groups are allowed.

## How we verified each TLS connection

| Connection | Key exchange evidence | Server authentication evidence |
|---|---|---|
| cloudflared → Cloudflare edge | Both ClientHellos offered only X25519MLKEM768. Both ServerHellos selected it. | Both registered connections reported an ML-DSA-44 leaf. The second run also recorded signature scheme `0x0904`. |
| cloudflared → Kestrel | All four ClientHellos also offered classical groups. Each ServerHello selected X25519MLKEM768. | All four server signature checks recorded ML-DSA-65 (`0x0905`). |

All six TLS 1.3 ServerHellos selected [group `0x11ec`](https://www.iana.org/assignments/tls-parameters/) with a 1,120-byte server key share. None selected a pre-shared key. Each connector recorded exactly two HTTP 200 responses. Each response had the expected body including the final newline, a `CF-Ray` header and `CF-Cache-Status: DYNAMIC`.

Cloudflared's [connection metric](https://github.com/cloudflare/cloudflared/blob/73fc76dfd2d2af8e9714d0b31fbb81b95e4f40df/connection/tls_info.go) reports the negotiated group and leaf key. We separately observed the signature scheme passed to Go's TLS 1.3 server certificate verification path on the isolated connector. We excluded signature-list enumeration and correlated events with registration, Hello records and request times. No session keys were exported. The first edge signature measurement was invalid and discarded. The corrected observation covered the second edge handshake and all four origin handshakes.

The second run also recorded two ECDSA P-256 signatures during startup before the ML-DSA-44 tunnel handshake. Cloudflare [documents its public WebPKI dependency during bootstrap](https://developers.cloudflare.com/tunnel/configuration/#post-quantum-authentication-beta). The results cover the two data connections in the table. Visitor-to-edge TLS, QUIC and a separate YARP routing test were outside this experiment.

See [sanitized results](../evidence/pq-2026.12.2.json), [binary provenance](../evidence/build-manifest.json) and the [earlier release test without `--pq`](test-results.md#quick-tunnel-retest-on-17-december-2026).
