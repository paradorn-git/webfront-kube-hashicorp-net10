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
    private const string PfxPassword = "super-secret-pfx-pass";
    private const string UnauthPfxPassword = "super-secret-unauth-pass";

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
    public async Task ExecuteAsync_Authorized200LoginAnd200KvV2Read_ReturnsPassAndRedactsTokenAndPassword()
    {
        var pfxPath = CreateSelfSignedPfx("CN=webfront-net10.iis.local", PfxPassword, "client.pfx");
        var caPath = CreateRootCaFile("CN=Local-Test-Root-CA", "root-ca.crt");
        const string fakeToken = "hvs.CAESIFakeSecretTokenValue123456";

        var capturedRequests = new List<(HttpMethod Method, string Path, string? TokenHeader, string? Body)>();

        var client = new VaultDirectMtlsClient(
            new ClientCertificateLoader(_tempDir),
            handlerFactory: (_, _, _) => new StubHttpMessageHandler(async (req, ct) =>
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
            }));

        var options = CreateOptions(pfxPath, pfxPath, caPath);

        var result = await client.ExecuteAsync(options, VaultDirectTestMode.Authorized);

        Assert.Equal(VaultAuthStatus.Pass, result.Status);
        Assert.Equal(VaultDirectMtlsClient.Pkcs12FileCertSource, result.CertSource);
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
        Assert.DoesNotContain(PfxPassword, allTraceText, StringComparison.Ordinal);
    }

    [Theory]
    [InlineData(HttpStatusCode.Forbidden)]
    [InlineData(HttpStatusCode.BadRequest)]
    public async Task ExecuteAsync_UnauthorizedLogin403Or400_ReturnsFailWithEmptySecretAndRedactsPasswords(HttpStatusCode statusCode)
    {
        var authPfx = CreateSelfSignedPfx("CN=webfront-net10.iis.local", PfxPassword, "auth.pfx");
        var unauthPfx = CreateSelfSignedPfx("CN=unauthorized-service.iis.local", UnauthPfxPassword, "unauth.pfx");
        var caPath = CreateRootCaFile("CN=Local-Test-Root-CA", "root-ca.crt");

        var client = new VaultDirectMtlsClient(
            new ClientCertificateLoader(_tempDir),
            handlerFactory: (_, _, _) => new StubHttpMessageHandler((_, _) =>
                Task.FromResult(JsonResponse(
                    statusCode,
                    $$"""{"errors":["invalid certificate using {{PfxPassword}} and {{UnauthPfxPassword}}"]}"""))));

        var options = CreateOptions(authPfx, unauthPfx, caPath);

        var result = await client.ExecuteAsync(options, VaultDirectTestMode.Unauthorized);

        Assert.Equal(VaultAuthStatus.Fail, result.Status);
        Assert.Equal(VaultDirectMtlsClient.Pkcs12FileCertSource, result.CertSource);
        Assert.Equal(string.Empty, result.SecretMessage);
        Assert.Equal(string.Empty, result.SecretSource);
        Assert.True(result.DirectVaultApiCalled);
        Assert.NotNull(result.ErrorSummary);
        Assert.Contains(((int)statusCode).ToString(), result.ErrorSummary, StringComparison.Ordinal);
        Assert.Contains("[REDACTED]", result.ErrorSummary, StringComparison.Ordinal);
        Assert.DoesNotContain(PfxPassword, result.ErrorSummary, StringComparison.Ordinal);
        Assert.DoesNotContain(UnauthPfxPassword, result.ErrorSummary, StringComparison.Ordinal);
        Assert.Contains(result.Steps, s => s.StepName == "mTLS Auth Login" && s.Status == "Fail");
    }

    [Fact]
    public async Task ExecuteAsync_NoCertMode_SkipsClientCertAndUsesNoneCertSource()
    {
        var caPath = CreateRootCaFile("CN=Local-Test-Root-CA", "root-ca.crt");
        X509Certificate2? seenClientCert = null;

        var client = new VaultDirectMtlsClient(
            new ClientCertificateLoader(_tempDir),
            handlerFactory: (clientCert, _, _) =>
            {
                seenClientCert = clientCert;
                return new StubHttpMessageHandler((_, _) =>
                    Task.FromResult(JsonResponse(HttpStatusCode.BadRequest, """{"errors":["client certificate must be supplied"]}""")));
            });

        var options = CreateOptions("missing.pfx", "missing-unauth.pfx", caPath);

        var result = await client.ExecuteAsync(options, VaultDirectTestMode.NoCert);

        Assert.Null(seenClientCert);
        Assert.Equal("None", result.CertSource);
        Assert.Equal(VaultAuthStatus.Fail, result.Status);
        Assert.True(result.DirectVaultApiCalled);
        Assert.Contains(result.Steps, s => s.StepName == "Client Certificate Load" && s.Status == "Skipped");
        Assert.Contains(result.Steps, s => s.StepName == "mTLS Auth Login" && s.Status == "Fail");
    }

    [Fact]
    public async Task ExecuteAsync_KvV2ErrorResponse_ReturnsFailAndRedactsTokenAndPasswords()
    {
        var pfxPath = CreateSelfSignedPfx("CN=webfront-net10.iis.local", PfxPassword, "client.pfx");
        var caPath = CreateRootCaFile("CN=Local-Test-Root-CA", "root-ca.crt");
        const string fakeToken = "mock-vault-client-token-kv-err-999";

        var client = new VaultDirectMtlsClient(
            new ClientCertificateLoader(_tempDir),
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

                return Task.FromResult(JsonResponse(
                    HttpStatusCode.Forbidden,
                    $$"""{"errors":["permission denied for token {{fakeToken}} pw={{PfxPassword}}"]}"""));
            }));

        var options = CreateOptions(pfxPath, pfxPath, caPath);

        var result = await client.ExecuteAsync(options, VaultDirectTestMode.Authorized);

        Assert.Equal(VaultAuthStatus.Fail, result.Status);
        Assert.Equal(string.Empty, result.SecretMessage);
        Assert.NotNull(result.ErrorSummary);
        Assert.Contains("403", result.ErrorSummary, StringComparison.Ordinal);
        Assert.Contains("[REDACTED]", result.ErrorSummary, StringComparison.Ordinal);
        Assert.DoesNotContain(fakeToken, result.ErrorSummary, StringComparison.Ordinal);
        Assert.DoesNotContain(PfxPassword, result.ErrorSummary, StringComparison.Ordinal);

        var allTraceText = string.Join("\n", result.Steps.Select(s => s.Detail));
        Assert.DoesNotContain(fakeToken, allTraceText, StringComparison.Ordinal);
        Assert.DoesNotContain(PfxPassword, allTraceText, StringComparison.Ordinal);
    }

    [Fact]
    public async Task ExecuteAsync_KvV2Exception_RedactsTokenAndPasswordsInTraceAndErrorSummary()
    {
        var pfxPath = CreateSelfSignedPfx("CN=webfront-net10.iis.local", PfxPassword, "client.pfx");
        var caPath = CreateRootCaFile("CN=Local-Test-Root-CA", "root-ca.crt");
        const string fakeToken = "mock-vault-client-token-kv-ex-777";

        var client = new VaultDirectMtlsClient(
            new ClientCertificateLoader(_tempDir),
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

                throw new HttpRequestException($"KV failed with token={fakeToken} and pfx={PfxPassword} and unauth={UnauthPfxPassword}");
            }));

        var options = CreateOptions(pfxPath, pfxPath, caPath);

        var result = await client.ExecuteAsync(options, VaultDirectTestMode.Authorized);

        Assert.Equal(VaultAuthStatus.Fail, result.Status);
        Assert.NotNull(result.ErrorSummary);
        Assert.Contains("[REDACTED]", result.ErrorSummary, StringComparison.Ordinal);
        Assert.DoesNotContain(fakeToken, result.ErrorSummary, StringComparison.Ordinal);
        Assert.DoesNotContain(PfxPassword, result.ErrorSummary, StringComparison.Ordinal);
        Assert.DoesNotContain(UnauthPfxPassword, result.ErrorSummary, StringComparison.Ordinal);

        var allTraceText = string.Join("\n", result.Steps.Select(s => s.Detail));
        Assert.DoesNotContain(fakeToken, allTraceText, StringComparison.Ordinal);
        Assert.DoesNotContain(PfxPassword, allTraceText, StringComparison.Ordinal);
        Assert.DoesNotContain(UnauthPfxPassword, allTraceText, StringComparison.Ordinal);
    }

    [Fact]
    public async Task ExecuteAsync_LoginInvalidJson_RedactsPasswordsInTraceAndErrorSummary()
    {
        var pfxPath = CreateSelfSignedPfx("CN=webfront-net10.iis.local", PfxPassword, "client.pfx");
        var caPath = CreateRootCaFile("CN=Local-Test-Root-CA", "root-ca.crt");

        var client = new VaultDirectMtlsClient(
            new ClientCertificateLoader(_tempDir),
            handlerFactory: (_, _, _) => new StubHttpMessageHandler((_, _) =>
                Task.FromResult(JsonResponse(HttpStatusCode.OK, "{not-valid-json"))));

        var options = CreateOptions(pfxPath, pfxPath, caPath);

        var result = await client.ExecuteAsync(options, VaultDirectTestMode.Authorized);

        Assert.Equal(VaultAuthStatus.Fail, result.Status);
        Assert.NotNull(result.ErrorSummary);
        Assert.Contains("invalid", result.ErrorSummary, StringComparison.OrdinalIgnoreCase);
        Assert.DoesNotContain(PfxPassword, result.ErrorSummary, StringComparison.Ordinal);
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

        var options = CreateOptions("missing.pfx", "missing-unauth.pfx", caPath);

        var result = await client.ExecuteAsync(options, VaultDirectTestMode.Authorized);

        Assert.False(handlerInvoked);
        Assert.False(result.DirectVaultApiCalled);
        Assert.Equal(VaultAuthStatus.Fail, result.Status);
        Assert.Equal(string.Empty, result.SecretMessage);
        Assert.Contains(result.Steps, s => s.StepName == "Client Certificate Load" && s.Status == "Fail");
    }

    [Fact]
    public async Task ExecuteAsync_NetworkOrTlsException_ReturnsFailSafelyAndRedactsPasswords()
    {
        var pfxPath = CreateSelfSignedPfx("CN=webfront-net10.iis.local", PfxPassword, "client.pfx");
        var caPath = CreateRootCaFile("CN=Local-Test-Root-CA", "root-ca.crt");

        var client = new VaultDirectMtlsClient(
            new ClientCertificateLoader(_tempDir),
            handlerFactory: (_, _, _) => new StubHttpMessageHandler((_, _) =>
                throw new HttpRequestException(
                    $"TLS connection failed ({PfxPassword})",
                    new AuthenticationException("The remote certificate is invalid."))));

        var options = CreateOptions(pfxPath, pfxPath, caPath);

        var result = await client.ExecuteAsync(options, VaultDirectTestMode.Authorized);

        Assert.Equal(VaultAuthStatus.Fail, result.Status);
        Assert.Equal(string.Empty, result.SecretMessage);
        Assert.True(result.DirectVaultApiCalled);
        Assert.NotNull(result.ErrorSummary);
        Assert.Contains("Authentication", result.ErrorSummary, StringComparison.OrdinalIgnoreCase);
        Assert.Contains("[REDACTED]", result.ErrorSummary, StringComparison.Ordinal);
        Assert.DoesNotContain(PfxPassword, result.ErrorSummary, StringComparison.Ordinal);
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

    private static VaultOptions CreateOptions(string clientPfx, string unauthPfx, string caPath) => new()
    {
        Mode = VaultModes.DirectMtls,
        Address = "https://localhost:8200",
        KvMount = "secret",
        SecretPath = "webfront-net10",
        AuthCertMount = "auth/cert",
        AuthCertRole = "webfront-net10",
        ClientPfxPath = clientPfx,
        ClientPfxPassword = PfxPassword,
        UnauthorizedPfxPath = unauthPfx,
        UnauthorizedPfxPassword = UnauthPfxPassword,
        CaCertPath = caPath,
        TimeoutSeconds = 5
    };

    private string CreateSelfSignedPfx(string subjectName, string password, string fileName)
    {
        using var rsa = RSA.Create(2048);
        var request = new CertificateRequest(subjectName, rsa, HashAlgorithmName.SHA256, RSASignaturePadding.Pkcs1);
        using var cert = request.CreateSelfSigned(DateTimeOffset.UtcNow.AddDays(-1), DateTimeOffset.UtcNow.AddDays(30));
        var path = Path.Combine(_tempDir, fileName);
        File.WriteAllBytes(path, cert.Export(X509ContentType.Pkcs12, password));
        return path;
    }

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
