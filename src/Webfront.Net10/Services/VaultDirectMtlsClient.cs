using System.Diagnostics;
using System.Net.Http.Json;
using System.Net.Security;
using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;
using System.Text;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Logging;
using Microsoft.Extensions.Logging.Abstractions;
using Webfront.Net10.Models;
using Webfront.Net10.Options;

namespace Webfront.Net10.Services;

public sealed class VaultDirectMtlsClient : IVaultDirectMtlsClient
{
    public const string Pkcs12FileCertSource = "Pkcs12File";

    private readonly IClientCertificateLoader _certificateLoader;
    private readonly ILogger<VaultDirectMtlsClient> _logger;
    private readonly Func<X509Certificate2?, X509Certificate2?, int, HttpMessageHandler>? _handlerFactory;

    [ActivatorUtilitiesConstructor]
    public VaultDirectMtlsClient(
        IClientCertificateLoader certificateLoader,
        ILogger<VaultDirectMtlsClient> logger)
        : this(certificateLoader, logger, handlerFactory: null)
    {
    }

    public VaultDirectMtlsClient(
        IClientCertificateLoader certificateLoader,
        ILogger<VaultDirectMtlsClient>? logger = null,
        Func<X509Certificate2?, X509Certificate2?, int, HttpMessageHandler>? handlerFactory = null)
    {
        _certificateLoader = certificateLoader ?? throw new ArgumentNullException(nameof(certificateLoader));
        _logger = logger ?? NullLogger<VaultDirectMtlsClient>.Instance;
        _handlerFactory = handlerFactory;
    }

