namespace Webfront.Net10.Models;

public sealed record VaultDashboardSnapshot(
    string EnvironmentName,
    string Mode,
    string VaultAddress,
    string BaselineSecretMessage,
    string EffectiveSecretMessage,
    string EffectiveSecretSource,
    VaultAuthStatus AuthStatus,
    bool DirectVaultApiCalled,
    IReadOnlyList<DiagnosticTraceStep> StartupTraceSteps,
    VaultAgentFileInfo? AgentFileInfo);
