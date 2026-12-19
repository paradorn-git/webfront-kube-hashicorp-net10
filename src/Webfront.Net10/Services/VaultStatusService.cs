using System.Text.Json;
using Microsoft.Extensions.Configuration;
using Microsoft.Extensions.Hosting;
using Microsoft.Extensions.Options;
using Webfront.Net10.Configuration;
using Webfront.Net10.Models;
using Webfront.Net10.Options;

namespace Webfront.Net10.Services;

public sealed class VaultStatusService : IVaultStatusService
{
    private readonly IConfiguration _configuration;
    private readonly IOptionsMonitor<VaultOptions> _vaultOptionsMonitor;
    private readonly IHostEnvironment _hostEnvironment;
    private readonly StartupVaultDiagnosticStore _diagnosticStore;

    public VaultStatusService(
        IConfiguration configuration,
        IOptionsMonitor<VaultOptions> vaultOptionsMonitor,
        IHostEnvironment hostEnvironment,
        StartupVaultDiagnosticStore diagnosticStore)
    {
        _configuration = configuration ?? throw new ArgumentNullException(nameof(configuration));
        _vaultOptionsMonitor = vaultOptionsMonitor ?? throw new ArgumentNullException(nameof(vaultOptionsMonitor));
        _hostEnvironment = hostEnvironment ?? throw new ArgumentNullException(nameof(hostEnvironment));
        _diagnosticStore = diagnosticStore ?? throw new ArgumentNullException(nameof(diagnosticStore));
    }

    public VaultDashboardSnapshot GetSnapshot()
    {
        var vaultOptions = _vaultOptionsMonitor.CurrentValue;
        var startupState = _diagnosticStore.GetState();

        var baselineSecretMessage = ReadBaselineSecretMessageFromAppSettings();
        var effectiveSecretMessage = _configuration[$"{AppSettingsOptions.SectionName}:{nameof(AppSettingsOptions.VaultSecretMessage)}"] ?? string.Empty;
        var effectiveSecretSource = _configuration[$"{AppSettingsOptions.SectionName}:{nameof(AppSettingsOptions.VaultSecretSource)}"] ?? string.Empty;

        if (!vaultOptions.TryParseMode(out var mode))
        {
            return new VaultDashboardSnapshot(
                EnvironmentName: _hostEnvironment.EnvironmentName,
                Mode: string.IsNullOrWhiteSpace(vaultOptions.Mode) ? "Invalid" : vaultOptions.Mode.Trim(),
                CertSource: "Unknown",
                VaultAddress: vaultOptions.Address,
                BaselineSecretMessage: baselineSecretMessage,
                EffectiveSecretMessage: effectiveSecretMessage,
                EffectiveSecretSource: effectiveSecretSource,
                AuthStatus: VaultAuthStatus.Fail,
                DirectVaultApiCalled: startupState.DirectVaultApiCalled,
                StartupTraceSteps: startupState.TraceSteps);
        }

        VaultAuthStatus authStatus;
        string effectiveCertSource;

        switch (mode)
        {
            case VaultMode.Local:
                authStatus = VaultAuthStatus.LocalDev;
                effectiveCertSource = "None";
                break;

            case VaultMode.DirectMtls:
                authStatus = startupState.AuthStatus == VaultAuthStatus.Pass && !string.IsNullOrWhiteSpace(effectiveSecretMessage)
                    ? VaultAuthStatus.Pass
                    : VaultAuthStatus.Fail;
                effectiveCertSource = VaultDirectMtlsClient.Pkcs12FileCertSource;
                break;

            default:
                authStatus = VaultAuthStatus.Fail;
                effectiveCertSource = "Unknown";
                break;
        }

        return new VaultDashboardSnapshot(
            EnvironmentName: _hostEnvironment.EnvironmentName,
            Mode: mode.ToString(),
            CertSource: effectiveCertSource,
            VaultAddress: vaultOptions.Address,
            BaselineSecretMessage: baselineSecretMessage,
            EffectiveSecretMessage: effectiveSecretMessage,
            EffectiveSecretSource: effectiveSecretSource,
            AuthStatus: authStatus,
            DirectVaultApiCalled: startupState.DirectVaultApiCalled,
            StartupTraceSteps: startupState.TraceSteps);
    }

    private string ReadBaselineSecretMessageFromAppSettings()
    {
        var appSettingsPath = Path.Combine(_hostEnvironment.ContentRootPath, "appsettings.json");
        if (!File.Exists(appSettingsPath))
        {
            return string.Empty;
        }

        try
        {
            using var stream = File.OpenRead(appSettingsPath);
            using var doc = JsonDocument.Parse(stream);

            if (doc.RootElement.TryGetProperty(AppSettingsOptions.SectionName, out var appSettings) &&
                appSettings.ValueKind == JsonValueKind.Object &&
                appSettings.TryGetProperty(nameof(AppSettingsOptions.VaultSecretMessage), out var secretProp) &&
                secretProp.ValueKind == JsonValueKind.String)
            {
                return secretProp.GetString() ?? string.Empty;
            }
        }
        catch (Exception ex) when (ex is IOException or JsonException or UnauthorizedAccessException)
        {
            return string.Empty;
        }

        return string.Empty;
    }
}
