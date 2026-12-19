using System.Diagnostics;
using System.Net.Http.Json;
using System.Net.Security;
using System.Security.Cryptography.X509Certificates;
using System.Text;
using System.Text.Json;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Hosting;
using Microsoft.Extensions.Logging;
using Microsoft.Extensions.Logging.Abstractions;
using Webfront.Net10.Models;
using Webfront.Net10.Options;

namespace Webfront.Net10.Services;

public sealed class VaultKubernetesAuthClient : IVaultKubernetesAuthClient
{
    private const string KubernetesCertSource = "KubernetesServiceAccount";
    private const string MissingTokenSentinelPath = "/var/run/secrets/kubernetes.io/serviceaccount/nonexistent-token";

    private readonly IClientCertificateLoader _certificateLoader;
    private readonly string? _contentRootPath;
    private readonly ILogger<VaultKubernetesAuthClient> _logger;
    private readonly Func<X509Certificate2?, int, HttpMessageHandler>? _handlerFactory;

    [ActivatorUtilitiesConstructor]
    public VaultKubernetesAuthClient(
        IClientCertificateLoader certificateLoader,
        IHostEnvironment hostEnvironment,
        ILogger<VaultKubernetesAuthClient> logger)
        : this(
            certificateLoader,
            (hostEnvironment ?? throw new ArgumentNullException(nameof(hostEnvironment))).ContentRootPath,
            logger,
            handlerFactory: null)
    {
    }

    public VaultKubernetesAuthClient(
        IClientCertificateLoader certificateLoader,
        string contentRootPath,
        ILogger<VaultKubernetesAuthClient>? logger = null,
        Func<X509Certificate2?, int, HttpMessageHandler>? handlerFactory = null)
    {
        _certificateLoader = certificateLoader ?? throw new ArgumentNullException(nameof(certificateLoader));
        _contentRootPath = string.IsNullOrWhiteSpace(contentRootPath)
            ? null
            : Path.GetFullPath(contentRootPath);
        _logger = logger ?? NullLogger<VaultKubernetesAuthClient>.Instance;
        _handlerFactory = handlerFactory;
    }

    public VaultKubernetesAuthClient(
        IClientCertificateLoader certificateLoader,
        Func<X509Certificate2?, int, HttpMessageHandler> handlerFactory,
        ILogger<VaultKubernetesAuthClient>? logger = null)
        : this(
            certificateLoader,
            contentRootPath: string.Empty,
            logger: logger,
            handlerFactory: handlerFactory ?? throw new ArgumentNullException(nameof(handlerFactory)))
    {
    }

