using System.Net;
using System.Net.Security;
using System.Security.Authentication;
using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;
using System.Text;
using Webfront.Net10.Models;
using Webfront.Net10.Options;
using Webfront.Net10.Services;

namespace Webfront.Net10.Tests;

public sealed class VaultDirectMtlsClientTests : IDisposable
{
    private readonly string _tempDir;

    public VaultDirectMtlsClientTests()
    {
        _tempDir = Path.Combine(Path.GetTempPath(), $"webfront-mtls-tests-{Guid.NewGuid():N}");
        Directory.CreateDirectory(_tempDir);
    }

    public void Dispose()
    {
        if (Directory.Exists(_tempDir))
        {
            Directory.Delete(_tempDir, recursive: true);
        }
    }

    [Fact]
    public async Task ExecuteAsync_Authorized200LoginAnd200KvV2Read_ReturnsPassWithWindowsStoreSourceAndRedactsToken()
    {
        var caPath = CreateRootCaFile("CN=Local-Test-Root-CA", "root-ca.crt");
        const string fakeToken = "hvs.CAESIFakeSecretTokenValue123456";

        var capturedRequests = new List<(HttpMethod Method, string Path, string? TokenHeader, string? Body)>();

        var client = new VaultDirectMtlsClient(
            new StubClientCertificateLoader(_tempDir, "CN=webfront-net10.iis.local"),
            handlerFactory: (cert, _, _) =>
            {
                Assert.NotNull(cert);
                return new StubHttpMessageHandler(async (req, ct) =>
                {
                    var body = req.Content is null ? null : await req.Content.ReadAsStringAsync(ct);
                    var token = req.Headers.TryGetValues("X-Vault-Token", out var values) ? values.FirstOrDefault() : null;
                    capturedRequests.Add((req.Method, req.RequestUri!.AbsolutePath, token, body));

                    if (req.RequestUri.AbsolutePath == "/v1/auth/cert/login")
                    {
                        return JsonResponse(HttpStatusCode.OK, $$"""
                            {
                              "auth": {
                                "client_token": "{{fakeToken}}",
                                "policies": ["default", "webfront-net10-read"]
                              }
                            }
                            """);
                    }

                    if (req.RequestUri.AbsolutePath == "/v1/secret/data/webfront-net10")
                    {
                        Assert.Equal(fakeToken, token);
                        return JsonResponse(HttpStatusCode.OK, """
                            {
                              "data": {
                                "data": {
                                  "VaultSecretMessage": "Secret from HashiCorp Vault 1.21.4 (mTLS Auth Passed!)",
                                  "SecretSource": "HashiCorp Vault 1.21.4 KV v2"
                                },
                                "metadata": { "version": 1 }
                              }
                            }
                            """);
                    }

                    return JsonResponse(HttpStatusCode.NotFound, """{"errors":["not found"]}""");
                });
            });

        var options = CreateOptions(caPath);

        var result = await client.ExecuteAsync(options, VaultDirectTestMode.Authorized);

        Assert.Equal(VaultAuthStatus.Pass, result.Status);
        Assert.Equal("WindowsStore", result.CertSource);
        Assert.True(result.DirectVaultApiCalled);
        Assert.Equal("Secret from HashiCorp Vault 1.21.4 (mTLS Auth Passed!)", result.SecretMessage);
        Assert.Equal("HashiCorp Vault 1.21.4 KV v2", result.SecretSource);
        Assert.Null(result.ErrorSummary);

        Assert.Equal(2, capturedRequests.Count);
        Assert.Equal(HttpMethod.Post, capturedRequests[0].Method);
        Assert.Equal("/v1/auth/cert/login", capturedRequests[0].Path);
        Assert.Contains("webfront-net10", capturedRequests[0].Body);

        var allTraceText = string.Join("\n", result.Steps.Select(s => $"{s.StepName}:{s.Status}:{s.Detail}"));
        Assert.DoesNotContain(fakeToken, allTraceText, StringComparison.Ordinal);
    }

