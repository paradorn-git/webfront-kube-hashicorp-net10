using Microsoft.Extensions.Configuration;
using Webfront.Net10.Models;
using Webfront.Net10.Options;
using Webfront.Net10.Services;

namespace Webfront.Net10.Configuration;

public sealed class DirectMtlsConfigurationProvider : ConfigurationProvider
{
    private readonly DirectMtlsConfigurationSource _source;

    public DirectMtlsConfigurationProvider(DirectMtlsConfigurationSource source)
    {
        _source = source ?? throw new ArgumentNullException(nameof(source));
    }

    public override void Load()
    {
        var client = _source.DirectMtlsClient
            ?? new VaultDirectMtlsClient(new ClientCertificateLoader(_source.ContentRootPath));

        VaultDiagnosticResult result;
        try
        {
            result = Task.Run(() => client.ExecuteAsync(_source.Options, VaultDirectTestMode.Authorized))
                .GetAwaiter()
                .GetResult();
        }
        catch (Exception ex)
        {
            var error = $"Unexpected startup Direct mTLS error: {VaultDiagnosticHelpers.FormatExceptionDetail(ex, _source.Options.ClientPfxPassword, _source.Options.UnauthorizedPfxPassword)}";
            var steps = new List<DiagnosticTraceStep>
            {
                new("Direct mTLS Startup", "Fail", 0, error, DateTimeOffset.UtcNow),
                new("Result / Fallback", "Fail", 0, "Falling back to empty baseline secret (\"\").", DateTimeOffset.UtcNow)
            };

            result = new VaultDiagnosticResult(
                Status: VaultAuthStatus.Fail,
                Mode: VaultModes.DirectMtls,
                CertSource: VaultDirectMtlsClient.Pkcs12FileCertSource,
                SecretMessage: string.Empty,
                SecretSource: string.Empty,
                DirectVaultApiCalled: false,
                Steps: steps,
                ErrorSummary: error);
        }

        _source.DiagnosticStore.Update(new StartupVaultDiagnosticState(
            Mode: VaultMode.DirectMtls,
            CertSource: result.CertSource,
            AuthStatus: result.Status,
            DirectVaultApiCalled: result.DirectVaultApiCalled,
            TraceSteps: result.Steps,
            ErrorSummary: result.ErrorSummary,
            CapturedAtUtc: DateTimeOffset.UtcNow));

        var data = new Dictionary<string, string?>(StringComparer.OrdinalIgnoreCase);
        if (result.Status == VaultAuthStatus.Pass && !string.IsNullOrEmpty(result.SecretMessage))
        {
            data["AppSettings:VaultSecretMessage"] = result.SecretMessage;
            data["AppSettings:VaultSecretSource"] = result.SecretSource;
        }

        Data = data;
    }
}
