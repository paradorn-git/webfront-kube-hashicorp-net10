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
        IVaultDirectMtlsClient? directMtlsClient = null)
    {
        ArgumentNullException.ThrowIfNull(builder);

        var diagnosticStore = new StartupVaultDiagnosticStore();
        builder.Services.AddSingleton(diagnosticStore);

        builder.Configuration.ConfigureWebfrontVault(
            builder.Environment.ContentRootPath,
            builder.Environment.EnvironmentName,
            diagnosticStore,
            directMtlsClient);

        return builder;
    }

    public static IConfigurationBuilder ConfigureWebfrontVault(
        this IConfigurationBuilder configurationBuilder,
        string contentRootPath,
        string environmentName,
        StartupVaultDiagnosticStore diagnosticStore,
        IVaultDirectMtlsClient? directMtlsClient = null)
    {
        ArgumentNullException.ThrowIfNull(configurationBuilder);
        ArgumentNullException.ThrowIfNull(diagnosticStore);

        var existingConfig = configurationBuilder as IConfiguration ?? configurationBuilder.Build();
        var vaultOptions = new VaultOptions();
        existingConfig.GetSection(VaultOptions.SectionName).Bind(vaultOptions);

        if (!vaultOptions.TryParseMode(out var mode))
        {
            var error = $"Unrecognized Vault:Mode '{vaultOptions.Mode}'. Expected Local or DirectMtls.";
            diagnosticStore.Update(new StartupVaultDiagnosticState(
                Mode: VaultMode.DirectMtls,
                CertSource: VaultDirectMtlsClient.WindowsStoreCertSource,
                AuthStatus: VaultAuthStatus.Fail,
                DirectVaultApiCalled: false,
                TraceSteps:
                [
                    new DiagnosticTraceStep("Mode Resolution", "Fail", 0, error, DateTimeOffset.UtcNow),
                    new DiagnosticTraceStep("Result / Fallback", "Fail", 0, "Falling back to empty baseline secret (\"\").", DateTimeOffset.UtcNow)
                ],
                ErrorSummary: error,
                CapturedAtUtc: DateTimeOffset.UtcNow));

            return configurationBuilder;
        }

        switch (mode)
        {
            case VaultMode.Local:
                ConfigureLocalMode(existingConfig, environmentName, diagnosticStore);
                break;

            case VaultMode.DirectMtls:
                configurationBuilder.Add(new DirectMtlsConfigurationSource(
                    vaultOptions,
                    contentRootPath,
                    diagnosticStore,
                    directMtlsClient));
                break;
        }

        return configurationBuilder;
    }

    private static void ConfigureLocalMode(
        IConfiguration existingConfig,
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
            CertSource: "None",
            AuthStatus: VaultAuthStatus.LocalDev,
            DirectVaultApiCalled: false,
            TraceSteps: steps,
            ErrorSummary: null,
            CapturedAtUtc: DateTimeOffset.UtcNow));
    }
}