    public async Task<VaultDiagnosticResult> ExecuteAsync(
        VaultOptions options,
        VaultDirectTestMode testMode = VaultDirectTestMode.Authorized,
        CancellationToken cancellationToken = default)
    {
        ArgumentNullException.ThrowIfNull(options);

        var steps = new List<DiagnosticTraceStep>();
        var effectiveCertSource = ResolveEffectiveCertSourceName(testMode);
        var directVaultApiCalled = false;

        if (!Uri.TryCreate(options.Address, UriKind.Absolute, out var baseUri) ||
            (baseUri.Scheme != Uri.UriSchemeHttps && baseUri.Scheme != Uri.UriSchemeHttp))
        {
            const string error = "Vault:Address must be a valid absolute http/https URI.";
            steps.Add(Step("Configuration Validation", "Fail", 0, error));
            steps.Add(Step("Result / Fallback", "Fail", 0, "Falling back to empty baseline secret (\"\")."));
            return FailResult(effectiveCertSource, directVaultApiCalled, steps, error);
        }

        using var clientCertResult = _certificateLoader.LoadClientCertificate(options, testMode);
        steps.Add(clientCertResult.Step);
        if (!clientCertResult.Success)
        {
            var error = clientCertResult.ErrorDetail ?? "Failed to load client certificate.";
            steps.Add(Step("Result / Fallback", "Fail", 0, "Client certificate load failed; falling back to empty baseline secret (\"\")."));
            return FailResult(effectiveCertSource, directVaultApiCalled, steps, error);
        }

        using var rootCaResult = VaultDiagnosticHelpers.LoadRootCaIfRequired(_certificateLoader, options, _handlerFactory is not null);
        steps.Add(rootCaResult.Step);
        if (!rootCaResult.Success)
        {
            var error = rootCaResult.ErrorDetail ?? "Failed to load Root CA certificate.";
            steps.Add(Step("Result / Fallback", "Fail", 0, "Root CA load failed; falling back to empty baseline secret (\"\")."));
            return FailResult(effectiveCertSource, directVaultApiCalled, steps, error);
        }

        var timeoutSeconds = options.TimeoutSeconds > 0 ? options.TimeoutSeconds : 10;
        var caPinningRecorded = false;
        string? caPinningStatus = null;
        string? caPinningDetail = null;

        HttpMessageHandler handler;
        if (_handlerFactory is not null)
        {
            handler = _handlerFactory(clientCertResult.Certificate, rootCaResult.Certificate, timeoutSeconds);
        }
        else
        {
            handler = CreateMtlsSocketsHandler(
                clientCertResult.Certificate,
                rootCaResult.Certificate!,
                timeoutSeconds,
                (status, detail) =>
                {
                    caPinningRecorded = true;
                    caPinningStatus = status;
                    caPinningDetail = detail;
                });
        }

        string? clientToken = null;
        try
        {
            using (handler)
            using (var httpClient = new HttpClient(handler, disposeHandler: false))
            {
                httpClient.BaseAddress = baseUri;
                httpClient.Timeout = TimeSpan.FromSeconds(timeoutSeconds);

                // Step: mTLS Auth Login -> POST /v1/{AuthCertMount}/login
                var loginPath = $"/v1/{VaultDiagnosticHelpers.TrimSlashes(options.AuthCertMount, "auth/cert")}/login";
                var loginSw = Stopwatch.StartNew();

                try
                {
                    directVaultApiCalled = true;

                    using var loginRequest = new HttpRequestMessage(HttpMethod.Post, loginPath);
                    if (!string.IsNullOrWhiteSpace(options.AuthCertRole))
                    {
                        loginRequest.Content = JsonContent.Create(new { name = options.AuthCertRole.Trim() });
                    }
                    else
                    {
                        loginRequest.Content = new StringContent("{}", Encoding.UTF8, "application/json");
                    }

                    using var loginResponse = await httpClient.SendAsync(loginRequest, cancellationToken).ConfigureAwait(false);
                    loginSw.Stop();

                    if (caPinningRecorded && caPinningStatus is not null && caPinningDetail is not null)
                    {
                        steps.Add(Step("CA Pinning", caPinningStatus, 0, caPinningDetail));
                        caPinningRecorded = false;
                    }

                    var loginBody = await loginResponse.Content.ReadAsStringAsync(cancellationToken).ConfigureAwait(false);

                    if (!loginResponse.IsSuccessStatusCode)
                    {
                        var vaultError = SanitizeSecrets(VaultDiagnosticHelpers.ExtractVaultErrors(loginBody), options, clientToken);
                        var detail = SanitizeSecrets(
                            $"POST {loginPath} returned HTTP {(int)loginResponse.StatusCode} ({loginResponse.ReasonPhrase}). {vaultError}".Trim(),
                            options,
                            clientToken);
                        steps.Add(Step("mTLS Auth Login", "Fail", loginSw.ElapsedMilliseconds, detail));
                        steps.Add(Step("Result / Fallback", "Fail", 0, "Vault mTLS login rejected; falling back to empty baseline secret (\"\")."));
                        return FailResult(effectiveCertSource, directVaultApiCalled, steps, detail);
                    }

                    if (!VaultDiagnosticHelpers.TryParseLoginResponse(loginBody, out clientToken, out var policies, out var parseError))
                    {
                        var safeParseError = SanitizeSecrets(parseError, options, clientToken);
                        var detail = SanitizeSecrets(
                            $"POST {loginPath} returned HTTP {(int)loginResponse.StatusCode} but response was invalid: {safeParseError}",
                            options,
                            clientToken);
                        steps.Add(Step("mTLS Auth Login", "Fail", loginSw.ElapsedMilliseconds, detail));
                        steps.Add(Step("Result / Fallback", "Fail", 0, "Invalid login payload; falling back to empty baseline secret (\"\")."));
                        return FailResult(effectiveCertSource, directVaultApiCalled, steps, detail);
                    }

                    var policiesSummary = policies.Count > 0 ? string.Join(", ", policies) : "none";
                    steps.Add(Step(
                        "mTLS Auth Login",
                        "Pass",
                        loginSw.ElapsedMilliseconds,
                        $"POST {loginPath} succeeded (HTTP {(int)loginResponse.StatusCode}; client_token=[REDACTED]; policies=[{policiesSummary}])."));
                }
                catch (Exception ex) when (VaultDiagnosticHelpers.IsHandledVaultException(ex, cancellationToken))
                {
                    loginSw.Stop();
                    if (caPinningRecorded && caPinningStatus is not null && caPinningDetail is not null)
                    {
                        steps.Add(Step("CA Pinning", caPinningStatus, 0, caPinningDetail));
                    }

                    var safeMessage = FormatExceptionDetail(ex, options, clientToken);
                    var detail = SanitizeSecrets($"POST {loginPath} failed: {safeMessage}", options, clientToken);
                    _logger.LogWarning("Direct mTLS login to {Path} failed: {Detail}", loginPath, safeMessage);
                    steps.Add(Step("mTLS Auth Login", "Fail", loginSw.ElapsedMilliseconds, detail));
                    steps.Add(Step("Result / Fallback", "Fail", 0, "Vault mTLS request failed; falling back to empty baseline secret (\"\")."));
                    return FailResult(effectiveCertSource, directVaultApiCalled, steps, detail);
                }

                // Step: KV v2 Secret Read -> GET /v1/{KvMount}/data/{SecretPath}
                var kvPath = $"/v1/{VaultDiagnosticHelpers.TrimSlashes(options.KvMount, "secret")}/data/{VaultDiagnosticHelpers.TrimSlashes(options.SecretPath, "webfront-net10")}";
                var kvSw = Stopwatch.StartNew();

                try
                {
                    using var kvRequest = new HttpRequestMessage(HttpMethod.Get, kvPath);
                    kvRequest.Headers.Add("X-Vault-Token", clientToken);

                    using var kvResponse = await httpClient.SendAsync(kvRequest, cancellationToken).ConfigureAwait(false);
                    kvSw.Stop();

                    var kvBody = await kvResponse.Content.ReadAsStringAsync(cancellationToken).ConfigureAwait(false);

                    if (!kvResponse.IsSuccessStatusCode)
                    {
                        var vaultError = SanitizeSecrets(VaultDiagnosticHelpers.ExtractVaultErrors(kvBody), options, clientToken);
                        var detail = SanitizeSecrets(
                            $"GET {kvPath} returned HTTP {(int)kvResponse.StatusCode} ({kvResponse.ReasonPhrase}). {vaultError}".Trim(),
                            options,
                            clientToken);
                        steps.Add(Step("KV v2 Secret Read", "Fail", kvSw.ElapsedMilliseconds, detail));
                        steps.Add(Step("Result / Fallback", "Fail", 0, "KV v2 secret read rejected; falling back to empty baseline secret (\"\")."));
                        return FailResult(effectiveCertSource, directVaultApiCalled, steps, detail);
                    }

                    if (!VaultDiagnosticHelpers.TryParseKvV2Response(kvBody, out var secretMessage, out var secretSource, out var kvParseError))
                    {
                        var safeParseError = SanitizeSecrets(kvParseError, options, clientToken);
                        var detail = SanitizeSecrets(
                            $"GET {kvPath} returned HTTP {(int)kvResponse.StatusCode} but payload was invalid: {safeParseError}",
                            options,
                            clientToken);
                        steps.Add(Step("KV v2 Secret Read", "Fail", kvSw.ElapsedMilliseconds, detail));
                        steps.Add(Step("Result / Fallback", "Fail", 0, "Invalid KV v2 payload; falling back to empty baseline secret (\"\")."));
                        return FailResult(effectiveCertSource, directVaultApiCalled, steps, detail);
                    }

                    steps.Add(Step(
                        "KV v2 Secret Read",
                        "Pass",
                        kvSw.ElapsedMilliseconds,
                        $"GET {kvPath} succeeded (HTTP {(int)kvResponse.StatusCode}; SecretSource='{secretSource}')."));

                    steps.Add(Step(
                        "Result / Fallback",
                        "Pass",
                        0,
                        "Secret retrieved from HashiCorp Vault via Direct mTLS (PKCS#12 .pfx)."));

                    return new VaultDiagnosticResult(
                        Status: VaultAuthStatus.Pass,
                        Mode: VaultModes.DirectMtls,
                        CertSource: effectiveCertSource,
                        SecretMessage: secretMessage,
                        SecretSource: secretSource,
                        DirectVaultApiCalled: directVaultApiCalled,
                        Steps: steps,
                        ErrorSummary: null);
                }
                catch (Exception ex) when (VaultDiagnosticHelpers.IsHandledVaultException(ex, cancellationToken))
                {
                    kvSw.Stop();
                    var safeMessage = FormatExceptionDetail(ex, options, clientToken);
                    var detail = SanitizeSecrets($"GET {kvPath} failed: {safeMessage}", options, clientToken);
                    _logger.LogWarning("Direct mTLS KV read from {Path} failed: {Detail}", kvPath, safeMessage);
                    steps.Add(Step("KV v2 Secret Read", "Fail", kvSw.ElapsedMilliseconds, detail));
                    steps.Add(Step("Result / Fallback", "Fail", 0, "KV v2 read failed; falling back to empty baseline secret (\"\")."));
                    return FailResult(effectiveCertSource, directVaultApiCalled, steps, detail);
                }
            }
        }
        catch (Exception ex) when (VaultDiagnosticHelpers.IsHandledVaultException(ex, cancellationToken))
        {
            var safeMessage = FormatExceptionDetail(ex, options, clientToken);
            steps.Add(Step("Direct mTLS Client", "Fail", 0, safeMessage));
            steps.Add(Step("Result / Fallback", "Fail", 0, "Unexpected mTLS error; falling back to empty baseline secret (\"\")."));
            return FailResult(effectiveCertSource, directVaultApiCalled, steps, safeMessage);
        }
    }

