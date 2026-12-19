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
    public void DirectMtlsMode_WhenVaultUnreachable_FallsBackToEmptyBaselineWithoutCrashing()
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
                ["Vault:ClientPfxPath"] = "nonexistent.pfx",
                ["Vault:CaCertPath"] = "nonexistent-ca.crt"
            });

        builder.ConfigureWebfrontVault(_tempDir, "Production", diagnosticStore);
        using var config = (ConfigurationRoot)builder.Build();

        var state = diagnosticStore.GetState();
        Assert.Equal(VaultMode.DirectMtls, state.Mode);
        Assert.Equal(VaultDirectMtlsClient.Pkcs12FileCertSource, state.CertSource);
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
            CertSource: VaultDirectMtlsClient.Pkcs12FileCertSource,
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
        Assert.Equal(VaultMode.DirectMtls, state.Mode);
        Assert.Equal(VaultDirectMtlsClient.Pkcs12FileCertSource, state.CertSource);
        Assert.Equal(VaultAuthStatus.Pass, state.AuthStatus);
        Assert.True(state.DirectVaultApiCalled);
        Assert.Equal("Direct mTLS Startup Secret", config["AppSettings:VaultSecretMessage"]);
        Assert.Equal("HashiCorp Vault 1.21.4 KV v2", config["AppSettings:VaultSecretSource"]);
    }

    [Theory]
    [InlineData("VaultAgent")]
    [InlineData("KubernetesAuth")]
    [InlineData("BogusMode")]
    [InlineData("99")]
    public void InvalidMode_IncludingUndefinedNumericEnum_IsRejectedWithFailStatus(string invalidMode)
    {
        var options = new VaultOptions { Mode = invalidMode };
        Assert.False(options.TryParseMode(out var parsed));
        Assert.Equal(default, parsed);

        WriteBaselineAppSettings();
        var diagnosticStore = new StartupVaultDiagnosticStore();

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
        Assert.Equal(VaultMode.DirectMtls, state.Mode);
        Assert.Equal("Unknown", state.CertSource);
        Assert.Equal(VaultAuthStatus.Fail, state.AuthStatus);
        Assert.False(state.DirectVaultApiCalled);
        Assert.Equal($"Unrecognized Vault:Mode '{invalidMode}'. Expected Local or DirectMtls.", state.ErrorSummary);

        var statusService = CreateStatusService(config, diagnosticStore, options);
        var snapshot = statusService.GetSnapshot();
        Assert.Equal(VaultAuthStatus.Fail, snapshot.AuthStatus);
        Assert.Equal(invalidMode, snapshot.Mode);
        Assert.Equal("Unknown", snapshot.CertSource);
    }

    [Theory]
    [InlineData("")]
    [InlineData("   ")]
    public void BlankMode_DefaultsToDirectMtls(string blankMode)
    {
        var options = new VaultOptions { Mode = blankMode };
        Assert.True(options.TryParseMode(out var parsed));
        Assert.Equal(VaultMode.DirectMtls, parsed);
        Assert.Equal(VaultMode.DirectMtls, options.ResolveMode());

        WriteBaselineAppSettings();
        var diagnosticStore = new StartupVaultDiagnosticStore();
        var mockClient = new StubDirectMtlsClient(new VaultDiagnosticResult(
            Status: VaultAuthStatus.Pass,
            Mode: VaultModes.DirectMtls,
            CertSource: VaultDirectMtlsClient.Pkcs12FileCertSource,
            SecretMessage: "Default Mode Secret",
            SecretSource: "HashiCorp Vault 1.21.4 KV v2",
            DirectVaultApiCalled: true,
            Steps: [],
            ErrorSummary: null));

        var builder = new ConfigurationBuilder()
            .SetBasePath(_tempDir)
            .AddJsonFile("appsettings.json", optional: false)
            .AddInMemoryCollection(new Dictionary<string, string?>
            {
                ["Vault:Mode"] = blankMode
            });

        builder.ConfigureWebfrontVault(_tempDir, "Production", diagnosticStore, mockClient);
        using var config = (ConfigurationRoot)builder.Build();

        var state = diagnosticStore.GetState();
        Assert.Equal(VaultMode.DirectMtls, state.Mode);
        Assert.Equal(VaultAuthStatus.Pass, state.AuthStatus);
        Assert.Equal("Default Mode Secret", config["AppSettings:VaultSecretMessage"]);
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
