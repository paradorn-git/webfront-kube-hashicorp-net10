using Microsoft.Extensions.Configuration;
using Webfront.Net10.Options;
using Webfront.Net10.Services;

namespace Webfront.Net10.Configuration;

public sealed class KubernetesAuthConfigurationSource : IConfigurationSource
{
    public KubernetesAuthConfigurationSource(
        VaultOptions options,
        string contentRootPath,
        StartupVaultDiagnosticStore diagnosticStore,
        IVaultKubernetesAuthClient? kubernetesAuthClient = null)
    {
        Options = options ?? throw new ArgumentNullException(nameof(options));
        ContentRootPath = string.IsNullOrWhiteSpace(contentRootPath)
            ? Directory.GetCurrentDirectory()
            : Path.GetFullPath(contentRootPath);
        DiagnosticStore = diagnosticStore ?? throw new ArgumentNullException(nameof(diagnosticStore));
        KubernetesAuthClient = kubernetesAuthClient;
    }

    public VaultOptions Options { get; }

    public string ContentRootPath { get; }

    public StartupVaultDiagnosticStore DiagnosticStore { get; }

    public IVaultKubernetesAuthClient? KubernetesAuthClient { get; }

    public IConfigurationProvider Build(IConfigurationBuilder builder)
    {
        return new KubernetesAuthConfigurationProvider(this);
    }
}
