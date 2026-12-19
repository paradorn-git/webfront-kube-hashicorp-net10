using System.Security.Cryptography.X509Certificates;
using Webfront.Net10.Models;
using Webfront.Net10.Options;

namespace Webfront.Net10.Services;

public sealed class CertificateLoadResult : IDisposable
{
    public CertificateLoadResult(
        bool success,
        X509Certificate2? certificate,
        DiagnosticTraceStep step,
        string? errorDetail = null)
    {
        Success = success;
        Certificate = certificate;
        Step = step;
        ErrorDetail = errorDetail;
    }

    public bool Success { get; }

    public X509Certificate2? Certificate { get; }

    public DiagnosticTraceStep Step { get; }

    public string? ErrorDetail { get; }

    public void Dispose()
    {
        Certificate?.Dispose();
    }
}

public interface IClientCertificateLoader
{
    string ResolvePath(string path);

    CertificateLoadResult LoadClientCertificate(
        VaultOptions options,
        VaultDirectTestMode testMode = VaultDirectTestMode.Authorized);

    CertificateLoadResult LoadPkcs12FromFile(string pfxPath, string? password, string label = "Client Certificate");

    CertificateLoadResult LoadFromWindowsStore(string thumbprint, string storeLocation, string storeName);

    CertificateLoadResult LoadRootCaCertificate(string caCertPath);
}
