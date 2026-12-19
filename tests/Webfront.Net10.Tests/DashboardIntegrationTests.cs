using System.Net;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;
using Microsoft.AspNetCore.Hosting;
using Microsoft.AspNetCore.Mvc.Testing;
using Microsoft.Extensions.DependencyInjection;
using Webfront.Net10.Models;
using Webfront.Net10.Options;
using Webfront.Net10.Services;

namespace Webfront.Net10.Tests;

public sealed class DashboardIntegrationTests : IDisposable
{
    private readonly string _tempDir;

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
    public async Task LocalMode_GetIndexAndApiStatus_ReturnsLocalDevSnapshot()
    {
        await using var factory = new WebApplicationFactory<Program>()
            .WithWebHostBuilder(builder => builder.UseEnvironment("Development"));

        using var client = factory.CreateClient();

        var indexResponse = await client.GetAsync("/");
        Assert.Equal(HttpStatusCode.OK, indexResponse.StatusCode);
        var html = await indexResponse.Content.ReadAsStringAsync();

        Assert.Contains("Vault Hybrid Diagnostic Dashboard", html, StringComparison.Ordinal);
        Assert.Contains("LOCAL DEV", html, StringComparison.Ordinal);
        Assert.Contains("\"\" (empty string)", html, StringComparison.Ordinal);
        Assert.Contains("[Local Dev] Loaded from appsettings.Development.json", html, StringComparison.Ordinal);

        var statusResponse = await client.GetAsync("/api/status");
        Assert.Equal(HttpStatusCode.OK, statusResponse.StatusCode);

        using var doc = JsonDocument.Parse(await statusResponse.Content.ReadAsStringAsync());
        Assert.Equal("Development", doc.RootElement.GetProperty("environmentName").GetString());
        Assert.Equal("Local", doc.RootElement.GetProperty("mode").GetString());
        Assert.Equal("LocalDev", doc.RootElement.GetProperty("authStatus").GetString());
        Assert.Equal(string.Empty, doc.RootElement.GetProperty("baselineSecretMessage").GetString());
        Assert.Contains("Local Dev", doc.RootElement.GetProperty("effectiveSecretMessage").GetString(), StringComparison.Ordinal);
        Assert.False(doc.RootElement.GetProperty("directVaultApiCalled").GetBoolean());
    }

    [Fact]
    public async Task VaultAgentMode_ValidRenderedFile_ReturnsPassWithoutCallingVaultApi()
    {
        var agentFile = Path.Combine(_tempDir, "appsettings.vault.json");
        File.WriteAllText(agentFile, """
            {
              "AppSettings": {
                "VaultSecretMessage": "Vault Agent Integration Secret",
                "VaultSecretSource": "HashiCorp Vault 1.21.4 KV v2",
                "VaultServiceIdentity": "webfront-net10.iis.local",
                "VaultRenderedBy": "HashiCorp Vault Agent 1.21.4"
              }
            }
            """);

        await using var factory = new WebApplicationFactory<Program>()
            .WithWebHostBuilder(builder =>
            {
                builder.UseEnvironment("Production");
                builder.UseSetting("Vault:Mode", VaultModes.VaultAgent);
                builder.UseSetting("Vault:AgentRenderedFilePath", agentFile);
            });

        using var client = factory.CreateClient();

        var indexResponse = await client.GetAsync("/");
        Assert.Equal(HttpStatusCode.OK, indexResponse.StatusCode);
        var html = await indexResponse.Content.ReadAsStringAsync();

        Assert.Contains("Vault Agent Integration Secret", html, StringComparison.Ordinal);
        Assert.Contains("VALID SECRET", html, StringComparison.Ordinal);
        Assert.Contains(agentFile, html, StringComparison.Ordinal);

        var statusResponse = await client.GetAsync("/api/status");
        Assert.Equal(HttpStatusCode.OK, statusResponse.StatusCode);

        using var doc = JsonDocument.Parse(await statusResponse.Content.ReadAsStringAsync());
        Assert.Equal("VaultAgent", doc.RootElement.GetProperty("mode").GetString());
        Assert.Equal("Pass", doc.RootElement.GetProperty("authStatus").GetString());
        Assert.Equal(string.Empty, doc.RootElement.GetProperty("baselineSecretMessage").GetString());
        Assert.Equal("Vault Agent Integration Secret", doc.RootElement.GetProperty("effectiveSecretMessage").GetString());
        Assert.False(doc.RootElement.GetProperty("directVaultApiCalled").GetBoolean());
    }

