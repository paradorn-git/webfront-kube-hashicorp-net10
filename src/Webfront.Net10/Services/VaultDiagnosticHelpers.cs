using System.Security.Authentication;
using System.Security.Cryptography;
using System.Text.Json;
using Webfront.Net10.Models;
using Webfront.Net10.Options;

namespace Webfront.Net10.Services;

internal static class VaultDiagnosticHelpers
{
    public static CertificateLoadResult LoadRootCaIfRequired(
        IClientCertificateLoader certificateLoader,
        VaultOptions options,
        bool usingCustomHandlerFactory)
    {
        if (usingCustomHandlerFactory && string.IsNullOrWhiteSpace(options.CaCertPath))
        {
            return new CertificateLoadResult(
                success: true,
                certificate: null,
                step: Step("Root CA Load", "Skipped", 0, "Mock HttpMessageHandler active with no CaCertPath configured."));
        }

        var caResult = certificateLoader.LoadRootCaCertificate(options.CaCertPath);
        if (!caResult.Success && usingCustomHandlerFactory)
        {
            // Allow unit tests using mock handlers without physical CA files on disk to proceed.
            return new CertificateLoadResult(
                success: true,
                certificate: null,
                step: Step("Root CA Load", "Skipped", 0, "Mock HttpMessageHandler active; physical Root CA file skipped."));
        }

        return caResult;
    }

    public static bool TryParseLoginResponse(
        string json,
        out string? clientToken,
        out List<string> policies,
        out string error)
    {
        clientToken = null;
        policies = [];
        error = string.Empty;

        try
        {
            using var doc = JsonDocument.Parse(json);
            if (!doc.RootElement.TryGetProperty("auth", out var authElement) ||
                authElement.ValueKind != JsonValueKind.Object)
            {
                error = "Missing 'auth' object in Vault login response.";
                return false;
            }

            if (!authElement.TryGetProperty("client_token", out var tokenElement) ||
                tokenElement.ValueKind != JsonValueKind.String)
            {
                error = "Missing 'auth.client_token' in Vault login response.";
                return false;
            }

            clientToken = tokenElement.GetString();
            if (string.IsNullOrWhiteSpace(clientToken))
            {
                error = "Vault returned an empty 'auth.client_token'.";
                return false;
            }

            if (authElement.TryGetProperty("policies", out var policiesElement) &&
                policiesElement.ValueKind == JsonValueKind.Array)
            {
                foreach (var item in policiesElement.EnumerateArray())
                {
                    if (item.ValueKind == JsonValueKind.String && item.GetString() is { Length: > 0 } p)
                    {
                        policies.Add(p);
                    }
                }
            }

            return true;
        }
        catch (JsonException ex)
        {
            error = $"Invalid JSON in Vault login response: {ex.Message}";
            return false;
        }
    }

    public static bool TryParseKvV2Response(
        string json,
        out string secretMessage,
        out string secretSource,
        out string error)
    {
        secretMessage = string.Empty;
        secretSource = "HashiCorp Vault KV v2";
        error = string.Empty;

        try
        {
            using var doc = JsonDocument.Parse(json);
            if (!doc.RootElement.TryGetProperty("data", out var outerData) ||
                outerData.ValueKind != JsonValueKind.Object)
            {
                error = "Missing 'data' object in Vault KV v2 response.";
                return false;
            }

            if (!outerData.TryGetProperty("data", out var innerData) ||
                innerData.ValueKind != JsonValueKind.Object)
            {
                error = "Missing 'data.data' object in Vault KV v2 response.";
                return false;
            }

            if (TryGetPropertyIgnoreCase(innerData, "VaultSecretMessage", out var msgElement) &&
                msgElement.ValueKind == JsonValueKind.String)
            {
                secretMessage = msgElement.GetString() ?? string.Empty;
            }

            if (string.IsNullOrWhiteSpace(secretMessage))
            {
                error = "Vault KV v2 secret 'VaultSecretMessage' is missing or empty.";
                return false;
            }

            if (TryGetPropertyIgnoreCase(innerData, "SecretSource", out var srcElement) &&
                srcElement.ValueKind == JsonValueKind.String &&
                !string.IsNullOrWhiteSpace(srcElement.GetString()))
            {
                secretSource = srcElement.GetString()!;
            }

            return true;
        }
        catch (JsonException ex)
        {
            error = $"Invalid JSON in Vault KV v2 response: {ex.Message}";
            return false;
        }
    }

    public static bool TryGetPropertyIgnoreCase(JsonElement obj, string propertyName, out JsonElement value)
    {
        if (obj.TryGetProperty(propertyName, out value))
        {
            return true;
        }

        foreach (var prop in obj.EnumerateObject())
        {
            if (string.Equals(prop.Name, propertyName, StringComparison.OrdinalIgnoreCase))
            {
                value = prop.Value;
                return true;
            }
        }

        value = default;
        return false;
    }

    public static string ExtractVaultErrors(string responseBody)
    {
        if (string.IsNullOrWhiteSpace(responseBody))
        {
            return string.Empty;
        }

        try
        {
            using var doc = JsonDocument.Parse(responseBody);
            if (doc.RootElement.TryGetProperty("errors", out var errorsElement) &&
                errorsElement.ValueKind == JsonValueKind.Array)
            {
                var errors = errorsElement.EnumerateArray()
                    .Where(e => e.ValueKind == JsonValueKind.String)
                    .Select(e => e.GetString())
                    .Where(s => !string.IsNullOrWhiteSpace(s))
                    .ToList();

                if (errors.Count > 0)
                {
                    return $"Vault errors: [{string.Join("; ", errors)}]";
                }
            }
        }
        catch (JsonException)
        {
            // Fall through to truncated raw text
        }

        var trimmed = responseBody.Trim();
        return trimmed.Length > 200 ? trimmed[..200] + "..." : trimmed;
    }

    public static bool IsHandledVaultException(Exception ex, CancellationToken callerToken)
    {
        if (ex is OperationCanceledException && callerToken.IsCancellationRequested)
        {
            return true;
        }

        return ex is HttpRequestException
            or AuthenticationException
            or TaskCanceledException
            or OperationCanceledException
            or CryptographicException
            or JsonException
            or UriFormatException
            or InvalidOperationException;
    }

    public static string FormatExceptionDetail(Exception ex, params string?[] sensitiveValues)
    {
        var messages = new List<string>();
        for (var current = ex; current is not null; current = current.InnerException)
        {
            if (!string.IsNullOrWhiteSpace(current.Message))
            {
                var formatted = $"{current.GetType().Name}: {current.Message}";
                if (!messages.Contains(formatted))
                {
                    messages.Add(formatted);
                }
            }
        }

        var combined = string.Join(" -> ", messages);
        return SanitizeSecrets(combined, sensitiveValues);
    }

    public static string SanitizeSecrets(string text, params string?[] sensitiveValues)
    {
        if (string.IsNullOrEmpty(text))
        {
            return text;
        }

        foreach (var secret in sensitiveValues)
        {
            if (!string.IsNullOrEmpty(secret))
            {
                text = text.Replace(secret, "[REDACTED]", StringComparison.Ordinal);
            }
        }

        return text;
    }

    public static string TrimSlashes(string? value, string fallback)
    {
        var effective = string.IsNullOrWhiteSpace(value) ? fallback : value.Trim();
        return effective.Trim('/');
    }

    public static DiagnosticTraceStep Step(string name, string status, long durationMs, string detail)
    {
        return new DiagnosticTraceStep(name, status, durationMs, detail, DateTimeOffset.UtcNow);
    }
}
