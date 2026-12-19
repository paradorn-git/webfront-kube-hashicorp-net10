using System.Net;
using System.Text.Json;
using Microsoft.AspNetCore.Hosting;
using Microsoft.AspNetCore.Mvc.Testing;
using Microsoft.Extensions.Configuration;
using Microsoft.Extensions.FileProviders;
using Microsoft.Extensions.Hosting;
using Microsoft.Extensions.Options;
using Webfront.Net10.Configuration;
using Webfront.Net10.Models;
using Webfront.Net10.Options;
using Webfront.Net10.Services;

namespace Webfront.Net10.Tests;

public sealed class VaultConfigurationPipelineTests : IDisposable
{
    private readonly string _tempDir;

    public VaultConfigurationPipelineTests()
    {
        _tempDir = Path.Combine(Path.GetTempPath(), $"webfront-config-tests-{Guid.NewGuid():N}");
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
    public void LocalMode_MakesZeroVaultCallsAndPreservesLocalDevelopmentSecret()
    {
        WriteBaselineAppSettings();
        var diagnosticStore = new StartupVaultDiagnosticStore();

        var builder = new ConfigurationBuilder()
            .SetBasePath(_tempDir)
            .AddJsonFile("appsettings.json", optional: false)
            .AddInMemoryCollection(new Dictionary<string, string?>
            {
                ["Vault:Mode"] = VaultModes.Local,
                ["AppSettings:VaultSecretMessage"] = "[Local Dev] Loaded from appsettings.Development.json",
                ["AppSettings:VaultSecretSource"] = "appsettings.Development.json"
            });

        builder.ConfigureWebfrontVault(_tempDir, "Development", diagnosticStore);
        using var config = (ConfigurationRoot)builder.Build();

        var state = diagnosticStore.GetState();
        Assert.Equal(VaultMode.Local, state.Mode);
        Assert.Equal("None", state.CertSource);
        Assert.Equal(VaultAuthStatus.LocalDev, state.AuthStatus);
        Assert.False(state.DirectVaultApiCalled);
        Assert.Equal("[Local Dev] Loaded from appsettings.Development.json", config["AppSettings:VaultSecretMessage"]);
    }

    [Fact]
    public void DirectMtlsMode_WhenCertificateNotInStore_FallsBackToEmptyBaselineWithoutCrashing()
    {
        WriteBaselineAppSettings();
        var diagnosticStore = new StartupVaultDiagnosticStore();

        var builder = new ConfigurationBuilder()
            .SetBasePath(_tempDir)
            .AddJsonFile("appsettings.json", optional: false)
            .AddInMemoryCollection(new Dictionary<string, string?>
            {
                ["Vault:Mode"] = VaultModes.DirectMtls,
                ["Vault:Address"] = "https://127.0.0.1:59999",
                ["Vault:CertStoreLocation"] = "CurrentUser",
                ["Vault:CertStoreName"] = "My",
                ["Vault:CertThumbprint"] = "00112233445566778899AABBCCDDEEFF00112233",
                ["Vault:CaCertPath"] = "nonexistent-ca.crt"
            });

        builder.ConfigureWebfrontVault(_tempDir, "Production", diagnosticStore);
        using var config = (ConfigurationRoot)builder.Build();

        var state = diagnosticStore.GetState();
        Assert.Equal(VaultMode.DirectMtls, state.Mode);
        Assert.Equal("WindowsStore", state.CertSource);
        Assert.Equal(VaultAuthStatus.Fail, state.AuthStatus);
        Assert.Equal(string.Empty, config["AppSettings:VaultSecretMessage"]);
    }

    [Fact]
    public void DirectMtlsMode_WhenMockClientSucceeds_PopulatesEffectiveSecretInConfiguration()
    {
        WriteBaselineAppSettings();
        var diagnosticStore = new StartupVaultDiagnosticStore();
        var mockClient = new StubDirectMtlsClient(new VaultDiagnosticResult(
            Status: VaultAuthStatus.Pass,
            Mode: VaultModes.DirectMtls,
            CertSource: "WindowsStore",
            SecretMessage: "Direct mTLS Startup Secret",
            SecretSource: "HashiCorp Vault 1.21.4 KV v2",
            DirectVaultApiCalled: true,
            Steps:
            [
                new DiagnosticTraceStep("Result / Fallback", "Pass", 5, "Success", DateTimeOffset.UtcNow)
            ],
            ErrorSummary: null));

        var builder = new ConfigurationBuilder()
            .SetBasePath(_tempDir)
            .AddJsonFile("appsettings.json", optional: false)
            .AddInMemoryCollection(new Dictionary<string, string?>
            {
                ["Vault:Mode"] = VaultModes.DirectMtls
            });

        builder.ConfigureWebfrontVault(_tempDir, "Production", diagnosticStore, mockClient);
        using var config = (ConfigurationRoot)builder.Build();

        var state = diagnosticStore.GetState();
        Assert.Equal(VaultAuthStatus.Pass, state.AuthStatus);
        Assert.Equal("WindowsStore", state.CertSource);
        Assert.True(state.DirectVaultApiCalled);
        Assert.Equal("Direct mTLS Startup Secret", config["AppSettings:VaultSecretMessage"]);
        Assert.Equal("HashiCorp Vault 1.21.4 KV v2", config["AppSettings:VaultSecretSource"]);

        var statusService = CreateStatusService(config, diagnosticStore, new VaultOptions { Mode = VaultModes.DirectMtls });
        var snapshot = statusService.GetSnapshot();
        Assert.Equal(VaultAuthStatus.Pass, snapshot.AuthStatus);
        Assert.Equal("WindowsStore", snapshot.CertSource);
    }

    [Theory]
    [InlineData("UnsupportedMode")]
    [InlineData("Invalid")]
    [InlineData("99")]
    public void UnrecognizedOrNumericMode_FailsSafelyEvenIfPreviousStatePassed(string invalidMode)
    {
        WriteBaselineAppSettings();
        var diagnosticStore = new StartupVaultDiagnosticStore();

        var options = new VaultOptions { Mode = invalidMode };
        Assert.False(options.TryParseMode(out _));

        var builder = new ConfigurationBuilder()
            .SetBasePath(_tempDir)
            .AddJsonFile("appsettings.json", optional: false)
            .AddInMemoryCollection(new Dictionary<string, string?>
            {
                ["Vault:Mode"] = invalidMode
            });

        builder.ConfigureWebfrontVault(_tempDir, "Production", diagnosticStore);
        using var config = (ConfigurationRoot)builder.Build();

        var state = diagnosticStore.GetState();
        Assert.Equal(VaultAuthStatus.Fail, state.AuthStatus);
        Assert.False(state.DirectVaultApiCalled);
        Assert.Contains("Expected Local or DirectMtls.", state.ErrorSummary, StringComparison.Ordinal);
        Assert.Equal(string.Empty, config["AppSettings:VaultSecretMessage"]);

        // Ensure VaultStatusService independently rejects invalid/numeric modes even if startupStore passed.
        diagnosticStore.Update(state with { AuthStatus = VaultAuthStatus.Pass });
        var statusService = CreateStatusService(config, diagnosticStore, options);
        var snapshot = statusService.GetSnapshot();
        Assert.Equal(VaultAuthStatus.Fail, snapshot.AuthStatus);
        Assert.Equal(invalidMode, snapshot.Mode);
        Assert.Equal("Unknown", snapshot.CertSource);
    }

    [Fact]
    public async Task WebApp_DevelopmentEnvironment_ServesIndexAndApiStatusSnapshot()
    {
        await using var factory = new WebApplicationFactory<Program>()
            .WithWebHostBuilder(builder => builder.UseEnvironment("Development"));

        using var client = factory.CreateClient();

        var homeResponse = await client.GetAsync("/");
        Assert.Equal(HttpStatusCode.OK, homeResponse.StatusCode);

        var statusResponse = await client.GetAsync("/api/status");
        Assert.Equal(HttpStatusCode.OK, statusResponse.StatusCode);

        var json = await statusResponse.Content.ReadAsStringAsync();
        using var doc = JsonDocument.Parse(json);
        Assert.Equal("Development", doc.RootElement.GetProperty("environmentName").GetString());
        Assert.Equal("Local", doc.RootElement.GetProperty("mode").GetString());
        Assert.Equal("None", doc.RootElement.GetProperty("certSource").GetString());
        Assert.Equal("LocalDev", doc.RootElement.GetProperty("authStatus").GetString());
        Assert.Equal(string.Empty, doc.RootElement.GetProperty("baselineSecretMessage").GetString());
        Assert.Contains("Local Dev", doc.RootElement.GetProperty("effectiveSecretMessage").GetString(), StringComparison.Ordinal);
        Assert.False(doc.RootElement.GetProperty("directVaultApiCalled").GetBoolean());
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
                "Mode": "DirectMtls",
                "Address": "https://localhost:8200"
              }
            }
            """);
    }

    private VaultStatusService CreateStatusService(
        IConfiguration configuration,
        StartupVaultDiagnosticStore diagnosticStore,
        VaultOptions options)
    {
        return new VaultStatusService(
            configuration,
            new StaticOptionsMonitor<VaultOptions>(options),
            new StubHostEnvironment(_tempDir, "Production"),
            diagnosticStore);
    }

    private sealed class StubDirectMtlsClient : IVaultDirectMtlsClient
    {
        private readonly VaultDiagnosticResult _result;

        public StubDirectMtlsClient(VaultDiagnosticResult result) => _result = result;

        public Task<VaultDiagnosticResult> ExecuteAsync(
            VaultOptions options,
            VaultDirectTestMode testMode = VaultDirectTestMode.Authorized,
            CancellationToken cancellationToken = default) => Task.FromResult(_result);
    }

    private sealed class StaticOptionsMonitor<T> : IOptionsMonitor<T>
    {
        public StaticOptionsMonitor(T value) => CurrentValue = value;

        public T CurrentValue { get; }

        public T Get(string? name) => CurrentValue;

        public IDisposable? OnChange(Action<T, string?> listener) => null;
    }

    private sealed class StubHostEnvironment : IHostEnvironment
    {
        public StubHostEnvironment(string contentRootPath, string environmentName)
        {
            ContentRootPath = contentRootPath;
            EnvironmentName = environmentName;
            ApplicationName = "Webfront.Net10";
            ContentRootFileProvider = new PhysicalFileProvider(contentRootPath);
        }

        public string EnvironmentName { get; set; }
        public string ApplicationName { get; set; }
        public string ContentRootPath { get; set; }
        public IFileProvider ContentRootFileProvider { get; set; }
    }
}