    [Fact]
    public async Task VaultAgentMode_MissingRenderedFile_ReturnsOkWithFailAndEmptyFallback()
    {
        var missingAgentFile = Path.Combine(_tempDir, "missing.appsettings.vault.json");

        await using var factory = new WebApplicationFactory<Program>()
            .WithWebHostBuilder(builder =>
            {
                builder.UseEnvironment("Production");
                builder.UseSetting("Vault:Mode", VaultModes.VaultAgent);
                builder.UseSetting("Vault:AgentRenderedFilePath", missingAgentFile);
            });

        using var client = factory.CreateClient();

        var indexResponse = await client.GetAsync("/");
        Assert.Equal(HttpStatusCode.OK, indexResponse.StatusCode);
        var html = await indexResponse.Content.ReadAsStringAsync();

        Assert.Contains("FAIL", html, StringComparison.Ordinal);
        Assert.Contains("Fallback to appsettings.json", html, StringComparison.Ordinal);
        Assert.Contains("MISSING / INVALID", html, StringComparison.Ordinal);

        var statusResponse = await client.GetAsync("/api/status");
        Assert.Equal(HttpStatusCode.OK, statusResponse.StatusCode);

        using var doc = JsonDocument.Parse(await statusResponse.Content.ReadAsStringAsync());
        Assert.Equal("VaultAgent", doc.RootElement.GetProperty("mode").GetString());
        Assert.Equal("Fail", doc.RootElement.GetProperty("authStatus").GetString());
        Assert.Equal(string.Empty, doc.RootElement.GetProperty("effectiveSecretMessage").GetString());
        Assert.False(doc.RootElement.GetProperty("directVaultApiCalled").GetBoolean());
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
        Assert.Contains("FAIL", html, StringComparison.Ordinal);
        Assert.Contains("Fallback to appsettings.json", html, StringComparison.Ordinal);
        Assert.Contains("Startup Configuration Diagnostic Trace", html, StringComparison.Ordinal);

        var statusResponse = await client.GetAsync("/api/status");
        Assert.Equal(HttpStatusCode.OK, statusResponse.StatusCode);

        using var doc = JsonDocument.Parse(await statusResponse.Content.ReadAsStringAsync());
        Assert.Equal("DirectMtls", doc.RootElement.GetProperty("mode").GetString());
        Assert.Equal("Fail", doc.RootElement.GetProperty("authStatus").GetString());
        Assert.Equal(string.Empty, doc.RootElement.GetProperty("effectiveSecretMessage").GetString());
    }

