namespace Webfront.Net10.Models;

public sealed record VaultDiagnosticResult(
    VaultAuthStatus Status,
    string Mode,
    string CertSource,
    string SecretMessage,
    string SecretSource,
    bool DirectVaultApiCalled,
    IReadOnlyList<DiagnosticTraceStep> Steps,
    string? ErrorSummary);
