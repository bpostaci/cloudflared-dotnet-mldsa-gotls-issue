# Optional diagnostic control: Caddy

Caddy was used only to compare another Go TLS client against the same ML-DSA Kestrel origin. It is not the focus of this repository, and the successful direct cloudflared test does not require it.

The tested Caddy image was **v2.11.9, compiled with Go 1.27.3**. Its ClientHello advertised ML-DSA in both signature lists, unlike the tested Go 1.27.4-based cloudflared artifact. The origin accepted that connection.

| Control | Observation |
|---|---|
| Caddy with the correct root and SNI | HTTP 200, expected synthetic response |
| Same setup with an unrelated CA | HTTP 502, `x509: certificate signed by unknown authority` |
| Packet-level ClientHello comparison | ML-DSA present in both signature extensions |

The Kestrel listener had only an ML-DSA certificate context, no classical alternative and no TLS resumption. These controls support that the successful backend connection did not fall back to a classical server signature. The packet capture did not decrypt TLS 1.3 CertificateVerify; do not describe it as direct observation of that encrypted message.

The earlier complete comparison path was:

```text
cloudflared -- HTTP over loopback --> Caddy -- verified TLS --> Kestrel
```

Only the Caddy-to-Kestrel leg was an ML-DSA TLS connection. An HTTP response through that arrangement does not establish ML-DSA authentication on every hop.

Run this optional comparison after building the clients:

```bash
bash repro/scripts/run-local.sh --with-caddy
```

The image digest is pinned in `repro/pins.env`. A different Caddy version or a rebuild using another Go toolchain may behave differently. Do not generalize these results to all Caddy builds or treat this comparison as a permanent deployment recommendation.
