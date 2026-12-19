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

        Assert.Contains("Vault Agent Status Dashboard (Mode 1)", html, StringComparison.Ordinal);
        Assert.Contains("LOCAL DEV", html, StringComparison.Ordinal);
        Assert.Contains("\"\" (empty string)", html, StringComparison.Ordinal);
        Assert.Contains("[Local Dev] Loaded from appsettings.Development.json", html, StringComparison.Ordinal);
        Assert.Contains("Refresh Status", html, StringComparison.Ordinal);
        Assert.Contains("Inspect Vault Agent File (appsettings.vault.json)", html, StringComparison.Ordinal);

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
    public async Task VaultAgentMode_MalformedJsonRenderedFile_ReturnsOkWithFailAndEmptyFallback()
    {
        var malformedFile = Path.Combine(_tempDir, "malformed.appsettings.vault.json");
        File.WriteAllText(malformedFile, "{ broken json");

        await using var factory = new WebApplicationFactory<Program>()
            .WithWebHostBuilder(builder =>
            {
                builder.UseEnvironment("Production");
                builder.UseSetting("Vault:Mode", VaultModes.VaultAgent);
                builder.UseSetting("Vault:AgentRenderedFilePath", malformedFile);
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
    public async Task UnrecognizedMode_ReturnsOkWithFailStatusAndTrace()
    {
        await using var factory = new WebApplicationFactory<Program>()
            .WithWebHostBuilder(builder =>
            {
                builder.UseEnvironment("Production");
                builder.UseSetting("Vault:Mode", "UnsupportedMode");
            });

        using var client = factory.CreateClient();

        var indexResponse = await client.GetAsync("/");
        Assert.Equal(HttpStatusCode.OK, indexResponse.StatusCode);
        var html = await indexResponse.Content.ReadAsStringAsync();

        Assert.Contains("UnsupportedMode", html, StringComparison.Ordinal);
        Assert.Contains("FAIL", html, StringComparison.Ordinal);
        Assert.Contains("Expected Local or VaultAgent.", html, StringComparison.Ordinal);
        Assert.Contains("Startup Configuration Diagnostic Trace", html, StringComparison.Ordinal);

        var statusResponse = await client.GetAsync("/api/status");
        Assert.Equal(HttpStatusCode.OK, statusResponse.StatusCode);

        using var doc = JsonDocument.Parse(await statusResponse.Content.ReadAsStringAsync());
        Assert.Equal("UnsupportedMode", doc.RootElement.GetProperty("mode").GetString());
        Assert.Equal("Fail", doc.RootElement.GetProperty("authStatus").GetString());
        Assert.Equal(string.Empty, doc.RootElement.GetProperty("effectiveSecretMessage").GetString());
        Assert.False(doc.RootElement.GetProperty("directVaultApiCalled").GetBoolean());
    }

    [Fact]
    public async Task PostHandler_InspectAgentFile_WithAntiforgeryToken_RendersLiveInspectionAndTrace()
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

        var getResponse = await client.GetAsync("/");
        Assert.Equal(HttpStatusCode.OK, getResponse.StatusCode);
        var initialHtml = await getResponse.Content.ReadAsStringAsync();
        var token = ExtractAntiforgeryToken(initialHtml);

        using var inspectContent = new FormUrlEncodedContent(
        [
            new KeyValuePair<string, string>("__RequestVerificationToken", token)
        ]);
        var inspectResponse = await client.PostAsync("/?handler=InspectAgentFile", inspectContent);
        Assert.Equal(HttpStatusCode.OK, inspectResponse.StatusCode);
        var inspectHtml = await inspectResponse.Content.ReadAsStringAsync();

        Assert.Contains("Live Inspection Result: Mode 1 Vault Agent File", inspectHtml, StringComparison.Ordinal);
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
