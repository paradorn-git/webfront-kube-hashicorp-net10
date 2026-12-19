using Webfront.Net10.Models;
using Webfront.Net10.Options;

namespace Webfront.Net10.Services;

public interface IVaultKubernetesAuthClient
{
    Task<VaultDiagnosticResult> ExecuteAsync(
        VaultOptions options,
        VaultKubernetesTestMode testMode = VaultKubernetesTestMode.Authorized,
        CancellationToken cancellationToken = default);
}