    [Fact]
    public async Task PostHandlers_TestDirectNoCertAndInspectAgentFile_WithAntiforgeryToken_RenderLiveResultAndTrace()
    {
        var agentFile = Path.Combine(_tempDir, "live-inspect.appsettings.vault.json");
        File.WriteAllText(agentFile, """
            {
              "AppSettings": {
                "VaultSecretMessage": "Live Inspected Agent Secret",
                "VaultSecretSource": "Vault Agent Rendered File",
                "VaultServiceIdentity": "webfront-net10.iis.local",
                "VaultRenderedBy": "HashiCorp Vault Agent 1.21.4"
              }
            }
            """);

        await using var factory = new WebApplicationFactory<Program>()
            .WithWebHostBuilder(builder =>
            {
                builder.UseEnvironment("Development");
                builder.UseSetting("Vault:AgentRenderedFilePath", agentFile);
            });

        using var client = factory.CreateClient();

        // 1. GET / to acquire antiforgery cookie and hidden form token
        var getResponse = await client.GetAsync("/");
        Assert.Equal(HttpStatusCode.OK, getResponse.StatusCode);
        var initialHtml = await getResponse.Content.ReadAsStringAsync();
        var token = ExtractAntiforgeryToken(initialHtml);

        // 2. POST ?handler=TestDirectNoCert
        using var noCertContent = new FormUrlEncodedContent(
        [
            new KeyValuePair<string, string>("__RequestVerificationToken", token)
        ]);
        var noCertResponse = await client.PostAsync("/?handler=TestDirectNoCert", noCertContent);
        Assert.Equal(HttpStatusCode.OK, noCertResponse.StatusCode);
        var noCertHtml = await noCertResponse.Content.ReadAsStringAsync();

        Assert.Contains("Live Test Result: Direct mTLS Live Test", noCertHtml, StringComparison.Ordinal);
        Assert.Contains("No Client Certificate", noCertHtml, StringComparison.Ordinal);
        Assert.Contains("Live Test Diagnostic Trace", noCertHtml, StringComparison.Ordinal);
        Assert.Contains("Fallback to appsettings.json", noCertHtml, StringComparison.Ordinal);

        // 3. POST ?handler=InspectAgentFile
        var inspectToken = ExtractAntiforgeryToken(noCertHtml);
        using var inspectContent = new FormUrlEncodedContent(
        [
            new KeyValuePair<string, string>("__RequestVerificationToken", inspectToken)
        ]);
        var inspectResponse = await client.PostAsync("/?handler=InspectAgentFile", inspectContent);
        Assert.Equal(HttpStatusCode.OK, inspectResponse.StatusCode);
        var inspectHtml = await inspectResponse.Content.ReadAsStringAsync();

        Assert.Contains("Mode 1 Vault Agent File Inspection (appsettings.vault.json)", inspectHtml, StringComparison.Ordinal);
        Assert.Contains("Live Inspected Agent Secret", inspectHtml, StringComparison.Ordinal);
        Assert.Contains("Direct Vault API Called: <strong>No</strong>", inspectHtml, StringComparison.Ordinal);
        Assert.Contains("Vault API Bypass Check", inspectHtml, StringComparison.Ordinal);
    }

    [Fact]
    public async Task KubernetesAuthMode_WhenTokenMissing_ReturnsOkWithFailStatusAndTrace()
    {
        await using var factory = new WebApplicationFactory<Program>()
            .WithWebHostBuilder(builder =>
            {
                builder.UseEnvironment("Production");
                builder.UseSetting("Vault:Mode", VaultModes.KubernetesAuth);
                builder.UseSetting("Vault:Address", "https://127.0.0.1:59999");
                builder.UseSetting("Vault:KubernetesTokenPath", Path.Combine(_tempDir, "missing-sa.token"));
                builder.UseSetting("Vault:CaCertPath", Path.Combine(_tempDir, "missing-ca.crt"));
            });

        using var client = factory.CreateClient();

        var indexResponse = await client.GetAsync("/");
        Assert.Equal(HttpStatusCode.OK, indexResponse.StatusCode);
        var html = await indexResponse.Content.ReadAsStringAsync();

        Assert.Contains("KubernetesAuth", html, StringComparison.Ordinal);
        Assert.Contains("KubernetesServiceAccount", html, StringComparison.Ordinal);
        Assert.Contains("FAIL", html, StringComparison.Ordinal);
        Assert.Contains("Fallback to appsettings.json", html, StringComparison.Ordinal);
        Assert.Contains("Startup Configuration Diagnostic Trace", html, StringComparison.Ordinal);

        var statusResponse = await client.GetAsync("/api/status");
        Assert.Equal(HttpStatusCode.OK, statusResponse.StatusCode);

        using var doc = JsonDocument.Parse(await statusResponse.Content.ReadAsStringAsync());
        Assert.Equal("KubernetesAuth", doc.RootElement.GetProperty("mode").GetString());
        Assert.Equal("KubernetesServiceAccount", doc.RootElement.GetProperty("certSource").GetString());
        Assert.Equal("Fail", doc.RootElement.GetProperty("authStatus").GetString());
        Assert.Equal(string.Empty, doc.RootElement.GetProperty("effectiveSecretMessage").GetString());
    }

