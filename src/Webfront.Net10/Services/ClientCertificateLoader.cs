using System.Diagnostics;
using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Hosting;
using Microsoft.Extensions.Logging;
using Microsoft.Extensions.Logging.Abstractions;
using Webfront.Net10.Models;
using Webfront.Net10.Options;

namespace Webfront.Net10.Services;

public sealed class ClientCertificateLoader : IClientCertificateLoader
{
    private readonly string _contentRootPath;
    private readonly ILogger<ClientCertificateLoader> _logger;

    [ActivatorUtilitiesConstructor]
    public ClientCertificateLoader(IHostEnvironment hostEnvironment, ILogger<ClientCertificateLoader> logger)
        : this(hostEnvironment.ContentRootPath, logger)
    {
    }

    public ClientCertificateLoader(string contentRootPath, ILogger<ClientCertificateLoader>? logger = null)
    {
        _contentRootPath = string.IsNullOrWhiteSpace(contentRootPath)
            ? Directory.GetCurrentDirectory()
            : Path.GetFullPath(contentRootPath);
        _logger = logger ?? NullLogger<ClientCertificateLoader>.Instance;
    }

    public string ResolvePath(string path)
    {
        if (string.IsNullOrWhiteSpace(path))
        {
            return string.Empty;
        }

        return Path.IsPathRooted(path)
            ? Path.GetFullPath(path)
            : Path.GetFullPath(Path.Combine(_contentRootPath, path));
    }

    public CertificateLoadResult LoadClientCertificate(
        VaultOptions options,
        VaultDirectTestMode testMode = VaultDirectTestMode.Authorized)
    {
        ArgumentNullException.ThrowIfNull(options);

        switch (testMode)
        {
            case VaultDirectTestMode.NoCert:
                return new CertificateLoadResult(
                    success: true,
                    certificate: null,
                    step: new DiagnosticTraceStep(
                        "Client Certificate Load",
                        "Skipped",
                        0,
                        "NoCert test mode selected; no client certificate will be presented to Vault.",
                        DateTimeOffset.UtcNow));

            case VaultDirectTestMode.Unauthorized:
                return LoadPkcs12FromFile(
                    options.UnauthorizedPfxPath,
                    options.UnauthorizedPfxPassword,
                    "Unauthorized Client Certificate (.pfx)");

            case VaultDirectTestMode.WindowsStore:
                return LoadFromWindowsStore(
                    options.CertThumbprint,
                    options.CertStoreLocation,
                    options.CertStoreName);

            case VaultDirectTestMode.Authorized:
            default:
                return options.ResolveCertSource() == VaultCertSource.WindowsStore
                    ? LoadFromWindowsStore(options.CertThumbprint, options.CertStoreLocation, options.CertStoreName)
                    : LoadPkcs12FromFile(options.ClientPfxPath, options.ClientPfxPassword, "Authorized Client Certificate (.pfx)");
        }
    }

