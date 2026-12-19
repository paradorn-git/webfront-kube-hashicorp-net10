using System.Net;
using System.Text.Json;
using System.Text.RegularExpressions;
using Microsoft.AspNetCore.Hosting;
using Microsoft.AspNetCore.Mvc.Testing;
using Microsoft.Extensions.DependencyInjection;
using Webfront.Net10.Models;
using Webfront.Net10.Options;
using Webfront.Net10.Services;

namespace Webfront.Net10.Tests;

public sealed class DashboardIntegrationTests
{
    [Fact]
    public async Task LocalMode_GetIndexAndApiStatus_ReturnsLocalDevSnapshot()
    {
        await using var factory = new WebApplicationFactory<Program>()
            .WithWebHostBuilder(builder => builder.UseEnvironment("Development"));

        using var client = factory.CreateClient();

        var indexResponse = await client.GetAsync("/");
        Assert.Equal(HttpStatusCode.OK, indexResponse.StatusCode);
        var html = await indexResponse.Content.ReadAsStringAsync();

        Assert.Contains("Vault Direct mTLS Diagnostic Dashboard", html, StringComparison.Ordinal);
        Assert.Contains("LOCAL DEV", html, StringComparison.Ordinal);
        Assert.Contains("\"\" (empty string)", html, StringComparison.Ordinal);
        Assert.Contains("[Local Dev] Loaded from appsettings.Development.json", html, StringComparison.Ordinal);
        Assert.Contains("Refresh Status", html, StringComparison.Ordinal);
        Assert.DoesNotContain("Kubernetes", html, StringComparison.OrdinalIgnoreCase);
        Assert.DoesNotContain("Vault Agent", html, StringComparison.OrdinalIgnoreCase);
        Assert.DoesNotContain(".pfx", html, StringComparison.OrdinalIgnoreCase);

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
    public async Task DirectMtlsMode_WhenCertificateMissingFromStore_ReturnsOkWithFailStatusAndTrace()
    {
        await using var factory = new WebApplicationFactory<Program>()
            .WithWebHostBuilder(builder =>
            {
                builder.UseEnvironment("Production");
                builder.UseSetting("Vault:Mode", VaultModes.DirectMtls);
                builder.UseSetting("Vault:Address", "https://127.0.0.1:59999");
                builder.UseSetting("Vault:CertStoreLocation", "CurrentUser");
                builder.UseSetting("Vault:CertStoreName", "My");
                builder.UseSetting("Vault:CertThumbprint", "00112233445566778899AABBCCDDEEFF00112233");
            });

        using var client = factory.CreateClient();

        var indexResponse = await client.GetAsync("/");
        Assert.Equal(HttpStatusCode.OK, indexResponse.StatusCode);
        var html = await indexResponse.Content.ReadAsStringAsync();

        Assert.Contains("DirectMtls", html, StringComparison.Ordinal);
        Assert.Contains("WindowsStore", html, StringComparison.Ordinal);
        Assert.Contains("FAIL", html, StringComparison.Ordinal);
        Assert.Contains("Fallback to appsettings.json", html, StringComparison.Ordinal);
        Assert.Contains("Startup Configuration Diagnostic Trace", html, StringComparison.Ordinal);

        var statusResponse = await client.GetAsync("/api/status");
        Assert.Equal(HttpStatusCode.OK, statusResponse.StatusCode);

        using var doc = JsonDocument.Parse(await statusResponse.Content.ReadAsStringAsync());
        Assert.Equal("DirectMtls", doc.RootElement.GetProperty("mode").GetString());
        Assert.Equal("WindowsStore", doc.RootElement.GetProperty("certSource").GetString());
        Assert.Equal("Fail", doc.RootElement.GetProperty("authStatus").GetString());
        Assert.Equal(string.Empty, doc.RootElement.GetProperty("effectiveSecretMessage").GetString());
    }

    [Theory]
    [InlineData("UnsupportedMode")]
    [InlineData("Invalid")]
    [InlineData("99")]
    public async Task UnrecognizedOrNumericMode_ReturnsOkWithFailStatus(string invalidMode)
    {
        await using var factory = new WebApplicationFactory<Program>()
            .WithWebHostBuilder(builder =>
            {
                builder.UseEnvironment("Production");
                builder.UseSetting("Vault:Mode", invalidMode);
            });

        using var client = factory.CreateClient();

        var statusResponse = await client.GetAsync("/api/status");
        Assert.Equal(HttpStatusCode.OK, statusResponse.StatusCode);

        using var doc = JsonDocument.Parse(await statusResponse.Content.ReadAsStringAsync());
        Assert.Equal(invalidMode, doc.RootElement.GetProperty("mode").GetString());
        Assert.Equal("Fail", doc.RootElement.GetProperty("authStatus").GetString());
        Assert.Equal(string.Empty, doc.RootElement.GetProperty("effectiveSecretMessage").GetString());
        Assert.False(doc.RootElement.GetProperty("directVaultApiCalled").GetBoolean());
    }

    [Fact]
    public async Task PostHandlers_TestDirectAuthorizedUnauthorizedAndNoCert_WithAntiforgeryToken_RenderLiveResultAndTrace()
    {
        await using var factory = new WebApplicationFactory<Program>()
            .WithWebHostBuilder(builder =>
            {
                builder.UseEnvironment("Development");
                builder.ConfigureServices(services =>
                {
                    services.AddSingleton<IVaultDirectMtlsClient>(new StubDirectMtlsClient());
                });
            });

        using var client = factory.CreateClient();

        // 1. GET / to acquire antiforgery cookie and confirm only Mode 2 buttons are rendered
        var getResponse = await client.GetAsync("/");
        Assert.Equal(HttpStatusCode.OK, getResponse.StatusCode);
        var initialHtml = await getResponse.Content.ReadAsStringAsync();
        Assert.Contains("Test Direct mTLS (Authorized", initialHtml, StringComparison.Ordinal);
        Assert.Contains("Test Direct mTLS (Unauthorized", initialHtml, StringComparison.Ordinal);
        Assert.Contains("Test Direct mTLS (No Client Cert)", initialHtml, StringComparison.Ordinal);
        Assert.Contains("Refresh Status", initialHtml, StringComparison.Ordinal);

        // 2. POST ?handler=TestDirectAuthorized
        var authToken = ExtractAntiforgeryToken(initialHtml);
        using var authContent = new FormUrlEncodedContent(
        [
            new KeyValuePair<string, string>("__RequestVerificationToken", authToken)
        ]);
        var authResponse = await client.PostAsync("/?handler=TestDirectAuthorized", authContent);
        Assert.Equal(HttpStatusCode.OK, authResponse.StatusCode);
        var authHtml = await authResponse.Content.ReadAsStringAsync();

        Assert.Contains("Authorized Client Cert (Windows Store)", authHtml, StringComparison.Ordinal);
        Assert.Contains("Windows Store Integration Secret", authHtml, StringComparison.Ordinal);
        Assert.Contains("Cert Source: <strong>WindowsStore</strong>", authHtml, StringComparison.Ordinal);
        Assert.Contains("Live Test Diagnostic Trace", authHtml, StringComparison.Ordinal);

        // 3. POST ?handler=TestDirectUnauthorized
        var unauthToken = ExtractAntiforgeryToken(authHtml);
        using var unauthContent = new FormUrlEncodedContent(
        [
            new KeyValuePair<string, string>("__RequestVerificationToken", unauthToken)
        ]);
        var unauthResponse = await client.PostAsync("/?handler=TestDirectUnauthorized", unauthContent);
        Assert.Equal(HttpStatusCode.OK, unauthResponse.StatusCode);
        var unauthHtml = await unauthResponse.Content.ReadAsStringAsync();

        Assert.Contains("Unauthorized Client Cert (Windows Store)", unauthHtml, StringComparison.Ordinal);
        Assert.Contains("certificate not authorized", unauthHtml, StringComparison.Ordinal);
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
        Assert.Contains("Cert Source: <strong>None</strong>", noCertHtml, StringComparison.Ordinal);
        Assert.Contains("Fallback to appsettings.json", noCertHtml, StringComparison.Ordinal);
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

    private sealed class StubDirectMtlsClient : IVaultDirectMtlsClient
    {
        public Task<VaultDiagnosticResult> ExecuteAsync(
            VaultOptions options,
            VaultDirectTestMode testMode = VaultDirectTestMode.Authorized,
            CancellationToken cancellationToken = default)
        {
            var now = DateTimeOffset.UtcNow;
            var result = testMode switch
            {
                VaultDirectTestMode.Authorized => new VaultDiagnosticResult(
                    VaultAuthStatus.Pass,
                    VaultModes.DirectMtls,
                    "WindowsStore",
                    "Windows Store Integration Secret",
                    "HashiCorp Vault 1.21.4 KV v2",
                    DirectVaultApiCalled: true,
                    [new DiagnosticTraceStep("mTLS Auth Login", "Pass", 5, "Stubbed authorized login succeeded.", now)],
                    ErrorSummary: null),

                VaultDirectTestMode.Unauthorized => new VaultDiagnosticResult(
                    VaultAuthStatus.Fail,
                    VaultModes.DirectMtls,
                    "WindowsStore",
                    string.Empty,
                    string.Empty,
                    DirectVaultApiCalled: true,
                    [new DiagnosticTraceStep("mTLS Auth Login", "Fail", 4, "certificate not authorized", now)],
                    ErrorSummary: "certificate not authorized"),

                _ => new VaultDiagnosticResult(
                    VaultAuthStatus.Fail,
                    VaultModes.DirectMtls,
                    "None",
                    string.Empty,
                    string.Empty,
                    DirectVaultApiCalled: true,
                    [new DiagnosticTraceStep("Client Certificate Load", "Skipped", 0, "No client cert presented.", now)],
                    ErrorSummary: "client certificate required")
            };

            return Task.FromResult(result);
        }
    }
}