    [Fact]
    public async Task PostHandlers_TestKubernetesAuthorizedUnauthorizedAndMissingToken_WithAntiforgeryToken_RenderLiveResultAndTrace()
    {
        var authJwt = CreateSampleJwt("system:serviceaccount:webfront:webfront-net10-sa");
        var unauthJwt = CreateSampleJwt("system:serviceaccount:other:unauthorized-sa");
        var authTokenPath = Path.Combine(_tempDir, "authorized.token");
        var unauthTokenPath = Path.Combine(_tempDir, "unauthorized.token");
        File.WriteAllText(authTokenPath, authJwt);
        File.WriteAllText(unauthTokenPath, unauthJwt);

        await using var factory = new WebApplicationFactory<Program>()
            .WithWebHostBuilder(builder =>
            {
                builder.UseEnvironment("Development");
                builder.UseSetting("Vault:Address", "https://vault.local:8200");
                builder.UseSetting("Vault:KubernetesTokenPath", authTokenPath);
                builder.UseSetting("Vault:UnauthorizedKubernetesTokenPath", unauthTokenPath);
                builder.UseSetting("Vault:CaCertPath", string.Empty);
                builder.ConfigureServices(services =>
                {
                    services.AddSingleton<IVaultKubernetesAuthClient>(sp =>
                        new VaultKubernetesAuthClient(
                            sp.GetRequiredService<IClientCertificateLoader>(),
                            _tempDir,
                            handlerFactory: (_, _) => new StubHttpMessageHandler(async (req, ct) =>
                            {
                                if (req.RequestUri!.AbsolutePath == "/v1/auth/kubernetes/login")
                                {
                                    var body = await req.Content!.ReadAsStringAsync(ct);
                                    using var doc = JsonDocument.Parse(body);
                                    var postedJwt = doc.RootElement.GetProperty("jwt").GetString();

                                    if (postedJwt == authJwt)
                                    {
                                        return JsonResponse(HttpStatusCode.OK, """
                                            {
                                              "auth": {
                                                "client_token": "hvs.CAESITestIntegrationToken",
                                                "policies": ["webfront-net10-read"]
                                              }
                                            }
                                            """);
                                    }

                                    return JsonResponse(HttpStatusCode.BadRequest, """{"errors":["service account not authorized"]}""");
                                }

                                if (req.RequestUri.AbsolutePath == "/v1/secret/data/webfront-net10")
                                {
                                    return JsonResponse(HttpStatusCode.OK, """
                                        {
                                          "data": {
                                            "data": {
                                              "VaultSecretMessage": "K8s Integration Secret",
                                              "SecretSource": "HashiCorp Vault 1.21.4 KV v2"
                                            }
                                          }
                                        }
                                        """);
                                }

                                return JsonResponse(HttpStatusCode.NotFound, """{"errors":["not found"]}""");
                            })));
                });
            });

        using var client = factory.CreateClient();

        // 1. GET / to acquire antiforgery token and confirm K8s buttons are rendered
        var getResponse = await client.GetAsync("/");
        Assert.Equal(HttpStatusCode.OK, getResponse.StatusCode);
        var initialHtml = await getResponse.Content.ReadAsStringAsync();
        Assert.Contains("Test Kubernetes Auth (Authorized SA)", initialHtml, StringComparison.Ordinal);
        Assert.Contains("Test Kubernetes Auth (Unauthorized SA)", initialHtml, StringComparison.Ordinal);
        Assert.Contains("Test Kubernetes Auth (Missing Token)", initialHtml, StringComparison.Ordinal);

        // 2. POST ?handler=TestKubernetesAuthorized
        var authToken = ExtractAntiforgeryToken(initialHtml);
        using var authContent = new FormUrlEncodedContent(
        [
            new KeyValuePair<string, string>("__RequestVerificationToken", authToken)
        ]);
        var authResponse = await client.PostAsync("/?handler=TestKubernetesAuthorized", authContent);
        Assert.Equal(HttpStatusCode.OK, authResponse.StatusCode);
        var authHtml = await authResponse.Content.ReadAsStringAsync();

        Assert.Contains("Live Test Result: Kubernetes Auth Live Test", authHtml, StringComparison.Ordinal);
        Assert.Contains("Authorized ServiceAccount JWT", authHtml, StringComparison.Ordinal);
        Assert.Contains("K8s Integration Secret", authHtml, StringComparison.Ordinal);
        Assert.Contains("Kubernetes Auth Login", authHtml, StringComparison.Ordinal);
        Assert.DoesNotContain(authJwt, authHtml, StringComparison.Ordinal);
        Assert.DoesNotContain("hvs.CAESITestIntegrationToken", authHtml, StringComparison.Ordinal);

        // 3. POST ?handler=TestKubernetesUnauthorized
        var unauthFormToken = ExtractAntiforgeryToken(authHtml);
        using var unauthContent = new FormUrlEncodedContent(
        [
            new KeyValuePair<string, string>("__RequestVerificationToken", unauthFormToken)
        ]);
        var unauthResponse = await client.PostAsync("/?handler=TestKubernetesUnauthorized", unauthContent);
        Assert.Equal(HttpStatusCode.OK, unauthResponse.StatusCode);
        var unauthHtml = await unauthResponse.Content.ReadAsStringAsync();

        Assert.Contains("Unauthorized ServiceAccount JWT", unauthHtml, StringComparison.Ordinal);
        Assert.Contains("service account not authorized", unauthHtml, StringComparison.Ordinal);
        Assert.Contains("Fallback to appsettings.json", unauthHtml, StringComparison.Ordinal);

        // 4. POST ?handler=TestKubernetesMissingToken
        var missingFormToken = ExtractAntiforgeryToken(unauthHtml);
        using var missingContent = new FormUrlEncodedContent(
        [
            new KeyValuePair<string, string>("__RequestVerificationToken", missingFormToken)
        ]);
        var missingResponse = await client.PostAsync("/?handler=TestKubernetesMissingToken", missingContent);
        Assert.Equal(HttpStatusCode.OK, missingResponse.StatusCode);
        var missingHtml = await missingResponse.Content.ReadAsStringAsync();

        Assert.Contains("Missing ServiceAccount Token", missingHtml, StringComparison.Ordinal);
        Assert.Contains("ServiceAccount Token Load", missingHtml, StringComparison.Ordinal);
        Assert.Contains("Direct Vault API Called: <strong>No</strong>", missingHtml, StringComparison.Ordinal);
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

    private static string ExtractAntiforgeryToken(string html)
    {
        var match = Regex.Match(
            html,
            "<input[^>]*name=\"__RequestVerificationToken\"[^>]*value=\"([^\"]+)\"|<input[^>]*value=\"([^\"]+)\"[^>]*name=\"__RequestVerificationToken\"",
            RegexOptions.IgnoreCase);

        Assert.True(match.Success, "Expected antiforgery hidden input '__RequestVerificationToken' in rendered HTML.");
        return !string.IsNullOrEmpty(match.Groups[1].Value) ? match.Groups[1].Value : match.Groups[2].Value;
    }

    private static string CreateSampleJwt(string subject)
    {
        var headerJson = """{"alg":"RS256","typ":"JWT"}""";
        var payloadJson = JsonSerializer.Serialize(new
        {
            iss = "kubernetes/serviceaccount",
            sub = subject
        });

        static string Base64UrlEncode(string input) =>
            Convert.ToBase64String(Encoding.UTF8.GetBytes(input))
                .TrimEnd('=')
                .Replace('+', '-')
                .Replace('/', '_');

        return $"{Base64UrlEncode(headerJson)}.{Base64UrlEncode(payloadJson)}.c2lnbmF0dXJl";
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
