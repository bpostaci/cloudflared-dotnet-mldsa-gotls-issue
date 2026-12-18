# Symptoms, log collection and diagnosis

For this ML-DSA-only Kestrel failure, the [official cloudflared 2026.12.2 Linux amd64 release](https://github.com/cloudflare/cloudflared/releases/tag/2026.12.2) restored verified HTTPS with `GODEBUG` unset. Keep the origin CA and hostname checks enabled. [Repeat the release test](../README.md#verify-the-official-release) to compare with the reported result.

## Start with the connector error

A browser's 502 does not identify the failed TLS hop. Inspect the **local cloudflared connector** log. The observed error text was:

```text
Unable to reach the origin service. The service may be down or it may not be responding to traffic from cloudflared: remote error: tls: handshake failure
```

The same underlying error may appear inside `failed to proxy HTTP` or `failed to serve incoming request`. Despite the general wording, the test origin was running and accepted a verified OpenSSL ML-DSA handshake.

The provided tunnel script uses info-level cloudflared logging and writes raw output to `.work/runs/test-*/tunnel-*.log`. It never prints the temporary tunnel hostname in the shared result summary. To inspect the relevant local lines:

```bash
rg -n 'remote error: tls: handshake failure|Unable to reach the origin service' .work/runs
```

If `rg` is not installed, use `grep -R -n -E` with the same pattern and directory. Keep the full logs private: they can contain addresses, tunnel URLs and request metadata.

## Read the Kestrel/OpenSSL side

The corresponding diagnostic category is:

```text
Microsoft.AspNetCore.Server.Kestrel.Https.Internal.HttpsConnectionMiddleware
```

The observed exception chain was:

```text
Failed to authenticate HTTPS connection.
System.Security.Authentication.AuthenticationException: Authentication failed, see inner exception.
Interop+OpenSsl+SslException: SSL Handshake failed with OpenSSL error - SSL_ERROR_SSL.
Interop+Crypto+OpenSslCryptographicException: error:0A000076:SSL routines::no suitable signature algorithm
```

The fixture enables debug logging for `Microsoft.AspNetCore.Server.Kestrel`; its shutdown handler saves the container output to the local run's `origin.log`. For another diagnostic ASP.NET Core environment, a targeted logging setting is:

```json
{
  "Logging": {
    "LogLevel": {
      "Microsoft.AspNetCore.Server.Kestrel": "Debug"
    }
  }
}
```

Enable verbose diagnostics only for the intended investigation. In a Kestrel-hosted YARP app, an incoming TLS failure happens before the HTTP request reaches YARP routes, so proxy routing logs alone may not reveal the cause.

## Check whether this reproduction matches your failure

1. Confirm that the origin serves an ML-DSA public key and an ML-DSA-signed certificate chain. An ordinary RSA/ECDSA certificate is a different case.
2. Record the actual connector version and the **Go version embedded in that binary**. Installing a different Go or OpenSSL on the machine does not rebuild cloudflared. With a Go installation, `go version -m /path/to/cloudflared` reads the build metadata.
3. Check CA trust and SNI/hostname independently. An `unknown authority`, expiry, or hostname error is not the same failure. The reproduction keeps CA and hostname verification enabled.
4. Verify the origin with OpenSSL restricted to ML-DSA. `run-local.sh` performs this inside the pinned public SDK image, so it does not depend on the host's OpenSSL version.
5. Compare the two ClientHello extensions. For the affected Go 1.27.4 build, ML-DSA appears in extension 13 and is absent from extension 50. With the demonstrated fix enabled, extension 50 is omitted entirely.
6. Repeat the request through the public tunnel. Verify the exact response body and the increase in the connector's request and HTTP 200 counters. The original rebuild comparison is optional.

`502`, `SSL_ERROR_SSL` and `handshake failure` are broad errors. Even `no suitable signature algorithm` can have other causes. The version, certificate and ClientHello evidence together identify this particular interoperability problem.

## Quick Tunnel HTTP 530 during setup or shutdown

In the [release retest](test-results.md#quick-tunnel-retest-on-17-december-2026), DNS took 181 seconds to resolve. Keep the same tunnel running while the temporary hostname becomes available. Early 530/1016 responses left the connector request counter at zero. A 530/1033 response came after shutdown. Neither probe reached Kestrel. For the affected 502 case, the connector logged `remote error: tls: handshake failure`.

Cloudflare [acknowledged delays in publishing Quick Tunnel DNS records](https://github.com/cloudflare/cloudflared/issues/1835#issuecomment-7813088295). The script waits up to ten minutes for the temporary name and route. If the resolver still returns `NXDOMAIN` when that window expires, the origin handshake remains untested. The script reports an origin 502 immediately.

## Kestrel still accepts X25519 with `--pq`

An ML-DSA certificate authenticates the server. The TLS group controls key exchange. A client can authenticate Kestrel with ML-DSA while negotiating classical X25519. The [`--pq` setting](https://developers.cloudflare.com/tunnel/configuration/#post-quantum-authentication-beta) applies to the edge tunnel.

For the Linux fixture, check that the Kestrel process can read the [complete OpenSSL file](../repro/kestrel/pqonly.cnf) and inherits `OPENSSL_CONF=/etc/pqonly.cnf` at startup. Restart the test process after changing the file. Run [the paired group checks](pq-quick-tunnel.md#verify-the-policy-locally) with a fresh connection. The restricted listener must accept `X25519MLKEM768` and reject `X25519` alone with the same ML-DSA signature offer. A timeout or an unrelated CA error leaves the result inconclusive.

## Common misleading clues

- `X25519MLKEM768` describes **key exchange**, not the server's signature algorithm. It does not prove ML-DSA authentication.
- An ML-DSA-capable X.509 parser does not prove that TLS advertises ML-DSA certificate acceptance.
- Disabling certificate verification did not repair the affected stock client in the original controls. The server rejects the advertised signature constraints before that client-side trust check can help.
- Only the original development rebuild needed `GODEBUG=tlssigalgscert=0`. The 2026.12.0 official binary does not implement the setting, and the tested 2026.12.2 release works with it unset.

For a report, share the exact error strings, versions, synthetic certificate algorithms, sanitized result table and ClientHello extension summary. Do not attach private keys, production PFX files, unreviewed packet captures or full tunnel logs.