    [Theory]
    [InlineData(HttpStatusCode.Forbidden)]
    [InlineData(HttpStatusCode.BadRequest)]
    public async Task ExecuteAsync_UnauthorizedLogin403Or400_ReturnsFailWithEmptySecretAndWindowsStoreSource(HttpStatusCode statusCode)
    {
        var caPath = CreateRootCaFile("CN=Local-Test-Root-CA", "root-ca.crt");

        var client = new VaultDirectMtlsClient(
            new StubClientCertificateLoader(_tempDir, "CN=unauthorized-service.iis.local"),
            handlerFactory: (_, _, _) => new StubHttpMessageHandler((_, _) =>
                Task.FromResult(JsonResponse(statusCode, """{"errors":["invalid certificate or no matching role"]}"""))));

        var options = CreateOptions(caPath);

        var result = await client.ExecuteAsync(options, VaultDirectTestMode.Unauthorized);

        Assert.Equal(VaultAuthStatus.Fail, result.Status);
        Assert.Equal("WindowsStore", result.CertSource);
        Assert.Equal(string.Empty, result.SecretMessage);
        Assert.Equal(string.Empty, result.SecretSource);
        Assert.True(result.DirectVaultApiCalled);
        Assert.NotNull(result.ErrorSummary);
        Assert.Contains(((int)statusCode).ToString(), result.ErrorSummary, StringComparison.Ordinal);
        Assert.Contains(result.Steps, s => s.StepName == "mTLS Auth Login" && s.Status == "Fail");
    }

    [Fact]
    public async Task ExecuteAsync_NoCertMode_PassesNullCertificateAndReportsNoneCertSource()
    {
        var caPath = CreateRootCaFile("CN=Local-Test-Root-CA", "root-ca.crt");
        X509Certificate2? seenCert = null;

        var client = new VaultDirectMtlsClient(
            new StubClientCertificateLoader(_tempDir, "CN=webfront-net10.iis.local"),
            handlerFactory: (cert, _, _) =>
            {
                seenCert = cert;
                return new StubHttpMessageHandler((_, _) =>
                    Task.FromResult(JsonResponse(HttpStatusCode.BadRequest, """{"errors":["client certificate must be supplied"]}""")));
            });

        var options = CreateOptions(caPath);

        var result = await client.ExecuteAsync(options, VaultDirectTestMode.NoCert);

        Assert.Null(seenCert);
        Assert.Equal("None", result.CertSource);
        Assert.Equal(VaultAuthStatus.Fail, result.Status);
        Assert.Contains(result.Steps, s => s.StepName == "Client Certificate Load" && s.Status == "Skipped");
    }

    [Fact]
    public async Task ExecuteAsync_MissingClientCert_ReturnsFailWithEmptySecretWithoutCallingVault()
    {
        var caPath = CreateRootCaFile("CN=Local-Test-Root-CA", "root-ca.crt");
        var handlerInvoked = false;

        var client = new VaultDirectMtlsClient(
            new ClientCertificateLoader(_tempDir),
            handlerFactory: (_, _, _) => new StubHttpMessageHandler((_, _) =>
            {
                handlerInvoked = true;
                return Task.FromResult(JsonResponse(HttpStatusCode.OK, "{}"));
            }));

        var options = CreateOptions(caPath);
        options.CertStoreLocation = "CurrentUser";
        options.CertThumbprint = "00112233445566778899AABBCCDDEEFF00112233";

        var result = await client.ExecuteAsync(options, VaultDirectTestMode.Authorized);

        Assert.False(handlerInvoked);
        Assert.False(result.DirectVaultApiCalled);
        Assert.Equal(VaultAuthStatus.Fail, result.Status);
        Assert.Equal("WindowsStore", result.CertSource);
        Assert.Equal(string.Empty, result.SecretMessage);
        Assert.Contains(result.Steps, s => s.StepName == "Client Certificate Load" && s.Status == "Fail");
    }

