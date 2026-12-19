using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;
using Webfront.Net10.Models;
using Webfront.Net10.Options;
using Webfront.Net10.Services;

namespace Webfront.Net10.Tests;

public sealed class ClientCertificateLoaderTests : IDisposable
{
    private readonly string _tempDir;

    public ClientCertificateLoaderTests()
    {
        _tempDir = Path.Combine(Path.GetTempPath(), $"webfront-cert-tests-{Guid.NewGuid():N}");
        Directory.CreateDirectory(_tempDir);
    }

    public void Dispose()
    {
        if (Directory.Exists(_tempDir))
        {
            Directory.Delete(_tempDir, recursive: true);
        }
    }

    [Fact]
    public void SelectBestCertificateBySubject_PrefersLatestNotAfterForAutoRotation_AndDisposesOthers()
    {
        var now = DateTimeOffset.UtcNow;
        var older = CreateInMemoryCert("CN=webfront-net10.iis.local", now.AddDays(-30), now.AddDays(10), includePrivateKey: true);
        var newer = CreateInMemoryCert("CN=webfront-net10.iis.local", now.AddDays(-1), now.AddDays(90), includePrivateKey: true);
        var middle = CreateInMemoryCert("CN=webfront-net10.iis.local", now.AddDays(-10), now.AddDays(45), includePrivateKey: true);

        using var selected = ClientCertificateLoader.SelectBestCertificateBySubject(
            [older, newer, middle],
            "webfront-net10.iis.local",
            now);

        Assert.NotNull(selected);
        Assert.Equal(newer.Thumbprint, selected.Thumbprint);
        Assert.True(selected.HasPrivateKey);

        Assert.Throws<CryptographicException>(() => older.Thumbprint);
        Assert.Throws<CryptographicException>(() => middle.Thumbprint);
    }

    [Fact]
    public void SelectBestCertificateBySubject_WhenNotAfterTies_PrefersLatestNotBefore()
    {
        var now = DateTimeOffset.UtcNow;
        var sharedNotAfter = now.AddDays(60);
        var olderIssue = CreateInMemoryCert("CN=webfront-net10.iis.local", now.AddDays(-20), sharedNotAfter, includePrivateKey: true);
        var newerIssue = CreateInMemoryCert("CN=webfront-net10.iis.local", now.AddDays(-2), sharedNotAfter, includePrivateKey: true);

        using var selected = ClientCertificateLoader.SelectBestCertificateBySubject(
            [olderIssue, newerIssue],
            "CN=webfront-net10.iis.local",
            now);

        Assert.NotNull(selected);
        Assert.Equal(newerIssue.Thumbprint, selected.Thumbprint);
    }

    [Fact]
    public void SelectBestCertificateBySubject_SkipsExpiredAndNotYetValidCerts()
    {
        var now = DateTimeOffset.UtcNow;
        var expired = CreateInMemoryCert("CN=webfront-net10.iis.local", now.AddDays(-60), now.AddDays(-1), includePrivateKey: true);
        var future = CreateInMemoryCert("CN=webfront-net10.iis.local", now.AddDays(2), now.AddDays(60), includePrivateKey: true);
        var active = CreateInMemoryCert("CN=webfront-net10.iis.local", now.AddDays(-1), now.AddDays(30), includePrivateKey: true);

        using var selected = ClientCertificateLoader.SelectBestCertificateBySubject(
            [expired, future, active],
            "webfront-net10.iis.local",
            now);

        Assert.NotNull(selected);
        Assert.Equal(active.Thumbprint, selected.Thumbprint);
    }