    private static SocketsHttpHandler CreateMtlsSocketsHandler(
        X509Certificate2? clientCertificate,
        X509Certificate2 rootCa,
        int timeoutSeconds,
        Action<string, string> recordCaPinning)
    {
        var sslOptions = new SslClientAuthenticationOptions
        {
            RemoteCertificateValidationCallback = (_, certificate, _, sslPolicyErrors) =>
            {
                var isValid = ValidateServerCertificateWithPinning(certificate, sslPolicyErrors, rootCa, out var detail);
                recordCaPinning(isValid ? "Pass" : "Fail", detail);
                return isValid;
            }
        };

        if (clientCertificate is not null)
        {
            sslOptions.ClientCertificates = new X509CertificateCollection { clientCertificate };
        }

        return new SocketsHttpHandler
        {
            ConnectTimeout = TimeSpan.FromSeconds(timeoutSeconds),
            PooledConnectionLifetime = TimeSpan.Zero,
            SslOptions = sslOptions
        };
    }

    internal static bool ValidateServerCertificateWithPinning(
        X509Certificate? serverCertificate,
        SslPolicyErrors sslPolicyErrors,
        X509Certificate2 pinnedRootCa,
        out string detail)
    {
        if (serverCertificate is null)
        {
            detail = "Server did not present a TLS certificate.";
            return false;
        }

        if ((sslPolicyErrors & SslPolicyErrors.RemoteCertificateNotAvailable) != 0)
        {
            detail = "Server TLS certificate was not available.";
            return false;
        }

        if ((sslPolicyErrors & SslPolicyErrors.RemoteCertificateNameMismatch) != 0)
        {
            detail = "Server TLS certificate hostname mismatch.";
            return false;
        }

        X509Certificate2? ownedCert = null;
        try
        {
            var serverCert2 = serverCertificate as X509Certificate2;
            if (serverCert2 is null)
            {
                ownedCert = X509CertificateLoader.LoadCertificate(serverCertificate.GetRawCertData());
                serverCert2 = ownedCert;
            }

            using var chain = new X509Chain();
            chain.ChainPolicy.TrustMode = X509ChainTrustMode.CustomRootTrust;
            chain.ChainPolicy.CustomTrustStore.Clear();
            chain.ChainPolicy.CustomTrustStore.Add(pinnedRootCa);
            chain.ChainPolicy.RevocationMode = X509RevocationMode.NoCheck;
            chain.ChainPolicy.VerificationFlags = X509VerificationFlags.NoFlag;

            if (!chain.Build(serverCert2))
            {
                var statusSummary = chain.ChainStatus.Length > 0
                    ? string.Join("; ", chain.ChainStatus.Select(s => $"{s.Status}: {s.StatusInformation.Trim()}"))
                    : "Chain build failed.";
                detail = $"CA pinning validation failed for '{serverCert2.Subject}': {statusSummary}";
                return false;
            }

            if (chain.ChainElements.Count == 0)
            {
                detail = "CA pinning validation failed: empty certificate chain.";
                return false;
            }

            var chainRoot = chain.ChainElements[^1].Certificate;
            if (!string.Equals(chainRoot.Thumbprint, pinnedRootCa.Thumbprint, StringComparison.OrdinalIgnoreCase))
            {
                detail = $"CA pinning mismatch: expected Root CA thumbprint {pinnedRootCa.Thumbprint}, got {chainRoot.Thumbprint}.";
                return false;
            }

            detail = $"CA pinning verified against Root CA '{pinnedRootCa.Subject}' (Thumbprint={pinnedRootCa.Thumbprint}).";
            return true;
        }
        catch (CryptographicException ex)
        {
            detail = $"CA pinning cryptographic error: {ex.Message}";
            return false;
        }
        finally
        {
            ownedCert?.Dispose();
        }
    }