    [Fact]
    public async Task ExecuteAsync_NetworkOrTlsException_ReturnsFailSafelyWithEmptySecret()
    {
        var caPath = CreateRootCaFile("CN=Local-Test-Root-CA", "root-ca.crt");

        var client = new VaultDirectMtlsClient(
            new StubClientCertificateLoader(_tempDir, "CN=webfront-net10.iis.local"),
            handlerFactory: (_, _, _) => new StubHttpMessageHandler((_, _) =>
                throw new HttpRequestException(
                    "TLS connection failed",
                    new AuthenticationException("The remote certificate is invalid."))));

        var options = CreateOptions(caPath);

        var result = await client.ExecuteAsync(options, VaultDirectTestMode.Authorized);

        Assert.Equal(VaultAuthStatus.Fail, result.Status);
        Assert.Equal(string.Empty, result.SecretMessage);
        Assert.True(result.DirectVaultApiCalled);
        Assert.NotNull(result.ErrorSummary);
        Assert.Contains("Authentication", result.ErrorSummary, StringComparison.OrdinalIgnoreCase);
    }

    [Fact]
    public async Task ExecuteAsync_KvReadExceptionContainingToken_RedactsToken()
    {
        var caPath = CreateRootCaFile("CN=Local-Test-Root-CA", "root-ca.crt");
        const string fakeToken = "hvs.CAESILeakedTokenAttempt987654";

        var client = new VaultDirectMtlsClient(
            new StubClientCertificateLoader(_tempDir, "CN=webfront-net10.iis.local"),
            handlerFactory: (_, _, _) => new StubHttpMessageHandler((req, _) =>
            {
                if (req.RequestUri!.AbsolutePath == "/v1/auth/cert/login")
                {
                    return Task.FromResult(JsonResponse(HttpStatusCode.OK, $$"""
                        {
                          "auth": {
                            "client_token": "{{fakeToken}}",
                            "policies": ["webfront-net10-read"]
                          }
                        }
                        """));
                }

                throw new HttpRequestException($"Upstream failed with token {fakeToken}");
            }));

        var result = await client.ExecuteAsync(CreateOptions(caPath), VaultDirectTestMode.Authorized);

        Assert.Equal(VaultAuthStatus.Fail, result.Status);
        Assert.NotNull(result.ErrorSummary);
        Assert.DoesNotContain(fakeToken, result.ErrorSummary, StringComparison.Ordinal);
        Assert.Contains("[REDACTED]", result.ErrorSummary, StringComparison.Ordinal);
    }

    [Fact]
    public void ValidateServerCertificateWithPinning_MatchesPinnedRootCaAndRejectsUntrustedCa()
    {
        using var pinnedRootKey = RSA.Create(2048);
        var rootReq = new CertificateRequest("CN=Pinned-Root-CA", pinnedRootKey, HashAlgorithmName.SHA256, RSASignaturePadding.Pkcs1);
        rootReq.CertificateExtensions.Add(new X509BasicConstraintsExtension(true, false, 0, true));
        rootReq.CertificateExtensions.Add(new X509KeyUsageExtension(X509KeyUsageFlags.KeyCertSign | X509KeyUsageFlags.CrlSign, true));
        using var pinnedRoot = rootReq.CreateSelfSigned(DateTimeOffset.UtcNow.AddDays(-1), DateTimeOffset.UtcNow.AddDays(30));

        using var leafKey = RSA.Create(2048);
        var leafReq = new CertificateRequest("CN=localhost", leafKey, HashAlgorithmName.SHA256, RSASignaturePadding.Pkcs1);
        leafReq.CertificateExtensions.Add(new X509BasicConstraintsExtension(false, false, 0, true));
        using var leafSignedByPinned = leafReq.Create(
            pinnedRoot,
            DateTimeOffset.UtcNow.AddDays(-1),
            DateTimeOffset.UtcNow.AddDays(10),
            Guid.NewGuid().ToByteArray());

        using var otherRootKey = RSA.Create(2048);
        var otherRootReq = new CertificateRequest("CN=Other-Untrusted-CA", otherRootKey, HashAlgorithmName.SHA256, RSASignaturePadding.Pkcs1);
        otherRootReq.CertificateExtensions.Add(new X509BasicConstraintsExtension(true, false, 0, true));
        using var otherRoot = otherRootReq.CreateSelfSigned(DateTimeOffset.UtcNow.AddDays(-1), DateTimeOffset.UtcNow.AddDays(30));

        var valid = VaultDirectMtlsClient.ValidateServerCertificateWithPinning(
            leafSignedByPinned,
            SslPolicyErrors.RemoteCertificateChainErrors,
            pinnedRoot,
            out var validDetail);

        Assert.True(valid, validDetail);

        var invalid = VaultDirectMtlsClient.ValidateServerCertificateWithPinning(
            leafSignedByPinned,
            SslPolicyErrors.RemoteCertificateChainErrors,
            otherRoot,
            out var invalidDetail);

        Assert.False(invalid);
        Assert.Contains("CA pinning", invalidDetail, StringComparison.OrdinalIgnoreCase);
    }

