# Symptoms, log collection and diagnosis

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
6. Confirm the same-origin A/B result: the rebuilt binary with `tlssigalgscert=0` succeeds; the same binary with `tlssigalgscert=1` fails.

`502`, `SSL_ERROR_SSL` and `handshake failure` are broad errors. Even `no suitable signature algorithm` can have other causes. The version, certificate and A/B evidence together identify this particular interoperability problem.

## Common misleading clues

- `X25519MLKEM768` describes **key exchange**, not the server's signature algorithm. It does not prove ML-DSA authentication.
- An ML-DSA-capable X.509 parser does not prove that TLS advertises ML-DSA certificate acceptance.
- Disabling certificate verification did not repair the affected stock client in the original controls. The server rejects the advertised signature constraints before that client-side trust check can help.
- A new Go toolchain alone is insufficient for the unchanged cloudflared module in this test: its compatibility default remains `tlssigalgscert=1`. The new toolchain must also run with `GODEBUG=tlssigalgscert=0`.

For a report, share the exact error strings, versions, synthetic certificate algorithms, sanitized result table and ClientHello extension summary. Do not attach private keys, production PFX files, unreviewed packet captures or full tunnel logs.
