using System.Net;
using System.Text.Json;
using System.Text.RegularExpressions;
using Microsoft.AspNetCore.Hosting;
using Microsoft.AspNetCore.Mvc.Testing;
using Webfront.Net10.Options;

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
}