    private static VaultOptions CreateOptions(string caPath) => new()
    {
        Mode = VaultModes.DirectMtls,
        Address = "https://localhost:8200",
        KvMount = "secret",
        SecretPath = "webfront-net10",
        AuthCertMount = "auth/cert",
        AuthCertRole = "webfront-net10",
        CertStoreLocation = "LocalMachine",
        CertStoreName = "My",
        CertSubjectName = "webfront-net10.iis.local",
        UnauthorizedCertSubjectName = "unauthorized-service.iis.local",
        CaCertPath = caPath,
        TimeoutSeconds = 5
    };

    private string CreateRootCaFile(string subjectName, string fileName)
    {
        using var rsa = RSA.Create(2048);
        var request = new CertificateRequest(subjectName, rsa, HashAlgorithmName.SHA256, RSASignaturePadding.Pkcs1);
        request.CertificateExtensions.Add(new X509BasicConstraintsExtension(true, false, 0, true));
        using var cert = request.CreateSelfSigned(DateTimeOffset.UtcNow.AddDays(-1), DateTimeOffset.UtcNow.AddDays(30));
        var path = Path.Combine(_tempDir, fileName);
        File.WriteAllText(path, cert.ExportCertificatePem());
        return path;
    }

    private static HttpResponseMessage JsonResponse(HttpStatusCode statusCode, string json) =>
        new(statusCode)
        {
            Content = new StringContent(json, Encoding.UTF8, "application/json")
        };

    private sealed class StubClientCertificateLoader : IClientCertificateLoader
    {
        private readonly ClientCertificateLoader _inner;
        private readonly string _subjectName;

        public StubClientCertificateLoader(string contentRootPath, string subjectName)
        {
            _inner = new ClientCertificateLoader(contentRootPath);
            _subjectName = subjectName;
        }

        public string ResolvePath(string path) => _inner.ResolvePath(path);

        public CertificateLoadResult LoadClientCertificate(
            VaultOptions options,
            VaultDirectTestMode testMode = VaultDirectTestMode.Authorized)
        {
            if (testMode == VaultDirectTestMode.NoCert)
            {
                return _inner.LoadClientCertificate(options, testMode);
            }

            return LoadFromWindowsStore(null, _subjectName, options.CertStoreLocation, options.CertStoreName);
        }

        public CertificateLoadResult LoadFromWindowsStore(
            string? thumbprint,
            string? subjectName,
            string storeLocation,
            string storeName)
        {
            using var rsa = RSA.Create(2048);
            var req = new CertificateRequest(subjectName ?? _subjectName, rsa, HashAlgorithmName.SHA256, RSASignaturePadding.Pkcs1);
            using var ephemeral = req.CreateSelfSigned(DateTimeOffset.UtcNow.AddDays(-1), DateTimeOffset.UtcNow.AddDays(30));
            var cert = X509CertificateLoader.LoadPkcs12(ephemeral.Export(X509ContentType.Pkcs12), password: null);

            return new CertificateLoadResult(
                success: true,
                certificate: cert,
                step: new DiagnosticTraceStep(
                    "Client Certificate Load",
                    "Pass",
                    1,
                    $"Loaded stub Windows Store cert (Subject='{cert.Subject}', HasPrivateKey=True).",
                    DateTimeOffset.UtcNow));
        }

        public CertificateLoadResult LoadRootCaCertificate(string caCertPath) => _inner.LoadRootCaCertificate(caCertPath);
    }

    private sealed class StubHttpMessageHandler : HttpMessageHandler
    {
        private readonly Func<HttpRequestMessage, CancellationToken, Task<HttpResponseMessage>> _handler;

        public StubHttpMessageHandler(Func<HttpRequestMessage, CancellationToken, Task<HttpResponseMessage>> handler)
        {
            _handler = handler;
        }

        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken)
            => _handler(request, cancellationToken);
    }
}