    [Fact]
    public void SelectBestCertificateBySubject_SkipsCertWithoutPrivateKey()
    {
        var now = DateTimeOffset.UtcNow;
        var publicOnlyLater = CreateInMemoryCert("CN=webfront-net10.iis.local", now.AddDays(-1), now.AddDays(180), includePrivateKey: false);
        var withKeyEarlier = CreateInMemoryCert("CN=webfront-net10.iis.local", now.AddDays(-1), now.AddDays(30), includePrivateKey: true);

        using var selected = ClientCertificateLoader.SelectBestCertificateBySubject(
            [publicOnlyLater, withKeyEarlier],
            "webfront-net10.iis.local",
            now);

        Assert.NotNull(selected);
        Assert.Equal(withKeyEarlier.Thumbprint, selected.Thumbprint);
    }

    [Theory]
    [InlineData("webfront-net10.iis.local")]
    [InlineData("webfront-net10")]
    public void SelectBestCertificateBySubject_RejectsPartialCommonNameSubstringMatches(string targetSubject)
    {
        var now = DateTimeOffset.UtcNow;
        var superstring = CreateInMemoryCert("CN=webfront-net10.iis.local.evil", now.AddDays(-1), now.AddDays(30), includePrivateKey: true);
        var prefix = CreateInMemoryCert("CN=prefix-webfront-net10.iis.local", now.AddDays(-1), now.AddDays(30), includePrivateKey: true);

        using var selected = ClientCertificateLoader.SelectBestCertificateBySubject(
            [superstring, prefix],
            targetSubject,
            now);

        Assert.Null(selected);
    }

    [Theory]
    [InlineData("a1 b2:c3-d4\u200E\u200Fe5f6", "A1B2C3D4E5F6")]
    [InlineData("  00112233445566778899aabbccddeeff00112233  ", "00112233445566778899AABBCCDDEEFF00112233")]
    [InlineData("   ", "")]
    [InlineData(null, "")]
    public void NormalizeThumbprint_StripsSeparatorsAndBidiMarkersAndUppercases(string? input, string expected)
    {
        Assert.Equal(expected, ClientCertificateLoader.NormalizeThumbprint(input));
    }

    [Fact]
    public void LoadFromWindowsStore_MissingBothThumbprintAndSubject_ReturnsFailureTrace()
    {
        var loader = new ClientCertificateLoader(_tempDir);

        using var result = loader.LoadFromWindowsStore("   ", "", "LocalMachine", "My");

        Assert.False(result.Success);
        Assert.Null(result.Certificate);
        Assert.Equal("Fail", result.Step.Status);
        Assert.Contains("Neither", result.Step.Detail, StringComparison.OrdinalIgnoreCase);
    }

    [Fact]
    public void LoadFromWindowsStore_NonHexThumbprint_ReturnsFailureTrace()
    {
        var loader = new ClientCertificateLoader(_tempDir);

        using var result = loader.LoadFromWindowsStore("ZZZZ-INVALID", null, "CurrentUser", "My");

        Assert.False(result.Success);
        Assert.Null(result.Certificate);
        Assert.Equal("Fail", result.Step.Status);
        Assert.Contains("non-hexadecimal", result.Step.Detail, StringComparison.OrdinalIgnoreCase);
    }

    [Theory]
    [InlineData("InvalidLocation")]
    [InlineData("99")]
    public void LoadFromWindowsStore_InvalidStoreLocation_ReturnsFailureTrace(string storeLocation)
    {
        var loader = new ClientCertificateLoader(_tempDir);

        using var result = loader.LoadFromWindowsStore(null, "webfront-net10.iis.local", storeLocation, "My");

        Assert.False(result.Success);
        Assert.Null(result.Certificate);
        Assert.Equal("Fail", result.Step.Status);
        Assert.Contains("Unsupported Windows Certificate Store location", result.Step.Detail, StringComparison.OrdinalIgnoreCase);
    }

    [Fact]
    public void LoadFromWindowsStore_NotFoundThumbprint_ReturnsFailureTraceWithoutThrowing()
    {
        var loader = new ClientCertificateLoader(_tempDir);
        const string missingThumbprint = "00112233445566778899AABBCCDDEEFF00112233";

        using var result = loader.LoadFromWindowsStore(missingThumbprint, null, "CurrentUser", "My");

        Assert.False(result.Success);
        Assert.Null(result.Certificate);
        Assert.Equal("Fail", result.Step.Status);
        Assert.Contains(missingThumbprint, result.Step.Detail, StringComparison.OrdinalIgnoreCase);
    }