    private static string FormatExceptionDetail(Exception ex, VaultOptions options, string? clientToken)
    {
        return VaultDiagnosticHelpers.FormatExceptionDetail(
            ex,
            clientToken,
            options.ClientPfxPassword,
            options.UnauthorizedPfxPassword);
    }

    private static string SanitizeSecrets(string text, VaultOptions options, string? clientToken)
    {
        return VaultDiagnosticHelpers.SanitizeSecrets(
            text,
            clientToken,
            options.ClientPfxPassword,
            options.UnauthorizedPfxPassword);
    }

    private static string ResolveEffectiveCertSourceName(VaultDirectTestMode testMode)
    {
        return testMode == VaultDirectTestMode.NoCert
            ? "None"
            : Pkcs12FileCertSource;
    }

    private static DiagnosticTraceStep Step(string name, string status, long durationMs, string detail)
    {
        return VaultDiagnosticHelpers.Step(name, status, durationMs, detail);
    }

    private static VaultDiagnosticResult FailResult(
        string certSource,
        bool directVaultApiCalled,
        IReadOnlyList<DiagnosticTraceStep> steps,
        string errorSummary)
    {
        return new VaultDiagnosticResult(
            Status: VaultAuthStatus.Fail,
            Mode: VaultModes.DirectMtls,
            CertSource: certSource,
            SecretMessage: string.Empty,
            SecretSource: string.Empty,
            DirectVaultApiCalled: directVaultApiCalled,
            Steps: steps,
            ErrorSummary: errorSummary);
    }
}
