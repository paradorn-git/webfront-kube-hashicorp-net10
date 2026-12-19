using System.Diagnostics;
using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;
using System.Text;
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

        return testMode switch
        {
            VaultDirectTestMode.NoCert => new CertificateLoadResult(
                success: true,
                certificate: null,
                step: new DiagnosticTraceStep(
                    "Client Certificate Load",
                    "Skipped",
                    0,
                    "NoCert test mode selected; no client certificate will be presented to Vault.",
                    DateTimeOffset.UtcNow)),

            VaultDirectTestMode.Unauthorized => LoadFromWindowsStore(
                options.UnauthorizedCertThumbprint,
                options.UnauthorizedCertSubjectName,
                options.CertStoreLocation,
                options.CertStoreName),

            _ => LoadFromWindowsStore(
                options.CertThumbprint,
                options.CertSubjectName,
                options.CertStoreLocation,
                options.CertStoreName)
        };
    }

    public CertificateLoadResult LoadFromWindowsStore(
        string? thumbprint,
        string? subjectName,
        string storeLocation,
        string storeName)
    {
        var sw = Stopwatch.StartNew();

        if (!TryParseStoreLocation(storeLocation, out var parsedLocation))
        {
            sw.Stop();
            var detail = $"Unsupported Windows Certificate Store location '{storeLocation}'. Expected 'LocalMachine' or 'CurrentUser'.";
            return Failure("Client Certificate Load", sw.ElapsedMilliseconds, detail);
        }

        var effectiveStoreName = string.IsNullOrWhiteSpace(storeName) ? "My" : storeName.Trim();
        var hasThumbprint = !string.IsNullOrWhiteSpace(thumbprint);
        var hasSubjectName = !string.IsNullOrWhiteSpace(subjectName);

        if (!hasThumbprint && !hasSubjectName)
        {
            sw.Stop();
            const string detail = "Neither a Windows Certificate Store thumbprint nor a subject CN is configured.";
            return Failure("Client Certificate Load", sw.ElapsedMilliseconds, detail);
        }

        if (hasThumbprint)
        {
            var normalizedThumbprint = NormalizeThumbprint(thumbprint);
            if (string.IsNullOrEmpty(normalizedThumbprint))
            {
                sw.Stop();
                const string detail = "Windows Certificate Store thumbprint is empty after normalization.";
                return Failure("Client Certificate Load", sw.ElapsedMilliseconds, detail);
            }

            if (!normalizedThumbprint.All(Uri.IsHexDigit))
            {
                sw.Stop();
                const string detail = "Windows Certificate Store thumbprint contains non-hexadecimal characters.";
                return Failure("Client Certificate Load", sw.ElapsedMilliseconds, detail);
            }

            return LoadByThumbprint(parsedLocation, effectiveStoreName, normalizedThumbprint, sw);
        }

        var targetSubject = subjectName!.Trim();
        return LoadBySubjectName(parsedLocation, effectiveStoreName, targetSubject, sw);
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

    internal static X509Certificate2? SelectBestCertificateBySubject(
        IEnumerable<X509Certificate2> candidates,
        string subjectName,
        DateTimeOffset nowUtc)
    {
        ArgumentNullException.ThrowIfNull(candidates);

        var targetCn = ExtractCommonName(subjectName);
        var candidateList = candidates.ToList();

        X509Certificate2? selected = null;
        if (!string.IsNullOrEmpty(targetCn))
        {
            foreach (var cert in candidateList)
            {
                if (!cert.HasPrivateKey)
                {
                    continue;
                }

                var certCn = cert.GetNameInfo(X509NameType.SimpleName, forIssuer: false);
                if (!string.Equals(certCn, targetCn, StringComparison.OrdinalIgnoreCase))
                {
                    continue;
                }

                var notBeforeUtc = new DateTimeOffset(cert.NotBefore.ToUniversalTime(), TimeSpan.Zero);
                var notAfterUtc = new DateTimeOffset(cert.NotAfter.ToUniversalTime(), TimeSpan.Zero);
                if (notBeforeUtc > nowUtc || nowUtc > notAfterUtc)
                {
                    continue;
                }

                if (selected is null || ComparePreferred(cert, selected) > 0)
                {
                    selected = cert;
                }
            }
        }

        foreach (var cert in candidateList)
        {
            if (!ReferenceEquals(cert, selected))
            {
                cert.Dispose();
            }
        }

        return selected;
    }

    internal static string NormalizeThumbprint(string? thumbprint)
    {
        if (string.IsNullOrWhiteSpace(thumbprint))
        {
            return string.Empty;
        }

        var builder = new StringBuilder(thumbprint.Length);
        foreach (var ch in thumbprint)
        {
            if (char.IsWhiteSpace(ch) || ch is ':' or '-' or '\u200E' or '\u200F')
            {
                continue;
            }

            builder.Append(char.ToUpperInvariant(ch));
        }

        return builder.ToString();
    }

    private CertificateLoadResult LoadByThumbprint(
        StoreLocation parsedLocation,
        string effectiveStoreName,
        string normalizedThumbprint,
        Stopwatch sw)
    {
        try
        {
            using var store = OpenStore(parsedLocation, effectiveStoreName);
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
            var info = $"Loaded certificate from Windows Store {parsedLocation}\\{effectiveStoreName} by thumbprint (Subject='{selected.Subject}', Thumbprint={selected.Thumbprint}, HasPrivateKey=True).";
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

    private CertificateLoadResult LoadBySubjectName(
        StoreLocation parsedLocation,
        string effectiveStoreName,
        string targetSubject,
        Stopwatch sw)
    {
        try
        {
            using var store = OpenStore(parsedLocation, effectiveStoreName);
            var searchCn = ExtractCommonName(targetSubject);
            var matches = store.Certificates.Find(
                X509FindType.FindBySubjectName,
                searchCn,
                validOnly: false);

            var selected = SelectBestCertificateBySubject(matches, searchCn, DateTimeOffset.UtcNow);
            if (selected is null)
            {
                sw.Stop();
                var detail = $"No valid certificate with exact CN '{searchCn}' and accessible private key found in {parsedLocation}\\{effectiveStoreName}.";
                return Failure("Client Certificate Load", sw.ElapsedMilliseconds, detail);
            }

            sw.Stop();
            var info = $"Loaded certificate from Windows Store {parsedLocation}\\{effectiveStoreName} by Subject CN (Subject='{selected.Subject}', Thumbprint={selected.Thumbprint}, NotAfterUtc={selected.NotAfter.ToUniversalTime():yyyy-MM-dd HH:mm:ss 'UTC'}, HasPrivateKey=True).";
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

    private static X509Store OpenStore(StoreLocation location, string storeName)
    {
        var store = Enum.TryParse<StoreName>(storeName, ignoreCase: true, out var enumStoreName) &&
                    Enum.IsDefined(enumStoreName)
            ? new X509Store(enumStoreName, location)
            : new X509Store(storeName, location);

        store.Open(OpenFlags.ReadOnly);
        return store;
    }

    private static int ComparePreferred(X509Certificate2 candidate, X509Certificate2 currentBest)
    {
        var notAfterComparison = candidate.NotAfter.ToUniversalTime().CompareTo(currentBest.NotAfter.ToUniversalTime());
        if (notAfterComparison != 0)
        {
            return notAfterComparison;
        }

        return candidate.NotBefore.ToUniversalTime().CompareTo(currentBest.NotBefore.ToUniversalTime());
    }

    private static string ExtractCommonName(string? subjectName)
    {
        if (string.IsNullOrWhiteSpace(subjectName))
        {
            return string.Empty;
        }

        var trimmed = subjectName.Trim();
        return trimmed.StartsWith("CN=", StringComparison.OrdinalIgnoreCase)
            ? trimmed[3..].Trim()
            : trimmed;
    }

    private static bool TryParseStoreLocation(string? storeLocation, out StoreLocation parsedLocation)
    {
        if (string.IsNullOrWhiteSpace(storeLocation))
        {
            parsedLocation = StoreLocation.LocalMachine;
            return true;
        }

        if (Enum.TryParse(storeLocation.Trim(), ignoreCase: true, out parsedLocation) &&
            Enum.IsDefined(parsedLocation))
        {
            return true;
        }

        parsedLocation = default;
        return false;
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
