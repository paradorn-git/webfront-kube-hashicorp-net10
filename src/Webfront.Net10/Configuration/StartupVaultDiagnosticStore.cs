using Webfront.Net10.Models;
using Webfront.Net10.Options;
using Webfront.Net10.Services;

namespace Webfront.Net10.Configuration;

public sealed record StartupVaultDiagnosticState(
    VaultMode Mode,
    string CertSource,
    VaultAuthStatus AuthStatus,
    bool DirectVaultApiCalled,
    IReadOnlyList<DiagnosticTraceStep> TraceSteps,
    string? ErrorSummary,
    DateTimeOffset CapturedAtUtc);

public sealed class StartupVaultDiagnosticStore
{
    private readonly Lock _sync = new();

    private StartupVaultDiagnosticState _state = new(
        Mode: VaultMode.DirectMtls,
        CertSource: VaultDirectMtlsClient.WindowsStoreCertSource,
        AuthStatus: VaultAuthStatus.Fail,
        DirectVaultApiCalled: false,
        TraceSteps: Array.Empty<DiagnosticTraceStep>(),
        ErrorSummary: "Startup diagnostics have not been captured yet.",
        CapturedAtUtc: DateTimeOffset.UtcNow);

    public void Update(StartupVaultDiagnosticState state)
    {
        ArgumentNullException.ThrowIfNull(state);
        lock (_sync)
        {
            _state = state;
        }
    }

    public StartupVaultDiagnosticState GetState()
    {
        lock (_sync)
        {
            return _state;
        }
    }
}
