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
        Assert.Equal(VaultAuthStatus.LocalDev, state.AuthStatus);
        Assert.False(state.DirectVaultApiCalled);
        Assert.Equal("[Local Dev] Loaded from appsettings.Development.json", config["AppSettings:VaultSecretMessage"]);
    }

    [Fact]
    public void VaultAgentMode_ValidRenderedFile_LoadsSecretWithoutCallingVaultApi()
    {
        WriteBaselineAppSettings();
        var agentFile = Path.Combine(_tempDir, "appsettings.vault.json");
        File.WriteAllText(agentFile, """
            {
              "AppSettings": {
                "VaultSecretMessage": "Secret rendered by Vault Agent!",
                "VaultSecretSource": "HashiCorp Vault 1.21.4 KV v2",
                "VaultServiceIdentity": "webfront-net10.iis.local",
                "VaultRenderedBy": "HashiCorp Vault Agent 1.21.4"
              }
            }
            """);

        var diagnosticStore = new StartupVaultDiagnosticStore();
        var builder = new ConfigurationBuilder()
            .SetBasePath(_tempDir)
            .AddJsonFile("appsettings.json", optional: false)
            .AddInMemoryCollection(new Dictionary<string, string?>
            {
                ["Vault:Mode"] = VaultModes.VaultAgent,
                ["Vault:AgentRenderedFilePath"] = "appsettings.vault.json"
            });

        builder.ConfigureWebfrontVault(_tempDir, "Production", diagnosticStore);
        using var config = (ConfigurationRoot)builder.Build();

        var state = diagnosticStore.GetState();
        Assert.Equal(VaultMode.VaultAgent, state.Mode);
        Assert.Equal(VaultAuthStatus.Pass, state.AuthStatus);
        Assert.False(state.DirectVaultApiCalled);
        Assert.Equal("Secret rendered by Vault Agent!", config["AppSettings:VaultSecretMessage"]);
        Assert.NotNull(state.AgentFileInfo);
        Assert.True(state.AgentFileInfo.Exists);
        Assert.True(state.AgentFileInfo.IsValidJson);
        Assert.True(state.AgentFileInfo.HasSecretMessage);
    }

    [Fact]
    public void VaultAgentMode_MissingRenderedFile_FallsBackToEmptyBaselineAndFailStatus()
    {
        WriteBaselineAppSettings();
        var diagnosticStore = new StartupVaultDiagnosticStore();

        var builder = new ConfigurationBuilder()
            .SetBasePath(_tempDir)
            .AddJsonFile("appsettings.json", optional: false)
            .AddInMemoryCollection(new Dictionary<string, string?>
            {
                ["Vault:Mode"] = VaultModes.VaultAgent,
                ["Vault:AgentRenderedFilePath"] = "missing.appsettings.vault.json"
            });

        builder.ConfigureWebfrontVault(_tempDir, "Production", diagnosticStore);
        using var config = (ConfigurationRoot)builder.Build();

        var statusService = CreateStatusService(config, diagnosticStore, new VaultOptions
        {
            Mode = VaultModes.VaultAgent,
            AgentRenderedFilePath = "missing.appsettings.vault.json"
        });

        var snapshot = statusService.GetSnapshot();
        Assert.Equal(VaultAuthStatus.Fail, snapshot.AuthStatus);
        Assert.False(snapshot.DirectVaultApiCalled);
        Assert.Equal(string.Empty, snapshot.BaselineSecretMessage);
        Assert.Equal(string.Empty, snapshot.EffectiveSecretMessage);
        Assert.NotNull(snapshot.AgentFileInfo);
        Assert.False(snapshot.AgentFileInfo.Exists);
    }

    [Fact]
    public void VaultAgentMode_MalformedJsonRenderedFile_FallsBackToEmptyBaselineAndFailStatus()
    {
        WriteBaselineAppSettings();
        var agentFile = Path.Combine(_tempDir, "appsettings.vault.json");
        File.WriteAllText(agentFile, "{ this is not valid JSON");

        var diagnosticStore = new StartupVaultDiagnosticStore();
        var builder = new ConfigurationBuilder()
            .SetBasePath(_tempDir)
            .AddJsonFile("appsettings.json", optional: false)
            .AddInMemoryCollection(new Dictionary<string, string?>
            {
                ["Vault:Mode"] = VaultModes.VaultAgent,
                ["Vault:AgentRenderedFilePath"] = "appsettings.vault.json"
            });

        builder.ConfigureWebfrontVault(_tempDir, "Production", diagnosticStore);
        using var config = (ConfigurationRoot)builder.Build();

        var statusService = CreateStatusService(config, diagnosticStore, new VaultOptions
        {
            Mode = VaultModes.VaultAgent,
            AgentRenderedFilePath = "appsettings.vault.json"
        });

        var snapshot = statusService.GetSnapshot();
        Assert.Equal(VaultAuthStatus.Fail, snapshot.AuthStatus);
        Assert.False(snapshot.DirectVaultApiCalled);
        Assert.Equal(string.Empty, snapshot.EffectiveSecretMessage);
        Assert.NotNull(snapshot.AgentFileInfo);
        Assert.True(snapshot.AgentFileInfo.Exists);
        Assert.False(snapshot.AgentFileInfo.IsValidJson);
        Assert.False(snapshot.AgentFileInfo.HasSecretMessage);
    }

    [Fact]
    public void VaultAgentMode_EmptySecretValue_FallsBackToEmptyBaselineAndFailStatus()
    {
        WriteBaselineAppSettings();
        var agentFile = Path.Combine(_tempDir, "appsettings.vault.json");
        File.WriteAllText(agentFile, """
            {
              "AppSettings": {
                "VaultSecretMessage": "   ",
                "VaultSecretSource": "HashiCorp Vault Agent"
              }
            }
            """);

        var diagnosticStore = new StartupVaultDiagnosticStore();
        var builder = new ConfigurationBuilder()
            .SetBasePath(_tempDir)
            .AddJsonFile("appsettings.json", optional: false)
            .AddInMemoryCollection(new Dictionary<string, string?>
            {
                ["Vault:Mode"] = VaultModes.VaultAgent,
                ["Vault:AgentRenderedFilePath"] = "appsettings.vault.json"
            });

        builder.ConfigureWebfrontVault(_tempDir, "Production", diagnosticStore);
        using var config = (ConfigurationRoot)builder.Build();

        var state = diagnosticStore.GetState();
        Assert.Equal(VaultAuthStatus.Fail, state.AuthStatus);
        Assert.False(state.DirectVaultApiCalled);
        Assert.NotNull(state.AgentFileInfo);
        Assert.True(state.AgentFileInfo.IsValidJson);
        Assert.False(state.AgentFileInfo.HasSecretMessage);

        var statusService = CreateStatusService(config, diagnosticStore, new VaultOptions
        {
            Mode = VaultModes.VaultAgent,
            AgentRenderedFilePath = "appsettings.vault.json"
        });

        var snapshot = statusService.GetSnapshot();
        Assert.Equal(VaultAuthStatus.Fail, snapshot.AuthStatus);
        Assert.False(snapshot.DirectVaultApiCalled);
    }

    [Fact]
    public async Task VaultAgentMode_HotReloadFileUpdate_ReflectsUpdatedSecretAndPassStatusImmediately()
    {
        WriteBaselineAppSettings();
        var agentFile = Path.Combine(_tempDir, "appsettings.vault.json");
        File.WriteAllText(agentFile, """
            {
              "AppSettings": {
                "VaultSecretMessage": "Initial Vault Agent Secret",
                "VaultSecretSource": "Vault Agent v1"
              }
            }
            """);

        var diagnosticStore = new StartupVaultDiagnosticStore();
        var builder = new ConfigurationBuilder()
            .SetBasePath(_tempDir)
            .AddJsonFile("appsettings.json", optional: false)
            .AddInMemoryCollection(new Dictionary<string, string?>
            {
                ["Vault:Mode"] = VaultModes.VaultAgent,
                ["Vault:AgentRenderedFilePath"] = "appsettings.vault.json"
            });

        builder.ConfigureWebfrontVault(_tempDir, "Production", diagnosticStore);
        using var config = (ConfigurationRoot)builder.Build();

        Assert.Equal("Initial Vault Agent Secret", config["AppSettings:VaultSecretMessage"]);

        var reloadTcs = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        using var registration = config.GetReloadToken().RegisterChangeCallback(_ => reloadTcs.TrySetResult(), null);

        File.WriteAllText(agentFile, """
            {
              "AppSettings": {
                "VaultSecretMessage": "Rotated Vault Agent Secret v2",
                "VaultSecretSource": "Vault Agent v2"
              }
            }
            """);

        var completedTask = await Task.WhenAny(reloadTcs.Task, Task.Delay(TimeSpan.FromSeconds(5)));
        Assert.Same(reloadTcs.Task, completedTask);
        Assert.Equal("Rotated Vault Agent Secret v2", config["AppSettings:VaultSecretMessage"]);

        var statusService = CreateStatusService(config, diagnosticStore, new VaultOptions
        {
            Mode = VaultModes.VaultAgent,
            AgentRenderedFilePath = "appsettings.vault.json"
        });

        var snapshot = statusService.GetSnapshot();
        Assert.Equal(VaultAuthStatus.Pass, snapshot.AuthStatus);
        Assert.Equal("Rotated Vault Agent Secret v2", snapshot.EffectiveSecretMessage);
        Assert.False(snapshot.DirectVaultApiCalled);

        // Delete rendered file -> live inspector reports Fail immediately without any Vault API call
        File.Delete(agentFile);
        var afterDeleteSnapshot = statusService.GetSnapshot();
        Assert.Equal(VaultAuthStatus.Fail, afterDeleteSnapshot.AuthStatus);
        Assert.False(afterDeleteSnapshot.DirectVaultApiCalled);
        Assert.NotNull(afterDeleteSnapshot.AgentFileInfo);
        Assert.False(afterDeleteSnapshot.AgentFileInfo.Exists);
    }

    [Theory]
    [InlineData("UnsupportedMode")]
    [InlineData("Invalid")]
    [InlineData("99")]
    public void UnrecognizedMode_FailsSafelyWithoutCallingVaultApi(string invalidMode)
    {
        WriteBaselineAppSettings();
        var agentFile = Path.Combine(_tempDir, "appsettings.vault.json");
        File.WriteAllText(agentFile, """
            {
              "AppSettings": {
                "VaultSecretMessage": "Should not be loaded for invalid mode"
              }
            }
            """);

        var diagnosticStore = new StartupVaultDiagnosticStore();
        var builder = new ConfigurationBuilder()
            .SetBasePath(_tempDir)
            .AddJsonFile("appsettings.json", optional: false)
            .AddInMemoryCollection(new Dictionary<string, string?>
            {
                ["Vault:Mode"] = invalidMode,
                ["Vault:AgentRenderedFilePath"] = "appsettings.vault.json"
            });

        builder.ConfigureWebfrontVault(_tempDir, "Production", diagnosticStore);
        using var config = (ConfigurationRoot)builder.Build();

        var state = diagnosticStore.GetState();
        Assert.Equal(VaultAuthStatus.Fail, state.AuthStatus);
        Assert.False(state.DirectVaultApiCalled);
        Assert.Equal("Expected Local or VaultAgent.", state.ErrorSummary?.Split(". ", 2).ElementAtOrDefault(1));
        Assert.Equal(string.Empty, config["AppSettings:VaultSecretMessage"]);

        var statusService = CreateStatusService(config, diagnosticStore, new VaultOptions
        {
            Mode = invalidMode,
            AgentRenderedFilePath = "appsettings.vault.json"
        });

        var snapshot = statusService.GetSnapshot();
        Assert.Equal(VaultAuthStatus.Fail, snapshot.AuthStatus);
        Assert.Equal(invalidMode, snapshot.Mode);
        Assert.False(snapshot.DirectVaultApiCalled);
        Assert.Null(snapshot.AgentFileInfo);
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
        Assert.Equal("LocalDev", doc.RootElement.GetProperty("authStatus").GetString());
        Assert.Equal(string.Empty, doc.RootElement.GetProperty("baselineSecretMessage").GetString());
        Assert.Contains("Local Dev", doc.RootElement.GetProperty("effectiveSecretMessage").GetString(), StringComparison.Ordinal);
        Assert.False(doc.RootElement.GetProperty("directVaultApiCalled").GetBoolean());
        Assert.False(doc.RootElement.TryGetProperty("certSource", out _));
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

    private VaultStatusService CreateStatusService(
        IConfiguration configuration,
        StartupVaultDiagnosticStore diagnosticStore,
        VaultOptions options)
    {
        return new VaultStatusService(
            configuration,
            new StaticOptionsMonitor<VaultOptions>(options),
            new StubHostEnvironment(_tempDir, "Production"),
            new VaultAgentFileInspector(_tempDir),
            diagnosticStore);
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