    public async Task<VaultDiagnosticResult> ExecuteAsync(
        VaultOptions options,
        VaultKubernetesTestMode testMode = VaultKubernetesTestMode.Authorized,
        CancellationToken cancellationToken = default)
    {
        ArgumentNullException.ThrowIfNull(options);

        var steps = new List<DiagnosticTraceStep>();
        var directVaultApiCalled = false;

        if (!Uri.TryCreate(options.Address, UriKind.Absolute, out var baseUri) ||
            (baseUri.Scheme != Uri.UriSchemeHttps && baseUri.Scheme != Uri.UriSchemeHttp))
        {
            const string error = "Vault:Address must be a valid absolute http/https URI.";
            steps.Add(VaultDiagnosticHelpers.Step("Configuration Validation", "Fail", 0, error));
            steps.Add(VaultDiagnosticHelpers.Step("Result / Fallback", "Fail", 0, "Falling back to empty baseline secret (\"\")."));
            return FailResult(directVaultApiCalled, steps, error);
        }

        var tokenLoad = LoadServiceAccountToken(options, testMode);
        steps.Add(tokenLoad.Step);
        if (!tokenLoad.Success || string.IsNullOrEmpty(tokenLoad.Jwt))
        {
            var error = tokenLoad.ErrorDetail ?? "Failed to load Kubernetes ServiceAccount token.";
            steps.Add(VaultDiagnosticHelpers.Step(
                "Result / Fallback",
                "Fail",
                0,
                "ServiceAccount token load failed; falling back to empty baseline secret (\"\")."));
            return FailResult(directVaultApiCalled, steps, error);
        }

        var jwt = tokenLoad.Jwt;

        using var rootCaResult = VaultDiagnosticHelpers.LoadRootCaIfRequired(
            _certificateLoader,
            options,
            _handlerFactory is not null);
        steps.Add(rootCaResult.Step);
        if (!rootCaResult.Success)
        {
            var error = rootCaResult.ErrorDetail ?? "Failed to load Root CA certificate.";
            steps.Add(VaultDiagnosticHelpers.Step(
                "Result / Fallback",
                "Fail",
                0,
                "Root CA load failed; falling back to empty baseline secret (\"\")."));
            return FailResult(directVaultApiCalled, steps, error);
        }

        var timeoutSeconds = options.TimeoutSeconds > 0 ? options.TimeoutSeconds : 10;
        var caPinningRecorded = false;
        string? caPinningStatus = null;
        string? caPinningDetail = null;

        HttpMessageHandler handler;
        if (_handlerFactory is not null)
        {
            handler = _handlerFactory(rootCaResult.Certificate, timeoutSeconds);
        }
        else
        {
            handler = CreateSocketsHandler(
                rootCaResult.Certificate!,
                timeoutSeconds,
                (status, detail) =>
                {
                    caPinningRecorded = true;
                    caPinningStatus = status;
                    caPinningDetail = detail;
                });
        }

        try
        {
            using (handler)
            using (var httpClient = new HttpClient(handler, disposeHandler: false))
            {
                httpClient.BaseAddress = baseUri;
                httpClient.Timeout = TimeSpan.FromSeconds(timeoutSeconds);

                // Step: Kubernetes Auth Login -> POST /v1/{AuthKubernetesMount}/login
                var loginPath = $"/v1/{VaultDiagnosticHelpers.TrimSlashes(options.AuthKubernetesMount, "auth/kubernetes")}/login";
                var role = (options.AuthKubernetesRole ?? string.Empty).Trim();
                var loginSw = Stopwatch.StartNew();
                string? clientToken = null;

                try
                {
                    directVaultApiCalled = true;

                    using var loginRequest = new HttpRequestMessage(HttpMethod.Post, loginPath)
                    {
                        Content = JsonContent.Create(new { role, jwt })
                    };

                    using var loginResponse = await httpClient.SendAsync(loginRequest, cancellationToken).ConfigureAwait(false);
                    loginSw.Stop();

                    RecordCaPinningStepIfNeeded(steps, baseUri, _handlerFactory is not null, ref caPinningRecorded, caPinningStatus, caPinningDetail);

                    var loginBody = await loginResponse.Content.ReadAsStringAsync(cancellationToken).ConfigureAwait(false);

                    if (!loginResponse.IsSuccessStatusCode)
                    {
                        var vaultError = VaultDiagnosticHelpers.SanitizeSecrets(
                            VaultDiagnosticHelpers.ExtractVaultErrors(loginBody),
                            jwt);
                        var detail = $"POST {loginPath} returned HTTP {(int)loginResponse.StatusCode} ({loginResponse.ReasonPhrase}). {vaultError}".Trim();
                        steps.Add(VaultDiagnosticHelpers.Step("Kubernetes Auth Login", "Fail", loginSw.ElapsedMilliseconds, detail));
                        steps.Add(VaultDiagnosticHelpers.Step(
                            "Result / Fallback",
                            "Fail",
                            0,
                            "Vault Kubernetes auth login rejected; falling back to empty baseline secret (\"\")."));
                        return FailResult(directVaultApiCalled, steps, detail);
                    }

                    if (!VaultDiagnosticHelpers.TryParseLoginResponse(loginBody, out clientToken, out var policies, out var parseError))
                    {
                        var safeParseError = VaultDiagnosticHelpers.SanitizeSecrets(parseError, jwt);
                        var detail = $"POST {loginPath} returned HTTP {(int)loginResponse.StatusCode} but response was invalid: {safeParseError}";
                        steps.Add(VaultDiagnosticHelpers.Step("Kubernetes Auth Login", "Fail", loginSw.ElapsedMilliseconds, detail));
                        steps.Add(VaultDiagnosticHelpers.Step(
                            "Result / Fallback",
                            "Fail",
                            0,
                            "Invalid login payload; falling back to empty baseline secret (\"\")."));
                        return FailResult(directVaultApiCalled, steps, detail);
                    }

                    var policiesSummary = policies.Count > 0 ? string.Join(", ", policies) : "none";
                    steps.Add(VaultDiagnosticHelpers.Step(
                        "Kubernetes Auth Login",
                        "Pass",
                        loginSw.ElapsedMilliseconds,
                        $"POST {loginPath} succeeded (HTTP {(int)loginResponse.StatusCode}; role='{role}'; jwt=[REDACTED]; client_token=[REDACTED]; policies=[{policiesSummary}])."));
                }
                catch (Exception ex) when (VaultDiagnosticHelpers.IsHandledVaultException(ex, cancellationToken))
                {
                    loginSw.Stop();
                    RecordCaPinningStepIfNeeded(steps, baseUri, _handlerFactory is not null, ref caPinningRecorded, caPinningStatus, caPinningDetail);

                    var safeMessage = VaultDiagnosticHelpers.FormatExceptionDetail(ex, jwt);
                    var detail = $"POST {loginPath} failed: {safeMessage}";
                    _logger.LogWarning("Kubernetes auth login to {Path} failed: {Detail}", loginPath, safeMessage);
                    steps.Add(VaultDiagnosticHelpers.Step("Kubernetes Auth Login", "Fail", loginSw.ElapsedMilliseconds, detail));
                    steps.Add(VaultDiagnosticHelpers.Step(
                        "Result / Fallback",
                        "Fail",
                        0,
                        "Vault Kubernetes auth request failed; falling back to empty baseline secret (\"\")."));
                    return FailResult(directVaultApiCalled, steps, detail);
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
                        var vaultError = VaultDiagnosticHelpers.SanitizeSecrets(
                            VaultDiagnosticHelpers.ExtractVaultErrors(kvBody),
                            jwt,
                            clientToken);
                        var detail = $"GET {kvPath} returned HTTP {(int)kvResponse.StatusCode} ({kvResponse.ReasonPhrase}). {vaultError}".Trim();
                        steps.Add(VaultDiagnosticHelpers.Step("KV v2 Secret Read", "Fail", kvSw.ElapsedMilliseconds, detail));
                        steps.Add(VaultDiagnosticHelpers.Step(
                            "Result / Fallback",
                            "Fail",
                            0,
                            "KV v2 secret read rejected; falling back to empty baseline secret (\"\")."));
                        return FailResult(directVaultApiCalled, steps, detail);
                    }

                    if (!VaultDiagnosticHelpers.TryParseKvV2Response(kvBody, out var secretMessage, out var secretSource, out var kvParseError))
                    {
                        var safeKvError = VaultDiagnosticHelpers.SanitizeSecrets(kvParseError, jwt, clientToken);
                        var detail = $"GET {kvPath} returned HTTP {(int)kvResponse.StatusCode} but payload was invalid: {safeKvError}";
                        steps.Add(VaultDiagnosticHelpers.Step("KV v2 Secret Read", "Fail", kvSw.ElapsedMilliseconds, detail));
                        steps.Add(VaultDiagnosticHelpers.Step(
                            "Result / Fallback",
                            "Fail",
                            0,
                            "Invalid KV v2 payload; falling back to empty baseline secret (\"\")."));
                        return FailResult(directVaultApiCalled, steps, detail);
                    }

                    steps.Add(VaultDiagnosticHelpers.Step(
                        "KV v2 Secret Read",
                        "Pass",
                        kvSw.ElapsedMilliseconds,
                        $"GET {kvPath} succeeded (HTTP {(int)kvResponse.StatusCode}; SecretSource='{secretSource}')."));

                    steps.Add(VaultDiagnosticHelpers.Step(
                        "Result / Fallback",
                        "Pass",
                        0,
                        "Secret retrieved from HashiCorp Vault via Kubernetes Auth."));

                    return new VaultDiagnosticResult(
                        Status: VaultAuthStatus.Pass,
                        Mode: VaultModes.KubernetesAuth,
                        CertSource: KubernetesCertSource,
                        SecretMessage: secretMessage,
                        SecretSource: secretSource,
                        DirectVaultApiCalled: directVaultApiCalled,
                        Steps: steps,
                        ErrorSummary: null);
                }
                catch (Exception ex) when (VaultDiagnosticHelpers.IsHandledVaultException(ex, cancellationToken))
                {
                    kvSw.Stop();
                    var safeMessage = VaultDiagnosticHelpers.FormatExceptionDetail(ex, jwt, clientToken);
                    var detail = $"GET {kvPath} failed: {safeMessage}";
                    _logger.LogWarning("Kubernetes auth KV read from {Path} failed: {Detail}", kvPath, safeMessage);
                    steps.Add(VaultDiagnosticHelpers.Step("KV v2 Secret Read", "Fail", kvSw.ElapsedMilliseconds, detail));
                    steps.Add(VaultDiagnosticHelpers.Step(
                        "Result / Fallback",
                        "Fail",
                        0,
                        "KV v2 read failed; falling back to empty baseline secret (\"\")."));
                    return FailResult(directVaultApiCalled, steps, detail);
                }
            }
        }
        catch (Exception ex) when (VaultDiagnosticHelpers.IsHandledVaultException(ex, cancellationToken))
        {
            var safeMessage = VaultDiagnosticHelpers.FormatExceptionDetail(ex, jwt);
            steps.Add(VaultDiagnosticHelpers.Step("Kubernetes Auth Client", "Fail", 0, safeMessage));
            steps.Add(VaultDiagnosticHelpers.Step(
                "Result / Fallback",
                "Fail",
                0,
                "Unexpected Kubernetes auth error; falling back to empty baseline secret (\"\")."));
            return FailResult(directVaultApiCalled, steps, safeMessage);
        }
    }

    private (bool Success, string? Jwt, DiagnosticTraceStep Step, string? ErrorDetail) LoadServiceAccountToken(
        VaultOptions options,
        VaultKubernetesTestMode testMode)
    {
        var sw = Stopwatch.StartNew();
        var rawPath = testMode switch
        {
            VaultKubernetesTestMode.Unauthorized => options.UnauthorizedKubernetesTokenPath,
            VaultKubernetesTestMode.MissingToken => MissingTokenSentinelPath,
            _ => options.KubernetesTokenPath
        };

        var resolvedPath = ResolveTokenPath(rawPath);
        if (string.IsNullOrWhiteSpace(resolvedPath))
        {
            sw.Stop();
            var detail = testMode == VaultKubernetesTestMode.Unauthorized
                ? "Unauthorized Kubernetes ServiceAccount token path (Vault:UnauthorizedKubernetesTokenPath) is not configured."
                : "Kubernetes ServiceAccount token path (Vault:KubernetesTokenPath) is not configured.";
            return (
                false,
                null,
                VaultDiagnosticHelpers.Step("ServiceAccount Token Load", "Fail", sw.ElapsedMilliseconds, detail),
                detail);
        }

        if (!File.Exists(resolvedPath))
        {
            sw.Stop();
            var detail = $"Kubernetes ServiceAccount token file was not found at '{resolvedPath}'.";
            return (
                false,
                null,
                VaultDiagnosticHelpers.Step("ServiceAccount Token Load", "Fail", sw.ElapsedMilliseconds, detail),
                detail);
        }

        try
        {
            var jwt = File.ReadAllText(resolvedPath, Encoding.UTF8).Trim();
            if (string.IsNullOrWhiteSpace(jwt))
            {
                sw.Stop();
                var detail = $"Kubernetes ServiceAccount token file at '{resolvedPath}' is empty.";
                return (
                    false,
                    null,
                    VaultDiagnosticHelpers.Step("ServiceAccount Token Load", "Fail", sw.ElapsedMilliseconds, detail),
                    detail);
            }

            var subject = TryExtractJwtSubject(jwt);
            sw.Stop();

            var subSummary = string.IsNullOrWhiteSpace(subject)
                ? "sub=(unavailable)"
                : $"sub='{subject}'";
            var detailMsg = $"ServiceAccount token loaded from '{resolvedPath}' ({subSummary}; jwt=[REDACTED]).";
            _logger.LogDebug("Loaded Kubernetes ServiceAccount token from {Path} ({SubjectSummary})", resolvedPath, subSummary);

            return (
                true,
                jwt,
                VaultDiagnosticHelpers.Step("ServiceAccount Token Load", "Pass", sw.ElapsedMilliseconds, detailMsg),
                null);
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or NotSupportedException)
        {
            sw.Stop();
            var detail = $"Unable to read Kubernetes ServiceAccount token at '{resolvedPath}': {ex.Message}";
            _logger.LogWarning(ex, "I/O error reading Kubernetes ServiceAccount token from {Path}", resolvedPath);
            return (
                false,
                null,
                VaultDiagnosticHelpers.Step("ServiceAccount Token Load", "Fail", sw.ElapsedMilliseconds, detail),
                detail);
        }
    }

    private string ResolveTokenPath(string? path)
    {
        if (string.IsNullOrWhiteSpace(path))
        {
            return string.Empty;
        }

        if (!string.IsNullOrWhiteSpace(_contentRootPath))
        {
            return Path.IsPathRooted(path)
                ? Path.GetFullPath(path)
                : Path.GetFullPath(Path.Combine(_contentRootPath, path));
        }

        return _certificateLoader.ResolvePath(path);
    }

    internal static string? TryExtractJwtSubject(string jwt)
    {
        if (string.IsNullOrWhiteSpace(jwt))
        {
            return null;
        }

        var firstDot = jwt.IndexOf('.');
        if (firstDot <= 0)
        {
            return null;
        }

        var secondDot = jwt.IndexOf('.', firstDot + 1);
        if (secondDot <= firstDot + 1)
        {
            return null;
        }

        var payloadSegment = jwt[(firstDot + 1)..secondDot];
        if (!TryDecodeBase64Url(payloadSegment, out var payloadBytes))
        {
            return null;
        }

        try
        {
            using var doc = JsonDocument.Parse(payloadBytes);
            if (doc.RootElement.ValueKind == JsonValueKind.Object &&
                doc.RootElement.TryGetProperty("sub", out var subElement) &&
                subElement.ValueKind == JsonValueKind.String)
            {
                var sub = subElement.GetString();
                return string.IsNullOrWhiteSpace(sub) ? null : sub;
            }
        }
        catch (JsonException)
        {
            // Non-JSON JWT payload is safely ignored for display metadata.
        }

        return null;
    }

    private static bool TryDecodeBase64Url(string input, out byte[] bytes)
    {
        bytes = [];
        if (string.IsNullOrWhiteSpace(input))
        {
            return false;
        }

        var padded = input.Replace('-', '+').Replace('_', '/');
        switch (padded.Length % 4)
        {
            case 2:
                padded += "==";
                break;
            case 3:
                padded += "=";
                break;
            case 1:
                return false;
        }

        try
        {
            bytes = Convert.FromBase64String(padded);
            return true;
        }
        catch (FormatException)
        {
            return false;
        }
    }

    private static void RecordCaPinningStepIfNeeded(
        List<DiagnosticTraceStep> steps,
        Uri baseUri,
        bool usingCustomHandlerFactory,
        ref bool caPinningRecorded,
        string? caPinningStatus,
        string? caPinningDetail)
    {
        if (caPinningRecorded && caPinningStatus is not null && caPinningDetail is not null)
        {
            steps.Add(VaultDiagnosticHelpers.Step("CA Pinning", caPinningStatus, 0, caPinningDetail));
            caPinningRecorded = false;
            return;
        }

        if (usingCustomHandlerFactory)
        {
            steps.Add(VaultDiagnosticHelpers.Step(
                "CA Pinning",
                "Skipped",
                0,
                "Mock HttpMessageHandler active; TLS CA pinning callback skipped in test."));
        }
        else if (baseUri.Scheme == Uri.UriSchemeHttp)
        {
            steps.Add(VaultDiagnosticHelpers.Step(
                "CA Pinning",
                "Skipped",
                0,
                "Plain HTTP Vault address configured; TLS CA pinning not applicable."));
        }
    }

    private static SocketsHttpHandler CreateSocketsHandler(
        X509Certificate2 rootCa,
        int timeoutSeconds,
        Action<string, string> recordCaPinning)
    {
        var sslOptions = new SslClientAuthenticationOptions
        {
            RemoteCertificateValidationCallback = (_, certificate, _, sslPolicyErrors) =>
            {
                var isValid = VaultDirectMtlsClient.ValidateServerCertificateWithPinning(
                    certificate,
                    sslPolicyErrors,
                    rootCa,
                    out var detail);
                recordCaPinning(isValid ? "Pass" : "Fail", detail);
                return isValid;
            }
        };

        return new SocketsHttpHandler
        {
            ConnectTimeout = TimeSpan.FromSeconds(timeoutSeconds),
            PooledConnectionLifetime = TimeSpan.Zero,
            SslOptions = sslOptions
        };
    }

    private static VaultDiagnosticResult FailResult(
        bool directVaultApiCalled,
        IReadOnlyList<DiagnosticTraceStep> steps,
        string errorSummary)
    {
        return new VaultDiagnosticResult(
            Status: VaultAuthStatus.Fail,
            Mode: VaultModes.KubernetesAuth,
            CertSource: KubernetesCertSource,
            SecretMessage: string.Empty,
            SecretSource: string.Empty,
            DirectVaultApiCalled: directVaultApiCalled,
            Steps: steps,
            ErrorSummary: errorSummary);
    }
}
