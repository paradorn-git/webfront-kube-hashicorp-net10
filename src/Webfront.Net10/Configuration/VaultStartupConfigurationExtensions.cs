using Microsoft.AspNetCore.Builder;
using Microsoft.Extensions.Configuration;
using Microsoft.Extensions.DependencyInjection;
using Webfront.Net10.Models;
using Webfront.Net10.Options;
using Webfront.Net10.Services;

namespace Webfront.Net10.Configuration;

public static class VaultStartupConfigurationExtensions
{
    public static WebApplicationBuilder AddWebfrontVaultConfiguration(
        this WebApplicationBuilder builder,
        IVaultDirectMtlsClient? directMtlsClient = null,
        IVaultKubernetesAuthClient? kubernetesAuthClient = null)
    {
        ArgumentNullException.ThrowIfNull(builder);

        var diagnosticStore = new StartupVaultDiagnosticStore();
        builder.Services.AddSingleton(diagnosticStore);

        builder.Configuration.ConfigureWebfrontVault(
            builder.Environment.ContentRootPath,
            builder.Environment.EnvironmentName,
            diagnosticStore,
            directMtlsClient,
            kubernetesAuthClient);

        return builder;
    }

    public static IConfigurationBuilder ConfigureWebfrontVault(
        this IConfigurationBuilder configurationBuilder,
        string contentRootPath,
        string environmentName,
        StartupVaultDiagnosticStore diagnosticStore,
        IVaultDirectMtlsClient? directMtlsClient = null,
        IVaultKubernetesAuthClient? kubernetesAuthClient = null)
    {
        ArgumentNullException.ThrowIfNull(configurationBuilder);
        ArgumentNullException.ThrowIfNull(diagnosticStore);

        var existingConfig = configurationBuilder as IConfiguration ?? configurationBuilder.Build();
        var vaultOptions = new VaultOptions();
        existingConfig.GetSection(VaultOptions.SectionName).Bind(vaultOptions);

        if (!vaultOptions.TryParseMode(out var mode))
        {
            var error = $"Unrecognized Vault:Mode '{vaultOptions.Mode}'. Expected Local, VaultAgent, DirectMtls, or KubernetesAuth.";
            diagnosticStore.Update(new StartupVaultDiagnosticState(
                Mode: VaultMode.VaultAgent,
                CertSource: vaultOptions.CertSource,
                AuthStatus: VaultAuthStatus.Fail,
                DirectVaultApiCalled: false,
                TraceSteps:
                [
                    new DiagnosticTraceStep("Mode Resolution", "Fail", 0, error, DateTimeOffset.UtcNow),
                    new DiagnosticTraceStep("Result / Fallback", "Fail", 0, "Falling back to empty baseline secret (\"\").", DateTimeOffset.UtcNow)
                ],
                ErrorSummary: error,
                AgentFileInfo: null,
                CapturedAtUtc: DateTimeOffset.UtcNow));

            return configurationBuilder;
        }

        switch (mode)
        {
            case VaultMode.Local:
                ConfigureLocalMode(existingConfig, vaultOptions, environmentName, diagnosticStore);
                break;

            case VaultMode.VaultAgent:
                ConfigureVaultAgentMode(configurationBuilder, vaultOptions, contentRootPath, diagnosticStore);
                break;

            case VaultMode.DirectMtls:
                configurationBuilder.Add(new DirectMtlsConfigurationSource(
                    vaultOptions,
                    contentRootPath,
                    diagnosticStore,
                    directMtlsClient));
                break;

            case VaultMode.KubernetesAuth:
                configurationBuilder.Add(new KubernetesAuthConfigurationSource(
                    vaultOptions,
                    contentRootPath,
                    diagnosticStore,
                    kubernetesAuthClient));
                break;
        }

        return configurationBuilder;
    }

