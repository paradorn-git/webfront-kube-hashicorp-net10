using Microsoft.Extensions.Configuration;
using Webfront.Net10.Options;
using Webfront.Net10.Services;

namespace Webfront.Net10.Configuration;

public sealed class DirectMtlsConfigurationSource : IConfigurationSource
{
    public DirectMtlsConfigurationSource(
        VaultOptions options,
        string contentRootPath,
        StartupVaultDiagnosticStore diagnosticStore,
        IVaultDirectMtlsClient? directMtlsClient = null)
    {
        Options = options ?? throw new ArgumentNullException(nameof(options));
        ContentRootPath = string.IsNullOrWhiteSpace(contentRootPath)
            ? Directory.GetCurrentDirectory()
            : Path.GetFullPath(contentRootPath);
        DiagnosticStore = diagnosticStore ?? throw new ArgumentNullException(nameof(diagnosticStore));
        DirectMtlsClient = directMtlsClient;
    }

    public VaultOptions Options { get; }

    public string ContentRootPath { get; }

    public StartupVaultDiagnosticStore DiagnosticStore { get; }

    public IVaultDirectMtlsClient? DirectMtlsClient { get; }

    public IConfigurationProvider Build(IConfigurationBuilder builder)
    {
        return new DirectMtlsConfigurationProvider(this);
    }
}