    public CertificateLoadResult LoadPkcs12FromFile(string pfxPath, string? password, string label = "Client Certificate")
    {
        var sw = Stopwatch.StartNew();
        var resolvedPath = ResolvePath(pfxPath);

        if (string.IsNullOrWhiteSpace(resolvedPath))
        {
            sw.Stop();
            const string detail = "Client PFX path is not configured.";
            return Failure("Client Certificate Load", sw.ElapsedMilliseconds, detail);
        }

        if (!File.Exists(resolvedPath))
        {
            sw.Stop();
            var detail = $"{label} file was not found at '{resolvedPath}'.";
            return Failure("Client Certificate Load", sw.ElapsedMilliseconds, detail);
        }

        try
        {
            var certificate = X509CertificateLoader.LoadPkcs12FromFile(
                resolvedPath,
                password,
                X509KeyStorageFlags.DefaultKeySet);

            if (!certificate.HasPrivateKey)
            {
                certificate.Dispose();
                sw.Stop();
                var detail = $"{label} at '{resolvedPath}' does not contain a private key.";
                return Failure("Client Certificate Load", sw.ElapsedMilliseconds, detail);
            }

            sw.Stop();
            var info = $"{label} loaded from '{resolvedPath}' (Subject='{certificate.Subject}', Thumbprint={certificate.Thumbprint}, HasPrivateKey=True).";
            _logger.LogDebug("Loaded client certificate from {Path} with subject {Subject}", resolvedPath, certificate.Subject);

            return new CertificateLoadResult(
                success: true,
                certificate: certificate,
                step: new DiagnosticTraceStep("Client Certificate Load", "Pass", sw.ElapsedMilliseconds, info, DateTimeOffset.UtcNow));
        }
        catch (CryptographicException ex)
        {
            sw.Stop();
            var detail = $"Failed to load {label} at '{resolvedPath}': {ex.Message} (verify PFX format and password).";
            _logger.LogWarning(ex, "Cryptographic error loading client PFX from {Path}", resolvedPath);
            return Failure("Client Certificate Load", sw.ElapsedMilliseconds, detail);
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or NotSupportedException)
        {
            sw.Stop();
            var detail = $"Unable to read {label} at '{resolvedPath}': {ex.Message}";
            _logger.LogWarning(ex, "I/O error loading client PFX from {Path}", resolvedPath);
            return Failure("Client Certificate Load", sw.ElapsedMilliseconds, detail);
        }
    }

    public CertificateLoadResult LoadFromWindowsStore(string thumbprint, string storeLocation, string storeName)
    {
        var sw = Stopwatch.StartNew();

        var normalizedThumbprint = NormalizeThumbprint(thumbprint);
        if (string.IsNullOrEmpty(normalizedThumbprint))
        {
            sw.Stop();
            const string detail = "Windows Certificate Store thumbprint is empty.";
            return Failure("Client Certificate Load", sw.ElapsedMilliseconds, detail);
        }

        if (!normalizedThumbprint.All(Uri.IsHexDigit))
        {
            sw.Stop();
            const string detail = "Windows Certificate Store thumbprint contains non-hexadecimal characters.";
            return Failure("Client Certificate Load", sw.ElapsedMilliseconds, detail);
        }

        if (!TryParseStoreLocation(storeLocation, out var parsedLocation))
        {
            sw.Stop();
            var detail = $"Unsupported Windows Certificate Store location '{storeLocation}'. Expected 'LocalMachine' or 'CurrentUser'.";
            return Failure("Client Certificate Load", sw.ElapsedMilliseconds, detail);
        }

        var effectiveStoreName = string.IsNullOrWhiteSpace(storeName) ? "My" : storeName.Trim();

        try
        {
            using var store = Enum.TryParse<StoreName>(effectiveStoreName, ignoreCase: true, out var enumStoreName)
                ? new X509Store(enumStoreName, parsedLocation)
                : new X509Store(effectiveStoreName, parsedLocation);

            store.Open(OpenFlags.ReadOnly);
            var matches = store.Certificates.Find(
                X509FindType.FindByThumbprint,
                normalizedThumbprint,
                validOnly: false);

            if (matches.Count == 0)
            {
                sw.Stop();
                var detail = $"No certificate matching thumbprint '{normalizedThumbprint}' found in {parsedLocation}\\{effectiveStoreName}.";
                return Failure("Client Certificate Load", sw.ElapsedMilliseconds, detail);
            }

            var selected = matches[0];
            for (var i = 1; i < matches.Count; i++)
            {
                matches[i].Dispose();
            }

            if (!selected.HasPrivateKey)
            {
                selected.Dispose();
                sw.Stop();
                var detail = $"Certificate '{normalizedThumbprint}' in {parsedLocation}\\{effectiveStoreName} does not have an accessible private key.";
                return Failure("Client Certificate Load", sw.ElapsedMilliseconds, detail);
            }

            sw.Stop();
            var info = $"Loaded certificate from Windows Store {parsedLocation}\\{effectiveStoreName} (Subject='{selected.Subject}', Thumbprint={selected.Thumbprint}, HasPrivateKey=True).";
            return new CertificateLoadResult(
                success: true,
                certificate: selected,
                step: new DiagnosticTraceStep("Client Certificate Load", "Pass", sw.ElapsedMilliseconds, info, DateTimeOffset.UtcNow));
        }
        catch (Exception ex) when (ex is CryptographicException or UnauthorizedAccessException or PlatformNotSupportedException)
        {
            sw.Stop();
            var detail = $"Failed to open or read Windows Store {parsedLocation}\\{effectiveStoreName}: {ex.Message}";
            _logger.LogWarning(ex, "Error accessing Windows Certificate Store {Location}\\{StoreName}", parsedLocation, effectiveStoreName);
            return Failure("Client Certificate Load", sw.ElapsedMilliseconds, detail);
        }
    }

