using System.Net;
using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;
using System.Text;
using System.Text.Json;
using Microsoft.Extensions.Configuration;
using Webfront.Net10.Configuration;
using Webfront.Net10.Models;
using Webfront.Net10.Options;
using Webfront.Net10.Services;

namespace Webfront.Net10.Tests;

public sealed class VaultKubernetesAuthClientTests : IDisposable
{
    private readonly string _tempDir;

    public VaultKubernetesAuthClientTests()
    {
        _tempDir = Path.Combine(Path.GetTempPath(), $"webfront-k8s-tests-{Guid.NewGuid():N}");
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
    public async Task ExecuteAsync_ValidJwtLoginAndKvV2Read_ReturnsPassWithExpectedStepsAndSubject()
    {
        const string subject = "system:serviceaccount:webfront:webfront-net10-sa";
        var jwt = CreateSampleJwt(subject);
        var tokenPath = WriteTokenFile("authorized.jwt", jwt);
        var caPath = CreateRootCaFile("CN=Local-Test-Root-CA", "root-ca.crt");
        const string fakeVaultToken = "hvs.CAESIFakeK8sVaultToken123456";

        var capturedRequests = new List<(HttpMethod Method, string Path, string? TokenHeader, string? Body)>();

        var client = new VaultKubernetesAuthClient(
            new ClientCertificateLoader(_tempDir),
            _tempDir,
            handlerFactory: (_, _) => new StubHttpMessageHandler(async (req, ct) =>
            {
                var body = req.Content is null ? null : await req.Content.ReadAsStringAsync(ct);
                var token = req.Headers.TryGetValues("X-Vault-Token", out var values) ? values.FirstOrDefault() : null;
                capturedRequests.Add((req.Method, req.RequestUri!.AbsolutePath, token, body));

                if (req.RequestUri.AbsolutePath == "/v1/auth/kubernetes/login")
                {
                    using var doc = JsonDocument.Parse(body!);
                    Assert.Equal("webfront-net10-k8s", doc.RootElement.GetProperty("role").GetString());
                    Assert.Equal(jwt, doc.RootElement.GetProperty("jwt").GetString());

                    return JsonResponse(HttpStatusCode.OK, $$"""
                        {
                          "auth": {
                            "client_token": "{{fakeVaultToken}}",
                            "policies": ["default", "webfront-net10-read"]
                          }
                        }
                        """);
                }

                if (req.RequestUri.AbsolutePath == "/v1/secret/data/webfront-net10")
                {
                    Assert.Equal(fakeVaultToken, token);
                    return JsonResponse(HttpStatusCode.OK, """
                        {
                          "data": {
                            "data": {
                              "VaultSecretMessage": "Secret from HashiCorp Vault 1.21.4 (Kubernetes Auth Passed!)",
                              "SecretSource": "HashiCorp Vault 1.21.4 KV v2"
                            },
                            "metadata": { "version": 1 }
                          }
                        }
                        """);
                }

                return JsonResponse(HttpStatusCode.NotFound, """{"errors":["not found"]}""");
            }));

        var options = CreateOptions(tokenPath, tokenPath, caPath);

        var result = await client.ExecuteAsync(options, VaultKubernetesTestMode.Authorized);

        Assert.Equal(VaultAuthStatus.Pass, result.Status);
        Assert.Equal(VaultModes.KubernetesAuth, result.Mode);
        Assert.Equal("KubernetesServiceAccount", result.CertSource);
        Assert.True(result.DirectVaultApiCalled);
        Assert.Equal("Secret from HashiCorp Vault 1.21.4 (Kubernetes Auth Passed!)", result.SecretMessage);
        Assert.Equal("HashiCorp Vault 1.21.4 KV v2", result.SecretSource);
        Assert.Null(result.ErrorSummary);

        Assert.Equal(2, capturedRequests.Count);
        Assert.Equal(HttpMethod.Post, capturedRequests[0].Method);
        Assert.Equal("/v1/auth/kubernetes/login", capturedRequests[0].Path);
        Assert.Equal(HttpMethod.Get, capturedRequests[1].Method);
        Assert.Equal("/v1/secret/data/webfront-net10", capturedRequests[1].Path);

        Assert.Contains(result.Steps, s => s.StepName == "ServiceAccount Token Load" && s.Status == "Pass" && s.Detail.Contains(subject, StringComparison.Ordinal));
        Assert.Contains(result.Steps, s => s.StepName == "Root CA Load" && s.Status == "Pass");
        Assert.Contains(result.Steps, s => s.StepName == "CA Pinning");
        Assert.Contains(result.Steps, s => s.StepName == "Kubernetes Auth Login" && s.Status == "Pass");
        Assert.Contains(result.Steps, s => s.StepName == "KV v2 Secret Read" && s.Status == "Pass");
        Assert.Contains(result.Steps, s => s.StepName == "Result / Fallback" && s.Status == "Pass");
    }

    [Theory]
    [InlineData(HttpStatusCode.BadRequest)]
    [InlineData(HttpStatusCode.Forbidden)]
    public async Task ExecuteAsync_UnauthorizedServiceAccountHttp400Or403_ReturnsFailWithEmptySecret(HttpStatusCode statusCode)
    {
        var authJwt = CreateSampleJwt("system:serviceaccount:webfront:webfront-net10-sa");
        var unauthJwt = CreateSampleJwt("system:serviceaccount:other:unauthorized-sa");
        var authPath = WriteTokenFile("authorized.jwt", authJwt);
        var unauthPath = WriteTokenFile("unauthorized.jwt", unauthJwt);
        var caPath = CreateRootCaFile("CN=Local-Test-Root-CA", "root-ca.crt");

        string? postedJwt = null;
        var client = new VaultKubernetesAuthClient(
            new ClientCertificateLoader(_tempDir),
            _tempDir,
            handlerFactory: (_, _) => new StubHttpMessageHandler(async (req, ct) =>
            {
                var body = await req.Content!.ReadAsStringAsync(ct);
                using var doc = JsonDocument.Parse(body);
                postedJwt = doc.RootElement.GetProperty("jwt").GetString();
                return JsonResponse(statusCode, """{"errors":["permission denied"]}""");
            }));

        var options = CreateOptions(authPath, unauthPath, caPath);

        var result = await client.ExecuteAsync(options, VaultKubernetesTestMode.Unauthorized);

        Assert.Equal(unauthJwt, postedJwt);
        Assert.Equal(VaultAuthStatus.Fail, result.Status);
        Assert.Equal(VaultModes.KubernetesAuth, result.Mode);
        Assert.Equal("KubernetesServiceAccount", result.CertSource);
        Assert.Equal(string.Empty, result.SecretMessage);
        Assert.Equal(string.Empty, result.SecretSource);
        Assert.True(result.DirectVaultApiCalled);
        Assert.NotNull(result.ErrorSummary);
        Assert.Contains(((int)statusCode).ToString(), result.ErrorSummary, StringComparison.Ordinal);
        Assert.Contains(result.Steps, s => s.StepName == "ServiceAccount Token Load" && s.Status == "Pass" && s.Detail.Contains("unauthorized-sa", StringComparison.Ordinal));
        Assert.Contains(result.Steps, s => s.StepName == "Kubernetes Auth Login" && s.Status == "Fail");
        Assert.Contains(result.Steps, s => s.StepName == "Result / Fallback" && s.Status == "Fail");
    }

    [Fact]
    public async Task ExecuteAsync_MissingTokenFile_ReturnsFailWithoutCallingVault()
    {
        var caPath = CreateRootCaFile("CN=Local-Test-Root-CA", "root-ca.crt");
        var handlerInvoked = false;

        var client = new VaultKubernetesAuthClient(
            new ClientCertificateLoader(_tempDir),
            _tempDir,
            handlerFactory: (_, _) => new StubHttpMessageHandler((_, _) =>
            {
                handlerInvoked = true;
                return Task.FromResult(JsonResponse(HttpStatusCode.OK, "{}"));
            }));

        var options = CreateOptions("missing.jwt", "missing-unauth.jwt", caPath);

        var authorizedMissingResult = await client.ExecuteAsync(options, VaultKubernetesTestMode.Authorized);
        var missingModeResult = await client.ExecuteAsync(options, VaultKubernetesTestMode.MissingToken);

        Assert.False(handlerInvoked);

        foreach (var result in new[] { authorizedMissingResult, missingModeResult })
        {
            Assert.False(result.DirectVaultApiCalled);
            Assert.Equal(VaultAuthStatus.Fail, result.Status);
            Assert.Equal(VaultModes.KubernetesAuth, result.Mode);
            Assert.Equal("KubernetesServiceAccount", result.CertSource);
            Assert.Equal(string.Empty, result.SecretMessage);
            Assert.Contains(result.Steps, s => s.StepName == "ServiceAccount Token Load" && s.Status == "Fail");
            Assert.Contains(result.Steps, s => s.StepName == "Result / Fallback" && s.Status == "Fail");
        }
    }

    [Fact]
    public async Task ExecuteAsync_InvalidVaultUri_ReturnsFailSafelyWithEmptySecret()
    {
        var tokenPath = WriteTokenFile("authorized.jwt", CreateSampleJwt("system:serviceaccount:webfront:webfront-net10-sa"));
        var client = new VaultKubernetesAuthClient(new ClientCertificateLoader(_tempDir), _tempDir);
        var options = CreateOptions(tokenPath, tokenPath, "missing-ca.crt");
        options.Address = "not-a-valid-uri";

        var result = await client.ExecuteAsync(options, VaultKubernetesTestMode.Authorized);

        Assert.Equal(VaultAuthStatus.Fail, result.Status);
        Assert.Equal(VaultModes.KubernetesAuth, result.Mode);
        Assert.Equal("KubernetesServiceAccount", result.CertSource);
        Assert.Equal(string.Empty, result.SecretMessage);
        Assert.False(result.DirectVaultApiCalled);
        Assert.Contains(result.Steps, s => s.StepName == "Configuration Validation" && s.Status == "Fail");
    }

    [Fact]
    public async Task ExecuteAsync_RedactsRawJwtAndVaultClientTokenInAllTraceStepsAndErrors()
    {
        var jwt = CreateSampleJwt("system:serviceaccount:webfront:webfront-net10-sa");
        var tokenPath = WriteTokenFile("authorized.jwt", jwt);
        const string fakeVaultToken = "hvs.CAESIRedactedSecretToken999";

        // Case 1: Login succeeds, KV read fails while echoing both tokens in error payload
        var kvFailClient = new VaultKubernetesAuthClient(
            new ClientCertificateLoader(_tempDir),
            _tempDir,
            handlerFactory: (_, _) => new StubHttpMessageHandler((req, _) =>
            {
                if (req.RequestUri!.AbsolutePath == "/v1/auth/kubernetes/login")
                {
                    return Task.FromResult(JsonResponse(HttpStatusCode.OK, $$"""
                        {
                          "auth": {
                            "client_token": "{{fakeVaultToken}}",
                            "policies": ["default"]
                          }
                        }
                        """));
                }

                return Task.FromResult(JsonResponse(
                    HttpStatusCode.Forbidden,
                    $$"""{"errors":["denied token {{fakeVaultToken}} for jwt {{jwt}}"]}"""));
            }));

        var options = CreateOptions(tokenPath, tokenPath, string.Empty);
        var kvFailResult = await kvFailClient.ExecuteAsync(options, VaultKubernetesTestMode.Authorized);

        Assert.Equal(VaultAuthStatus.Fail, kvFailResult.Status);
        var kvFailTrace = string.Join("\n", kvFailResult.Steps.Select(s => $"{s.StepName}:{s.Status}:{s.Detail}"))
            + "\n" + (kvFailResult.ErrorSummary ?? string.Empty);
        Assert.DoesNotContain(jwt, kvFailTrace, StringComparison.Ordinal);
        Assert.DoesNotContain(fakeVaultToken, kvFailTrace, StringComparison.Ordinal);
        Assert.Contains("[REDACTED]", kvFailTrace, StringComparison.Ordinal);

        // Case 2: Successful login + KV read also redacts both tokens
        var passClient = new VaultKubernetesAuthClient(
            new ClientCertificateLoader(_tempDir),
            _tempDir,
            handlerFactory: (_, _) => new StubHttpMessageHandler((req, _) =>
            {
                if (req.RequestUri!.AbsolutePath == "/v1/auth/kubernetes/login")
                {
                    return Task.FromResult(JsonResponse(HttpStatusCode.OK, $$"""
                        {
                          "auth": {
                            "client_token": "{{fakeVaultToken}}",
                            "policies": ["webfront-net10-read"]
                          }
                        }
                        """));
                }

                return Task.FromResult(JsonResponse(HttpStatusCode.OK, """
                    {
                      "data": {
                        "data": {
                          "VaultSecretMessage": "K8s Secret",
                          "SecretSource": "HashiCorp Vault KV v2"
                        }
                      }
                    }
                    """));
            }));

        var passResult = await passClient.ExecuteAsync(options, VaultKubernetesTestMode.Authorized);
        Assert.Equal(VaultAuthStatus.Pass, passResult.Status);
        var passTrace = string.Join("\n", passResult.Steps.Select(s => $"{s.StepName}:{s.Status}:{s.Detail}"));
        Assert.DoesNotContain(jwt, passTrace, StringComparison.Ordinal);
        Assert.DoesNotContain(fakeVaultToken, passTrace, StringComparison.Ordinal);
    }

    [Fact]
    public void StartupConfigurationPipeline_KubernetesAuthPassAndFailFallback_UpdatesStoreAndConfiguration()
    {
        WriteBaselineAppSettings();

        // 1. PASS via mock client
        var passStore = new StartupVaultDiagnosticStore();
        var mockPassClient = new StubKubernetesAuthClient(new VaultDiagnosticResult(
            Status: VaultAuthStatus.Pass,
            Mode: VaultModes.KubernetesAuth,
            CertSource: "KubernetesServiceAccount",
            SecretMessage: "Kubernetes Startup Secret",
            SecretSource: "HashiCorp Vault 1.21.4 KV v2",
            DirectVaultApiCalled: true,
            Steps:
            [
                new DiagnosticTraceStep("Result / Fallback", "Pass", 5, "Success", DateTimeOffset.UtcNow)
            ],
            ErrorSummary: null));

        var passBuilder = new ConfigurationBuilder()
            .SetBasePath(_tempDir)
            .AddJsonFile("appsettings.json", optional: false)
            .AddInMemoryCollection(new Dictionary<string, string?>
            {
                ["Vault:Mode"] = VaultModes.KubernetesAuth
            });

        passBuilder.ConfigureWebfrontVault(_tempDir, "Production", passStore, kubernetesAuthClient: mockPassClient);
        using var passConfig = (ConfigurationRoot)passBuilder.Build();

        var passState = passStore.GetState();
        Assert.Equal(VaultMode.KubernetesAuth, passState.Mode);
        Assert.Equal(VaultAuthStatus.Pass, passState.AuthStatus);
        Assert.Equal("KubernetesServiceAccount", passState.CertSource);
        Assert.True(passState.DirectVaultApiCalled);
        Assert.Equal("Kubernetes Startup Secret", passConfig["AppSettings:VaultSecretMessage"]);
        Assert.Equal("HashiCorp Vault 1.21.4 KV v2", passConfig["AppSettings:VaultSecretSource"]);

        // 2. FAIL fallback when token/Vault unavailable
        var failStore = new StartupVaultDiagnosticStore();
        var failBuilder = new ConfigurationBuilder()
            .SetBasePath(_tempDir)
            .AddJsonFile("appsettings.json", optional: false)
            .AddInMemoryCollection(new Dictionary<string, string?>
            {
                ["Vault:Mode"] = VaultModes.KubernetesAuth,
                ["Vault:Address"] = "https://127.0.0.1:59999",
                ["Vault:KubernetesTokenPath"] = "nonexistent.jwt",
                ["Vault:CaCertPath"] = "nonexistent-ca.crt"
            });

        failBuilder.ConfigureWebfrontVault(_tempDir, "Production", failStore);
        using var failConfig = (ConfigurationRoot)failBuilder.Build();

        var failState = failStore.GetState();
        Assert.Equal(VaultMode.KubernetesAuth, failState.Mode);
        Assert.Equal(VaultAuthStatus.Fail, failState.AuthStatus);
        Assert.Equal("KubernetesServiceAccount", failState.CertSource);
        Assert.False(failState.DirectVaultApiCalled);
        Assert.Equal(string.Empty, failConfig["AppSettings:VaultSecretMessage"]);
    }

    private static VaultOptions CreateOptions(string tokenPath, string unauthTokenPath, string caPath) => new()
    {
        Mode = VaultModes.KubernetesAuth,
        Address = "https://localhost:8200",
        KvMount = "secret",
        SecretPath = "webfront-net10",
        AuthKubernetesMount = "auth/kubernetes",
        AuthKubernetesRole = "webfront-net10-k8s",
        KubernetesTokenPath = tokenPath,
        UnauthorizedKubernetesTokenPath = unauthTokenPath,
        CaCertPath = caPath,
        TimeoutSeconds = 5
    };

    private static string CreateSampleJwt(string subject)
    {
        var headerJson = """{"alg":"RS256","typ":"JWT"}""";
        var payloadJson = JsonSerializer.Serialize(new
        {
            iss = "kubernetes/serviceaccount",
            sub = subject,
            aud = new[] { "https://kubernetes.default.svc" }
        });

        return $"{Base64UrlEncode(headerJson)}.{Base64UrlEncode(payloadJson)}.c2lnbmF0dXJl";
    }

    private static string Base64UrlEncode(string input)
    {
        return Convert.ToBase64String(Encoding.UTF8.GetBytes(input))
            .TrimEnd('=')
            .Replace('+', '-')
            .Replace('/', '_');
    }

    private string WriteTokenFile(string fileName, string content)
    {
        var path = Path.Combine(_tempDir, fileName);
        File.WriteAllText(path, content);
        return path;
    }

    private void WriteBaselineAppSettings()
    {
        File.WriteAllText(Path.Combine(_tempDir, "appsettings.json"), """
            {
              "AppSettings": {
                "VaultSecretMessage": "",
                "VaultSecretSource": ""
              },
              "Vault": {
                "Mode": "VaultAgent",
                "Address": "https://localhost:8200"
              }
            }
            """);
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

    private sealed class StubKubernetesAuthClient : IVaultKubernetesAuthClient
    {
        private readonly VaultDiagnosticResult _result;

        public StubKubernetesAuthClient(VaultDiagnosticResult result) => _result = result;

        public Task<VaultDiagnosticResult> ExecuteAsync(
            VaultOptions options,
            VaultKubernetesTestMode testMode = VaultKubernetesTestMode.Authorized,
            CancellationToken cancellationToken = default) => Task.FromResult(_result);
    }
}
