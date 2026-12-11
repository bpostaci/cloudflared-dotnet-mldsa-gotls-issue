using System.Net;
using System.Net.Security;
using System.Security.Authentication;
using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;
using Microsoft.AspNetCore.Server.Kestrel.Core;
using Microsoft.AspNetCore.Server.Kestrel.Https;

// Independent fixture: no application-specific certificate loaders or proxy code.
const string serverName = "origin.example.test";
const string response = "mldsa-origin-repro-ok\n";
if (!OperatingSystem.IsLinux() || !MLDsa.IsSupported)
    throw new PlatformNotSupportedException("This fixture requires Linux with native ML-DSA support.");

var certificateDirectory = Environment.GetEnvironmentVariable("REPRO_CERT_DIR") ?? "/work/certs";
Directory.CreateDirectory(certificateDirectory);
var now = DateTimeOffset.UtcNow;

// Keys stay in memory. Only public certificates are written to the private run directory.
using var rootKey = MLDsa.GenerateKey(MLDsaAlgorithm.MLDsa65);
var rootRequest = new CertificateRequest("CN=Reproduction ML-DSA Root", rootKey);
AddAuthorityExtensions(rootRequest);
using var root = rootRequest.CreateSelfSigned(now.AddMinutes(-5), now.AddDays(2));

using var issuerKey = MLDsa.GenerateKey(MLDsaAlgorithm.MLDsa65);
var issuerRequest = new CertificateRequest("CN=Reproduction ML-DSA Intermediate", issuerKey);
AddAuthorityExtensions(issuerRequest);
using var issuerPublic = issuerRequest.Create(root.SubjectName,
    X509SignatureGenerator.CreateForMLDsa(rootKey), now.AddMinutes(-4), now.AddDays(1),
    RandomNumberGenerator.GetBytes(16));
using var issuer = issuerPublic.CopyWithPrivateKey(issuerKey);

using var leafKey = MLDsa.GenerateKey(MLDsaAlgorithm.MLDsa65);
var leafRequest = new CertificateRequest("CN=" + serverName, leafKey);
leafRequest.CertificateExtensions.Add(new X509BasicConstraintsExtension(false, false, 0, true));
leafRequest.CertificateExtensions.Add(new X509KeyUsageExtension(X509KeyUsageFlags.DigitalSignature, true));
leafRequest.CertificateExtensions.Add(new X509EnhancedKeyUsageExtension(
    new OidCollection { new Oid("1.3.6.1.5.5.7.3.1") }, false));
var names = new SubjectAlternativeNameBuilder();
names.AddDnsName(serverName);
leafRequest.CertificateExtensions.Add(names.Build());
using var leafPublic = leafRequest.Create(issuer.SubjectName,
    X509SignatureGenerator.CreateForMLDsa(issuerKey), now.AddMinutes(-3), now.AddHours(8),
    RandomNumberGenerator.GetBytes(16));
using var leaf = leafPublic.CopyWithPrivateKey(leafKey);

using var unrelatedKey = RSA.Create(2048);
var unrelatedRequest = new CertificateRequest("CN=Unrelated Reproduction Root",
    unrelatedKey, HashAlgorithmName.SHA256, RSASignaturePadding.Pkcs1);
AddAuthorityExtensions(unrelatedRequest);
using var unrelated = unrelatedRequest.CreateSelfSigned(now.AddMinutes(-5), now.AddDays(1));
File.WriteAllText(Path.Combine(certificateDirectory, "root.pem"), root.ExportCertificatePem());
File.WriteAllText(Path.Combine(certificateDirectory, "wrong-root.pem"), unrelated.ExportCertificatePem());
File.WriteAllText(Path.Combine(certificateDirectory, "leaf.pem"), leaf.ExportCertificatePem());

var trust = SslCertificateTrust.CreateForX509Collection(new X509Certificate2Collection(root), false);
var certificateContext = SslStreamCertificateContext.Create(
    leaf, new X509Certificate2Collection(issuerPublic), offline: true, trust: trust);
if (certificateContext.IntermediateCertificates.Count != 1)
    throw new InvalidOperationException("Expected exactly one intermediate certificate.");

var builder = WebApplication.CreateBuilder(args);
builder.Logging.ClearProviders();
builder.Logging.AddSimpleConsole();
builder.Logging.SetMinimumLevel(LogLevel.Warning);
// The handshake error occurs before HTTP middleware, including YARP, can run.
builder.Logging.AddFilter("Microsoft.AspNetCore.Server.Kestrel", LogLevel.Debug);
builder.WebHost.ConfigureKestrel(server =>
{
    // Docker publishes this container listener only on host loopback.
    server.Listen(IPAddress.Any, 8443, listener =>
    {
        listener.Protocols = HttpProtocols.Http1;
        listener.UseHttps(new TlsHandshakeCallbackOptions
        {
            OnConnection = hello =>
            {
                if (!string.Equals(hello.ClientHelloInfo.ServerName, serverName, StringComparison.OrdinalIgnoreCase))
                    throw new AuthenticationException("Unexpected test server name.");
                return ValueTask.FromResult(new SslServerAuthenticationOptions
                {
                    ServerCertificateContext = certificateContext,
                    EnabledSslProtocols = SslProtocols.Tls13,
                    AllowTlsResume = false,
                    ApplicationProtocols = [SslApplicationProtocol.Http11]
                });
            }
        });
    });
});
var app = builder.Build();
app.MapGet("/", () => Results.Text(response));
await app.StartAsync();
Console.WriteLine($"ORIGIN_READY runtime={Environment.Version} certificate=ML-DSA-65 tls=1.3 resumption=false");
await app.WaitForShutdownAsync();

static void AddAuthorityExtensions(CertificateRequest request)
{
    request.CertificateExtensions.Add(new X509BasicConstraintsExtension(true, false, 0, true));
    request.CertificateExtensions.Add(new X509KeyUsageExtension(X509KeyUsageFlags.KeyCertSign, true));
    request.CertificateExtensions.Add(new X509SubjectKeyIdentifierExtension(request.PublicKey, false));
}
