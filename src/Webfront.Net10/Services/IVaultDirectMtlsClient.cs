using Webfront.Net10.Models;
using Webfront.Net10.Options;

namespace Webfront.Net10.Services;

public interface IVaultDirectMtlsClient
{
    Task<VaultDiagnosticResult> ExecuteAsync(
        VaultOptions options,
        VaultDirectTestMode testMode = VaultDirectTestMode.Authorized,
        CancellationToken cancellationToken = default);
}