    [Fact]
    public void LoadFromWindowsStore_NotFoundSubjectName_ReturnsFailureTraceWithoutThrowing()
    {
        var loader = new ClientCertificateLoader(_tempDir);
        var missingCn = $"missing-{Guid.NewGuid():N}.iis.local";

        using var result = loader.LoadFromWindowsStore(null, missingCn, "CurrentUser", "My");

        Assert.False(result.Success);
        Assert.Null(result.Certificate);
        Assert.Equal("Fail", result.Step.Status);
        Assert.Contains(missingCn, result.Step.Detail, StringComparison.OrdinalIgnoreCase);
    }

    [Fact]
    public void LoadClientCertificate_NoCertMode_ReturnsSkippedWithNullCertificate()
    {
        var loader = new ClientCertificateLoader(_tempDir);
        var options = new VaultOptions();

        using var result = loader.LoadClientCertificate(options, VaultDirectTestMode.NoCert);

        Assert.True(result.Success);
        Assert.Null(result.Certificate);
        Assert.Equal("Skipped", result.Step.Status);
    }

    [Fact]
    public void LoadRootCaCertificate_ValidCertFile_LoadsCleanly()
    {
        var caPath = CreateSelfSignedCrt("CN=Webfront-Test-Root-CA", "root-ca.crt");
        var loader = new ClientCertificateLoader(_tempDir);

        using var result = loader.LoadRootCaCertificate(caPath);

        Assert.True(result.Success);
        Assert.NotNull(result.Certificate);
        Assert.Equal("Pass", result.Step.Status);
        Assert.Contains("Webfront-Test-Root-CA", result.Certificate.Subject, StringComparison.Ordinal);
    }

    [Fact]
    public void LoadRootCaCertificate_MissingFile_ReturnsFailureTrace()
    {
        var loader = new ClientCertificateLoader(_tempDir);

        using var result = loader.LoadRootCaCertificate("missing-root-ca.crt");

        Assert.False(result.Success);
        Assert.Null(result.Certificate);
        Assert.Equal("Fail", result.Step.Status);
        Assert.Contains("not found", result.Step.Detail, StringComparison.OrdinalIgnoreCase);
    }

    private static X509Certificate2 CreateInMemoryCert(
        string subjectName,
        DateTimeOffset notBefore,
        DateTimeOffset notAfter,
        bool includePrivateKey)
    {
        using var rsa = RSA.Create(2048);
        var request = new CertificateRequest(subjectName, rsa, HashAlgorithmName.SHA256, RSASignaturePadding.Pkcs1);
        using var certWithKey = request.CreateSelfSigned(notBefore, notAfter);

        if (includePrivateKey)
        {
            var pfxBytes = certWithKey.Export(X509ContentType.Pkcs12);
            return X509CertificateLoader.LoadPkcs12(pfxBytes, password: null);
        }

        return X509CertificateLoader.LoadCertificate(certWithKey.RawData);
    }

    private string CreateSelfSignedCrt(string subjectName, string fileName)
    {
        using var rsa = RSA.Create(2048);
        var request = new CertificateRequest(subjectName, rsa, HashAlgorithmName.SHA256, RSASignaturePadding.Pkcs1);
        request.CertificateExtensions.Add(new X509BasicConstraintsExtension(true, false, 0, true));
        using var cert = request.CreateSelfSigned(DateTimeOffset.UtcNow.AddDays(-1), DateTimeOffset.UtcNow.AddDays(30));
        var path = Path.Combine(_tempDir, fileName);
        File.WriteAllText(path, cert.ExportCertificatePem());
        return path;
    }
}