    public CertificateLoadResult LoadRootCaCertificate(string caCertPath)
    {
        var sw = Stopwatch.StartNew();
        var resolvedPath = ResolvePath(caCertPath);

        if (string.IsNullOrWhiteSpace(resolvedPath))
        {
            sw.Stop();
            return Failure("Root CA Load", sw.ElapsedMilliseconds, "Root CA certificate path is not configured.");
        }

        if (!File.Exists(resolvedPath))
        {
            sw.Stop();
            return Failure("Root CA Load", sw.ElapsedMilliseconds, $"Root CA certificate file was not found at '{resolvedPath}'.");
        }

        try
        {
            var rootCa = X509CertificateLoader.LoadCertificateFromFile(resolvedPath);
            sw.Stop();
            var info = $"Root CA loaded from '{resolvedPath}' (Subject='{rootCa.Subject}', Thumbprint={rootCa.Thumbprint}).";
            return new CertificateLoadResult(
                success: true,
                certificate: rootCa,
                step: new DiagnosticTraceStep("Root CA Load", "Pass", sw.ElapsedMilliseconds, info, DateTimeOffset.UtcNow));
        }
        catch (CryptographicException ex)
        {
            sw.Stop();
            var detail = $"Failed to parse Root CA certificate at '{resolvedPath}': {ex.Message}";
            _logger.LogWarning(ex, "Cryptographic error loading Root CA from {Path}", resolvedPath);
            return Failure("Root CA Load", sw.ElapsedMilliseconds, detail);
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or NotSupportedException)
        {
            sw.Stop();
            var detail = $"Unable to read Root CA certificate at '{resolvedPath}': {ex.Message}";
            _logger.LogWarning(ex, "I/O error loading Root CA from {Path}", resolvedPath);
            return Failure("Root CA Load", sw.ElapsedMilliseconds, detail);
        }
    }

    private static string NormalizeThumbprint(string? thumbprint)
    {
        if (string.IsNullOrWhiteSpace(thumbprint))
        {
            return string.Empty;
        }

        Span<char> buffer = stackalloc char[thumbprint.Length];
        var index = 0;
        foreach (var ch in thumbprint)
        {
            if (char.IsWhiteSpace(ch) || ch is ':' or '-' or '\u200E' or '\u200F')
            {
                continue;
            }

            buffer[index++] = char.ToUpperInvariant(ch);
        }

        return new string(buffer[..index]);
    }

    private static bool TryParseStoreLocation(string? storeLocation, out StoreLocation parsedLocation)
    {
        if (string.IsNullOrWhiteSpace(storeLocation))
        {
            parsedLocation = StoreLocation.LocalMachine;
            return true;
        }

        return Enum.TryParse(storeLocation.Trim(), ignoreCase: true, out parsedLocation);
    }

    private static CertificateLoadResult Failure(string stepName, long durationMs, string detail)
    {
        return new CertificateLoadResult(
            success: false,
            certificate: null,
            step: new DiagnosticTraceStep(stepName, "Fail", durationMs, detail, DateTimeOffset.UtcNow),
            errorDetail: detail);
    }
}
