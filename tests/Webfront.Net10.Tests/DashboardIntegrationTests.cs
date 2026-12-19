using System.Net;
using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;
using Microsoft.AspNetCore.Hosting;
using Microsoft.AspNetCore.Mvc.Testing;
using Microsoft.Extensions.DependencyInjection;
using Webfront.Net10.Configuration;
using Webfront.Net10.Models;
using Webfront.Net10.Options;
using Webfront.Net10.Services;

namespace Webfront.Net10.Tests;

public sealed class DashboardIntegrationTests : IDisposable
{
    private readonly string _tempDir;
    private const string PfxPassword = "integration-pfx-pass";

    public DashboardIntegrationTests()
    {
        _tempDir = Path.Combine(Path.GetTempPath(), $"webfront-dashboard-tests-{Guid.NewGuid():N}");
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
    public async Task LocalMode_GetIndexAndApiStatus_ReturnsLocalDevSnapshotWithoutLegacyUi()
    {
        await using var factory = new WebApplicationFactory<Program>()
            .WithWebHostBuilder(builder => builder.UseEnvironment("Development"));

        using var client = factory.CreateClient();

        var indexResponse = await client.GetAsync("/");
        Assert.Equal(HttpStatusCode.OK, indexResponse.StatusCode);
        var html = await indexResponse.Content.ReadAsStringAsync();

        Assert.Contains("Direct mTLS (PKCS#12 .pfx) Diagnostic Dashboard", html, StringComparison.Ordinal);
        Assert.Contains("LOCAL DEV", html, StringComparison.Ordinal);
        Assert.Contains("\"\" (empty string)", html, StringComparison.Ordinal);
        Assert.Contains("[Local Dev] Loaded from appsettings.Development.json", html, StringComparison.Ordinal);
        AssertNoLegacyUiStrings(html);

        var statusResponse = await client.GetAsync("/api/status");
        Assert.Equal(HttpStatusCode.OK, statusResponse.StatusCode);

        using var doc = JsonDocument.Parse(await statusResponse.Content.ReadAsStringAsync());
        Assert.Equal("Development", doc.RootElement.GetProperty("environmentName").GetString());
        Assert.Equal("Local", doc.RootElement.GetProperty("mode").GetString());
        Assert.Equal("None", doc.RootElement.GetProperty("certSource").GetString());
        Assert.Equal("LocalDev", doc.RootElement.GetProperty("authStatus").GetString());
        Assert.Equal(string.Empty, doc.RootElement.GetProperty("baselineSecretMessage").GetString());
        Assert.Contains("Local Dev", doc.RootElement.GetProperty("effectiveSecretMessage").GetString(), StringComparison.Ordinal);
        Assert.False(doc.RootElement.GetProperty("directVaultApiCalled").GetBoolean());
    }

    [Fact]
    public async Task DirectMtlsMode_WhenStartupSucceeds_ReturnsPassSnapshot()
    {
        await using var factory = new WebApplicationFactory<Program>()
            .WithWebHostBuilder(builder =>
            {
                builder.UseEnvironment("Production");
                builder.UseSetting("Vault:Mode", VaultModes.DirectMtls);
                builder.UseSetting("Vault:Address", "https://127.0.0.1:59999");
                builder.UseSetting("Vault:ClientPfxPath", Path.Combine(_tempDir, "missing.pfx"));
                builder.UseSetting("Vault:CaCertPath", Path.Combine(_tempDir, "missing-ca.crt"));
                builder.ConfigureServices(services =>
                {
                    services.AddSingleton(sp =>
                    {
                        var store = new StartupVaultDiagnosticStore();
                        store.Update(new StartupVaultDiagnosticState(
                            Mode: VaultMode.DirectMtls,
                            CertSource: VaultDirectMtlsClient.Pkcs12FileCertSource,
                            AuthStatus: VaultAuthStatus.Pass,
                            DirectVaultApiCalled: true,
                            TraceSteps:
                            [
                                new DiagnosticTraceStep("Result / Fallback", "Pass", 12, "Startup OK", DateTimeOffset.UtcNow)
                            ],
                            ErrorSummary: null,
                            CapturedAtUtc: DateTimeOffset.UtcNow));
                        return store;
                    });
                });
                builder.UseSetting("AppSettings:VaultSecretMessage", "Direct mTLS Startup Pass Secret");
                builder.UseSetting("AppSettings:VaultSecretSource", "HashiCorp Vault 1.21.4 KV v2");
            });

        using var client = factory.CreateClient();

        var indexResponse = await client.GetAsync("/");
        Assert.Equal(HttpStatusCode.OK, indexResponse.StatusCode);
        var html = await indexResponse.Content.ReadAsStringAsync();

        Assert.Contains("DirectMtls", html, StringComparison.Ordinal);
        Assert.Contains(VaultDirectMtlsClient.Pkcs12FileCertSource, html, StringComparison.Ordinal);
        Assert.Contains("PASS", html, StringComparison.Ordinal);
        Assert.Contains("Direct mTLS Startup Pass Secret", html, StringComparison.Ordinal);
        AssertNoLegacyUiStrings(html);

        var statusResponse = await client.GetAsync("/api/status");
        Assert.Equal(HttpStatusCode.OK, statusResponse.StatusCode);

        using var doc = JsonDocument.Parse(await statusResponse.Content.ReadAsStringAsync());
        Assert.Equal("DirectMtls", doc.RootElement.GetProperty("mode").GetString());
        Assert.Equal(VaultDirectMtlsClient.Pkcs12FileCertSource, doc.RootElement.GetProperty("certSource").GetString());
        Assert.Equal("Pass", doc.RootElement.GetProperty("authStatus").GetString());
        Assert.True(doc.RootElement.GetProperty("directVaultApiCalled").GetBoolean());
    }

    [Fact]
    public async Task DirectMtlsMode_WhenVaultUnreachable_ReturnsOkWithFailStatusAndTrace()
    {
        await using var factory = new WebApplicationFactory<Program>()
            .WithWebHostBuilder(builder =>
            {
                builder.UseEnvironment("Production");
                builder.UseSetting("Vault:Mode", VaultModes.DirectMtls);
                builder.UseSetting("Vault:Address", "https://127.0.0.1:59999");
                builder.UseSetting("Vault:ClientPfxPath", Path.Combine(_tempDir, "missing.pfx"));
                builder.UseSetting("Vault:CaCertPath", Path.Combine(_tempDir, "missing-ca.crt"));
            });

        using var client = factory.CreateClient();

        var indexResponse = await client.GetAsync("/");
        Assert.Equal(HttpStatusCode.OK, indexResponse.StatusCode);
        var html = await indexResponse.Content.ReadAsStringAsync();

        Assert.Contains("DirectMtls", html, StringComparison.Ordinal);
        Assert.Contains(VaultDirectMtlsClient.Pkcs12FileCertSource, html, StringComparison.Ordinal);
        Assert.Contains("FAIL", html, StringComparison.Ordinal);
        Assert.Contains("Fallback to appsettings.json", html, StringComparison.Ordinal);
        Assert.Contains("Startup Configuration Diagnostic Trace", html, StringComparison.Ordinal);
        AssertNoLegacyUiStrings(html);

        var statusResponse = await client.GetAsync("/api/status");
        Assert.Equal(HttpStatusCode.OK, statusResponse.StatusCode);

        using var doc = JsonDocument.Parse(await statusResponse.Content.ReadAsStringAsync());
        Assert.Equal("DirectMtls", doc.RootElement.GetProperty("mode").GetString());
        Assert.Equal(VaultDirectMtlsClient.Pkcs12FileCertSource, doc.RootElement.GetProperty("certSource").GetString());
        Assert.Equal("Fail", doc.RootElement.GetProperty("authStatus").GetString());
        Assert.Equal(string.Empty, doc.RootElement.GetProperty("effectiveSecretMessage").GetString());
    }

    [Fact]
    public async Task InvalidMode_ReturnsOkWithFailStatusAndUnknownCertSource()
    {
        await using var factory = new WebApplicationFactory<Program>()
            .WithWebHostBuilder(builder =>
            {
                builder.UseEnvironment("Production");
                builder.UseSetting("Vault:Mode", "99");
            });

        using var client = factory.CreateClient();

        var indexResponse = await client.GetAsync("/");
        Assert.Equal(HttpStatusCode.OK, indexResponse.StatusCode);
        var html = await indexResponse.Content.ReadAsStringAsync();

        Assert.Contains("FAIL", html, StringComparison.Ordinal);
        Assert.Contains("Unknown", html, StringComparison.Ordinal);
        Assert.Contains("Unrecognized Vault:Mode", html, StringComparison.Ordinal);
        AssertNoLegacyUiStrings(html);

        var statusResponse = await client.GetAsync("/api/status");
        Assert.Equal(HttpStatusCode.OK, statusResponse.StatusCode);

        using var doc = JsonDocument.Parse(await statusResponse.Content.ReadAsStringAsync());
        Assert.Equal("99", doc.RootElement.GetProperty("mode").GetString());
        Assert.Equal("Unknown", doc.RootElement.GetProperty("certSource").GetString());
        Assert.Equal("Fail", doc.RootElement.GetProperty("authStatus").GetString());
        Assert.False(doc.RootElement.GetProperty("directVaultApiCalled").GetBoolean());
    }

    [Fact]
    public async Task PostHandlers_TestDirectAuthorizedUnauthorizedAndNoCert_WithAntiforgeryToken_RenderLiveResultAndTrace()
    {
        var authPfxPath = CreateSelfSignedPfx("CN=webfront-net10.iis.local", PfxPassword, "auth.pfx");
        var unauthPfxPath = CreateSelfSignedPfx("CN=unauthorized-service.iis.local", PfxPassword, "unauth.pfx");

        await using var factory = new WebApplicationFactory<Program>()
            .WithWebHostBuilder(builder =>
            {
                builder.UseEnvironment("Development");
                builder.UseSetting("Vault:Address", "https://vault.local:8200");
                builder.UseSetting("Vault:ClientPfxPath", authPfxPath);
                builder.UseSetting("Vault:ClientPfxPassword", PfxPassword);
                builder.UseSetting("Vault:UnauthorizedPfxPath", unauthPfxPath);
                builder.UseSetting("Vault:UnauthorizedPfxPassword", PfxPassword);
                builder.UseSetting("Vault:CaCertPath", string.Empty);
                builder.ConfigureServices(services =>
                {
                    services.AddSingleton<IVaultDirectMtlsClient>(sp =>
                        new VaultDirectMtlsClient(
                            sp.GetRequiredService<IClientCertificateLoader>(),
                            handlerFactory: (clientCert, _, _) => new StubHttpMessageHandler((req, _) =>
                            {
                                if (req.RequestUri!.AbsolutePath == "/v1/auth/cert/login")
                                {
                                    if (clientCert is null)
                                    {
                                        return Task.FromResult(JsonResponse(HttpStatusCode.BadRequest, """{"errors":["client certificate must be supplied"]}"""));
                                    }

                                    if (clientCert.Subject.Contains("webfront-net10.iis.local", StringComparison.OrdinalIgnoreCase))
                                    {
                                        return Task.FromResult(JsonResponse(HttpStatusCode.OK, """
                                            {
                                              "auth": {
                                                "client_token": "hvs.CAESIDashboardTestToken",
                                                "policies": ["webfront-net10-read"]
                                              }
                                            }
                                            """));
                                    }

                                    return Task.FromResult(JsonResponse(HttpStatusCode.Forbidden, """{"errors":["invalid certificate or no matching role"]}"""));
                                }

                                if (req.RequestUri.AbsolutePath == "/v1/secret/data/webfront-net10")
                                {
                                    return Task.FromResult(JsonResponse(HttpStatusCode.OK, """
                                        {
                                          "data": {
                                            "data": {
                                              "VaultSecretMessage": "Mode 3 PFX Integration Secret",
                                              "SecretSource": "HashiCorp Vault 1.21.4 KV v2"
                                            }
                                          }
                                        }
                                        """));
                                }

                                return Task.FromResult(JsonResponse(HttpStatusCode.NotFound, """{"errors":["not found"]}"""));
                            })));
                });
            });

        using var client = factory.CreateClient();

        // 1. GET / to acquire antiforgery token and confirm only Mode 3 PFX buttons are rendered
        var getResponse = await client.GetAsync("/");
        Assert.Equal(HttpStatusCode.OK, getResponse.StatusCode);
        var initialHtml = await getResponse.Content.ReadAsStringAsync();
        Assert.Contains("Test Direct mTLS (Authorized .pfx)", initialHtml, StringComparison.Ordinal);
        Assert.Contains("Test Direct mTLS (Unauthorized .pfx)", initialHtml, StringComparison.Ordinal);
        Assert.Contains("Test Direct mTLS (No Client Cert)", initialHtml, StringComparison.Ordinal);
        AssertNoLegacyUiStrings(initialHtml);

        // 2. POST ?handler=TestDirectAuthorized
        var authToken = ExtractAntiforgeryToken(initialHtml);
        using var authContent = new FormUrlEncodedContent(
        [
            new KeyValuePair<string, string>("__RequestVerificationToken", authToken)
        ]);
        var authResponse = await client.PostAsync("/?handler=TestDirectAuthorized", authContent);
        Assert.Equal(HttpStatusCode.OK, authResponse.StatusCode);
        var authHtml = await authResponse.Content.ReadAsStringAsync();

        Assert.Contains("Live Test Result: Direct mTLS Live Test", authHtml, StringComparison.Ordinal);
        Assert.Contains("Authorized .pfx", authHtml, StringComparison.Ordinal);
        Assert.Contains("Mode 3 PFX Integration Secret", authHtml, StringComparison.Ordinal);
        Assert.DoesNotContain("hvs.CAESIDashboardTestToken", authHtml, StringComparison.Ordinal);
        Assert.DoesNotContain(PfxPassword, authHtml, StringComparison.Ordinal);

        // 3. POST ?handler=TestDirectUnauthorized
        var unauthToken = ExtractAntiforgeryToken(authHtml);
        using var unauthContent = new FormUrlEncodedContent(
        [
            new KeyValuePair<string, string>("__RequestVerificationToken", unauthToken)
        ]);
        var unauthResponse = await client.PostAsync("/?handler=TestDirectUnauthorized", unauthContent);
        Assert.Equal(HttpStatusCode.OK, unauthResponse.StatusCode);
        var unauthHtml = await unauthResponse.Content.ReadAsStringAsync();

        Assert.Contains("Unauthorized .pfx", unauthHtml, StringComparison.Ordinal);
        Assert.Contains("invalid certificate or no matching role", unauthHtml, StringComparison.Ordinal);
        Assert.Contains("Fallback to appsettings.json", unauthHtml, StringComparison.Ordinal);

        // 4. POST ?handler=TestDirectNoCert
        var noCertToken = ExtractAntiforgeryToken(unauthHtml);
        using var noCertContent = new FormUrlEncodedContent(
        [
            new KeyValuePair<string, string>("__RequestVerificationToken", noCertToken)
        ]);
        var noCertResponse = await client.PostAsync("/?handler=TestDirectNoCert", noCertContent);
        Assert.Equal(HttpStatusCode.OK, noCertResponse.StatusCode);
        var noCertHtml = await noCertResponse.Content.ReadAsStringAsync();

        Assert.Contains("No Client Certificate", noCertHtml, StringComparison.Ordinal);
        Assert.Contains("client certificate must be supplied", noCertHtml, StringComparison.Ordinal);
        Assert.Contains("Live Test Diagnostic Trace", noCertHtml, StringComparison.Ordinal);
    }

    [Fact]
    public async Task ErrorPage_ReturnsOk()
    {
        await using var factory = new WebApplicationFactory<Program>()
            .WithWebHostBuilder(builder => builder.UseEnvironment("Development"));

        using var client = factory.CreateClient();
        var response = await client.GetAsync("/Error");
        Assert.Equal(HttpStatusCode.OK, response.StatusCode);
        var html = await response.Content.ReadAsStringAsync();
        Assert.Contains("An error occurred while processing your request", html, StringComparison.Ordinal);
    }

    private static void AssertNoLegacyUiStrings(string html)
    {
        Assert.DoesNotContain("VaultAgent", html, StringComparison.OrdinalIgnoreCase);
        Assert.DoesNotContain("Vault Agent", html, StringComparison.OrdinalIgnoreCase);
        Assert.DoesNotContain("WindowsStore", html, StringComparison.OrdinalIgnoreCase);
        Assert.DoesNotContain("Windows Store", html, StringComparison.OrdinalIgnoreCase);
        Assert.DoesNotContain("KubernetesAuth", html, StringComparison.OrdinalIgnoreCase);
        Assert.DoesNotContain("Kubernetes Auth", html, StringComparison.OrdinalIgnoreCase);
        Assert.DoesNotContain("auth/kubernetes", html, StringComparison.OrdinalIgnoreCase);
        Assert.DoesNotContain("InspectAgentFile", html, StringComparison.OrdinalIgnoreCase);
        Assert.DoesNotContain("TestDirectWindowsStore", html, StringComparison.OrdinalIgnoreCase);
    }

    private static string ExtractAntiforgeryToken(string html)
    {
        var match = Regex.Match(
            html,
            "<input[^>]*name=\"__RequestVerificationToken\"[^>]*value=\"([^\"]+)\"|<input[^>]*value=\"([^\"]+)\"[^>]*name=\"__RequestVerificationToken\"",
            RegexOptions.IgnoreCase);

        Assert.True(match.Success, "Expected antiforgery hidden input '__RequestVerificationToken' in rendered HTML.");
        return !string.IsNullOrEmpty(match.Groups[1].Value) ? match.Groups[1].Value : match.Groups[2].Value;
    }

    private string CreateSelfSignedPfx(string subjectName, string password, string fileName)
    {
        using var rsa = RSA.Create(2048);
        var request = new CertificateRequest(subjectName, rsa, HashAlgorithmName.SHA256, RSASignaturePadding.Pkcs1);
        using var cert = request.CreateSelfSigned(DateTimeOffset.UtcNow.AddDays(-1), DateTimeOffset.UtcNow.AddDays(30));
        var path = Path.Combine(_tempDir, fileName);
        File.WriteAllBytes(path, cert.Export(X509ContentType.Pkcs12, password));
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
