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
    public void LoadPkcs12FromFile_ValidTempSelfSignedPfx_ReturnsCertificateWithPrivateKeyAndPassTrace()
    {
        const string password = "test-pfx-password";
        CreateSelfSignedPfx("CN=webfront-test.local", password, "valid.pfx");
        var loader = new ClientCertificateLoader(_tempDir);

        using var result = loader.LoadPkcs12FromFile("valid.pfx", password);

        Assert.True(result.Success);
        Assert.NotNull(result.Certificate);
        Assert.True(result.Certificate.HasPrivateKey);
        Assert.Contains("webfront-test.local", result.Certificate.Subject, StringComparison.OrdinalIgnoreCase);
        Assert.Equal("Pass", result.Step.Status);
        Assert.DoesNotContain(password, result.Step.Detail, StringComparison.Ordinal);
    }

    [Fact]
    public void LoadPkcs12FromFile_EmptyPath_ReturnsFailureTrace()
    {
        var loader = new ClientCertificateLoader(_tempDir);

        using var result = loader.LoadPkcs12FromFile("   ", "changeit");

        Assert.False(result.Success);
        Assert.Null(result.Certificate);
        Assert.Equal("Fail", result.Step.Status);
        Assert.Contains("not configured", result.Step.Detail, StringComparison.OrdinalIgnoreCase);
    }

    [Fact]
    public void LoadPkcs12FromFile_MissingFile_ReturnsFailureAndTraceWithoutThrowing()
    {
        var loader = new ClientCertificateLoader(_tempDir);

        using var result = loader.LoadPkcs12FromFile("does-not-exist.pfx", "changeit");

        Assert.False(result.Success);
        Assert.Null(result.Certificate);
        Assert.Equal("Fail", result.Step.Status);
        Assert.Contains("not found", result.Step.Detail, StringComparison.OrdinalIgnoreCase);
        Assert.DoesNotContain("changeit", result.Step.Detail, StringComparison.Ordinal);
    }

    [Fact]
    public void LoadPkcs12FromFile_WrongPassword_ReturnsFailureAndDoesNotLeakPassword()
    {
        const string actualPassword = "correct-secret-password";
        const string wrongPassword = "wrong-secret-password";
        CreateSelfSignedPfx("CN=webfront-test.local", actualPassword, "protected.pfx");
        var loader = new ClientCertificateLoader(_tempDir);

        using var result = loader.LoadPkcs12FromFile("protected.pfx", wrongPassword);

        Assert.False(result.Success);
        Assert.Null(result.Certificate);
        Assert.Equal("Fail", result.Step.Status);
        Assert.NotNull(result.ErrorDetail);
        Assert.DoesNotContain(actualPassword, result.Step.Detail, StringComparison.Ordinal);
        Assert.DoesNotContain(wrongPassword, result.Step.Detail, StringComparison.Ordinal);
        Assert.DoesNotContain(wrongPassword, result.ErrorDetail, StringComparison.Ordinal);
    }

    [Fact]
    public void LoadPkcs12FromFile_CertWithoutPrivateKey_ReturnsFailureTrace()
    {
        const string password = "no-key-password";
        CreatePublicOnlyPfx("CN=public-only.local", password, "no-key.pfx");
        var loader = new ClientCertificateLoader(_tempDir);

        using var result = loader.LoadPkcs12FromFile("no-key.pfx", password);

        Assert.False(result.Success);
        Assert.Null(result.Certificate);
        Assert.Equal("Fail", result.Step.Status);
        Assert.Contains("private key", result.Step.Detail, StringComparison.OrdinalIgnoreCase);
        Assert.DoesNotContain(password, result.Step.Detail, StringComparison.Ordinal);
    }

    [Fact]
    public void LoadClientCertificate_Authorized_LoadsClientPfx()
    {
        const string password = "auth-pfx-password";
        var authPath = CreateSelfSignedPfx("CN=webfront-net10.iis.local", password, "auth.pfx");
        var unauthPath = CreateSelfSignedPfx("CN=unauthorized-service.iis.local", password, "unauth.pfx");
        var loader = new ClientCertificateLoader(_tempDir);
        var options = new VaultOptions
        {
            ClientPfxPath = authPath,
            ClientPfxPassword = password,
            UnauthorizedPfxPath = unauthPath,
            UnauthorizedPfxPassword = password
        };

        using var result = loader.LoadClientCertificate(options, VaultDirectTestMode.Authorized);

        Assert.True(result.Success);
        Assert.NotNull(result.Certificate);
        Assert.True(result.Certificate.HasPrivateKey);
        Assert.Contains("webfront-net10.iis.local", result.Certificate.Subject, StringComparison.OrdinalIgnoreCase);
        Assert.Equal("Pass", result.Step.Status);
    }

    [Fact]
    public void LoadClientCertificate_Unauthorized_LoadsUnauthorizedPfx()
    {
        const string password = "unauth-pfx-password";
        var authPath = CreateSelfSignedPfx("CN=webfront-net10.iis.local", password, "auth.pfx");
        var unauthPath = CreateSelfSignedPfx("CN=unauthorized-service.iis.local", password, "unauth.pfx");
        var loader = new ClientCertificateLoader(_tempDir);
        var options = new VaultOptions
        {
            ClientPfxPath = authPath,
            ClientPfxPassword = password,
            UnauthorizedPfxPath = unauthPath,
            UnauthorizedPfxPassword = password
        };

        using var result = loader.LoadClientCertificate(options, VaultDirectTestMode.Unauthorized);

        Assert.True(result.Success);
        Assert.NotNull(result.Certificate);
        Assert.True(result.Certificate.HasPrivateKey);
        Assert.Contains("unauthorized-service.iis.local", result.Certificate.Subject, StringComparison.OrdinalIgnoreCase);
        Assert.Equal("Pass", result.Step.Status);
    }

    [Fact]
    public void LoadClientCertificate_NoCert_ReturnsSuccessWithNullCertificateAndSkippedTrace()
    {
        var loader = new ClientCertificateLoader(_tempDir);
        var options = new VaultOptions
        {
            ClientPfxPath = "missing.pfx",
            UnauthorizedPfxPath = "missing-unauth.pfx"
        };

        using var result = loader.LoadClientCertificate(options, VaultDirectTestMode.NoCert);

        Assert.True(result.Success);
        Assert.Null(result.Certificate);
        Assert.Equal("Skipped", result.Step.Status);
        Assert.Contains("NoCert", result.Step.Detail, StringComparison.OrdinalIgnoreCase);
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
    public void LoadRootCaCertificate_MissingAndEmptyPath_ReturnFailureTrace()
    {
        var loader = new ClientCertificateLoader(_tempDir);

        using var emptyResult = loader.LoadRootCaCertificate("   ");
        Assert.False(emptyResult.Success);
        Assert.Equal("Fail", emptyResult.Step.Status);

        using var missingResult = loader.LoadRootCaCertificate("missing-ca.crt");
        Assert.False(missingResult.Success);
        Assert.Equal("Fail", missingResult.Step.Status);
        Assert.Contains("not found", missingResult.Step.Detail, StringComparison.OrdinalIgnoreCase);
    }

    private string CreateSelfSignedPfx(string subjectName, string password, string fileName)
    {
        using var rsa = RSA.Create(2048);
        var request = new CertificateRequest(subjectName, rsa, HashAlgorithmName.SHA256, RSASignaturePadding.Pkcs1);
        using var cert = request.CreateSelfSigned(DateTimeOffset.UtcNow.AddDays(-1), DateTimeOffset.UtcNow.AddDays(30));
        var pfxBytes = cert.Export(X509ContentType.Pkcs12, password);
        var path = Path.Combine(_tempDir, fileName);
        File.WriteAllBytes(path, pfxBytes);
        return path;
    }

    private string CreatePublicOnlyPfx(string subjectName, string password, string fileName)
    {
        using var rsa = RSA.Create(2048);
        var request = new CertificateRequest(subjectName, rsa, HashAlgorithmName.SHA256, RSASignaturePadding.Pkcs1);
        using var certWithKey = request.CreateSelfSigned(DateTimeOffset.UtcNow.AddDays(-1), DateTimeOffset.UtcNow.AddDays(30));
        using var publicOnly = X509CertificateLoader.LoadCertificate(certWithKey.RawData);
        var pfxBytes = publicOnly.Export(X509ContentType.Pkcs12, password);
        var path = Path.Combine(_tempDir, fileName);
        File.WriteAllBytes(path, pfxBytes);
        return path;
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