    private static void ConfigureLocalMode(
        IConfiguration existingConfig,
        VaultOptions vaultOptions,
        string environmentName,
        StartupVaultDiagnosticStore diagnosticStore)
    {
        var secretMessage = existingConfig[$"{AppSettingsOptions.SectionName}:{nameof(AppSettingsOptions.VaultSecretMessage)}"] ?? string.Empty;
        var secretSource = existingConfig[$"{AppSettingsOptions.SectionName}:{nameof(AppSettingsOptions.VaultSecretSource)}"] ?? string.Empty;
        var hasSecret = !string.IsNullOrWhiteSpace(secretMessage);

        var steps = new List<DiagnosticTraceStep>
        {
            new(
                "Mode Resolution",
                "Pass",
                0,
                $"Operating mode is Local (Environment='{environmentName}'). Zero Vault API calls will be made.",
                DateTimeOffset.UtcNow),
            new(
                "Local Configuration",
                hasSecret ? "Pass" : "Skipped",
                0,
                hasSecret
                    ? $"Local secret loaded from configuration (Source='{secretSource}')."
                    : "No local VaultSecretMessage configured; baseline empty value remains.",
                DateTimeOffset.UtcNow),
            new(
                "Result / Fallback",
                "LocalDev",
                0,
                "Running in Local Dev mode without Docker or Vault.",
                DateTimeOffset.UtcNow)
        };

        diagnosticStore.Update(new StartupVaultDiagnosticState(
            Mode: VaultMode.Local,
            CertSource: vaultOptions.CertSource,
            AuthStatus: VaultAuthStatus.LocalDev,
            DirectVaultApiCalled: false,
            TraceSteps: steps,
            ErrorSummary: null,
            AgentFileInfo: null,
            CapturedAtUtc: DateTimeOffset.UtcNow));
    }

    private static void ConfigureVaultAgentMode(
        IConfigurationBuilder configurationBuilder,
        VaultOptions vaultOptions,
        string contentRootPath,
        StartupVaultDiagnosticStore diagnosticStore)
    {
        var inspector = new VaultAgentFileInspector(contentRootPath);
        var fileInfo = inspector.Inspect(vaultOptions.AgentRenderedFilePath);

        if (!string.IsNullOrWhiteSpace(fileInfo.ResolvedPath))
        {
            var directory = Path.GetDirectoryName(fileInfo.ResolvedPath);
            if (!string.IsNullOrWhiteSpace(directory) && Directory.Exists(directory))
            {
                configurationBuilder.AddJsonFile(source =>
                {
                    source.Path = fileInfo.ResolvedPath;
                    source.Optional = true;
                    source.ReloadOnChange = true;
                    source.ResolveFileProvider();
                    source.OnLoadException = ctx => ctx.Ignore = true;
                });
            }
        }

        var authStatus = fileInfo.HasSecretMessage ? VaultAuthStatus.Pass : VaultAuthStatus.Fail;
        var steps = new List<DiagnosticTraceStep>
        {
            new(
                "Mode Resolution",
                "Pass",
                0,
                "Operating mode is VaultAgent. Application reads rendered JSON file and makes zero Vault API calls.",
                DateTimeOffset.UtcNow),
            new(
                "Vault Agent File Inspection",
                fileInfo.HasSecretMessage ? "Pass" : "Fail",
                0,
                fileInfo.Detail,
                DateTimeOffset.UtcNow),
            new(
                "Result / Fallback",
                authStatus == VaultAuthStatus.Pass ? "Pass" : "Fail",
                0,
                authStatus == VaultAuthStatus.Pass
                    ? "Vault Agent rendered secret loaded into IConfiguration (reloadOnChange=true)."
                    : "Vault Agent rendered secret unavailable; retaining empty baseline secret (\"\") from appsettings.json.",
                DateTimeOffset.UtcNow)
        };

        diagnosticStore.Update(new StartupVaultDiagnosticState(
            Mode: VaultMode.VaultAgent,
            CertSource: vaultOptions.CertSource,
            AuthStatus: authStatus,
            DirectVaultApiCalled: false,
            TraceSteps: steps,
            ErrorSummary: authStatus == VaultAuthStatus.Pass ? null : fileInfo.Detail,
            AgentFileInfo: fileInfo,
            CapturedAtUtc: DateTimeOffset.UtcNow));
    }
}
