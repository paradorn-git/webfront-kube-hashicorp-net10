using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;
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
        var pfxPath = CreateSelfSignedPfx("CN=webfront-test.local", password, "valid.pfx");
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
    public void LoadFromWindowsStore_NotFoundThumbprint_ReturnsFailureTraceWithoutThrowing()
    {
        var loader = new ClientCertificateLoader(_tempDir);
        const string missingThumbprint = "00112233445566778899AABBCCDDEEFF00112233";

        using var result = loader.LoadFromWindowsStore(missingThumbprint, "CurrentUser", "My");

        Assert.False(result.Success);
        Assert.Null(result.Certificate);
        Assert.Equal("Fail", result.Step.Status);
        Assert.Contains(missingThumbprint, result.Step.Detail, StringComparison.OrdinalIgnoreCase);
    }

    [Fact]
    public void LoadFromWindowsStore_EmptyThumbprint_ReturnsFailureTrace()
    {
        var loader = new ClientCertificateLoader(_tempDir);

        using var result = loader.LoadFromWindowsStore("   ", "LocalMachine", "My");

        Assert.False(result.Success);
        Assert.Null(result.Certificate);
        Assert.Equal("Fail", result.Step.Status);
        Assert.Contains("empty", result.Step.Detail, StringComparison.OrdinalIgnoreCase);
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
