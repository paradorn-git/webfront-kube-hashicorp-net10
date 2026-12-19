using System.Text.Json;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Hosting;
using Webfront.Net10.Models;

namespace Webfront.Net10.Services;

public sealed class VaultAgentFileInspector : IVaultAgentFileInspector
{
    private readonly string _contentRootPath;

    [ActivatorUtilitiesConstructor]
    public VaultAgentFileInspector(IHostEnvironment hostEnvironment)
        : this(hostEnvironment.ContentRootPath)
    {
    }

    public VaultAgentFileInspector(string contentRootPath)
    {
        _contentRootPath = string.IsNullOrWhiteSpace(contentRootPath)
            ? Directory.GetCurrentDirectory()
            : Path.GetFullPath(contentRootPath);
    }

    public string ResolvePath(string agentRenderedFilePath)
    {
        if (string.IsNullOrWhiteSpace(agentRenderedFilePath))
        {
            return string.Empty;
        }

        return Path.IsPathRooted(agentRenderedFilePath)
            ? Path.GetFullPath(agentRenderedFilePath)
            : Path.GetFullPath(Path.Combine(_contentRootPath, agentRenderedFilePath));
    }

    public VaultAgentFileInfo Inspect(string agentRenderedFilePath)
    {
        var resolvedPath = ResolvePath(agentRenderedFilePath);

        if (string.IsNullOrWhiteSpace(resolvedPath))
        {
            return new VaultAgentFileInfo(
                Exists: false,
                ResolvedPath: string.Empty,
                LastModifiedUtc: null,
                IsValidJson: false,
                HasSecretMessage: false,
                SecretSource: null,
                ServiceIdentity: null,
                RenderedBy: null,
                Detail: "Vault:AgentRenderedFilePath is not configured.");
        }

        if (!File.Exists(resolvedPath))
        {
            return new VaultAgentFileInfo(
                Exists: false,
                ResolvedPath: resolvedPath,
                LastModifiedUtc: null,
                IsValidJson: false,
                HasSecretMessage: false,
                SecretSource: null,
                ServiceIdentity: null,
                RenderedBy: null,
                Detail: $"Vault Agent rendered file not found at '{resolvedPath}'.");
        }

        DateTimeOffset? lastModifiedUtc = null;
        try
        {
            var lastWriteUtc = File.GetLastWriteTimeUtc(resolvedPath);
            lastModifiedUtc = new DateTimeOffset(DateTime.SpecifyKind(lastWriteUtc, DateTimeKind.Utc));

            using var stream = new FileStream(
                resolvedPath,
                FileMode.Open,
                FileAccess.Read,
                FileShare.ReadWrite | FileShare.Delete);
            using var doc = JsonDocument.Parse(stream);

            if (doc.RootElement.ValueKind != JsonValueKind.Object)
            {
                return new VaultAgentFileInfo(
                    Exists: true,
                    ResolvedPath: resolvedPath,
                    LastModifiedUtc: lastModifiedUtc,
                    IsValidJson: false,
                    HasSecretMessage: false,
                    SecretSource: null,
                    ServiceIdentity: null,
                    RenderedBy: null,
                    Detail: "Vault Agent rendered file root JSON element is not an object.");
            }

            if (!TryGetPropertyIgnoreCase(doc.RootElement, "AppSettings", out var appSettings) ||
                appSettings.ValueKind != JsonValueKind.Object)
            {
                return new VaultAgentFileInfo(
                    Exists: true,
                    ResolvedPath: resolvedPath,
                    LastModifiedUtc: lastModifiedUtc,
                    IsValidJson: true,
                    HasSecretMessage: false,
                    SecretSource: null,
                    ServiceIdentity: null,
                    RenderedBy: null,
                    Detail: "Vault Agent rendered file is valid JSON but missing 'AppSettings' section.");
            }

            var secretMessage = GetStringProperty(appSettings, "VaultSecretMessage");
            var secretSource = GetStringProperty(appSettings, "VaultSecretSource");
            var serviceIdentity = GetStringProperty(appSettings, "VaultServiceIdentity");
            var renderedBy = GetStringProperty(appSettings, "VaultRenderedBy");
            var hasSecret = !string.IsNullOrWhiteSpace(secretMessage);

            var detail = hasSecret
                ? $"Vault Agent file valid at '{resolvedPath}' (LastModifiedUtc={lastModifiedUtc:O}, HasSecretMessage=True)."
                : $"Vault Agent file at '{resolvedPath}' is valid JSON, but 'AppSettings:VaultSecretMessage' is empty or missing.";

            return new VaultAgentFileInfo(
                Exists: true,
                ResolvedPath: resolvedPath,
                LastModifiedUtc: lastModifiedUtc,
                IsValidJson: true,
                HasSecretMessage: hasSecret,
                SecretSource: secretSource,
                ServiceIdentity: serviceIdentity,
                RenderedBy: renderedBy,
                Detail: detail);
        }
        catch (JsonException ex)
        {
            return new VaultAgentFileInfo(
                Exists: true,
                ResolvedPath: resolvedPath,
                LastModifiedUtc: lastModifiedUtc,
                IsValidJson: false,
                HasSecretMessage: false,
                SecretSource: null,
                ServiceIdentity: null,
                RenderedBy: null,
                Detail: $"Vault Agent rendered file at '{resolvedPath}' contains invalid JSON: {ex.Message}");
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
        {
            return new VaultAgentFileInfo(
                Exists: true,
                ResolvedPath: resolvedPath,
                LastModifiedUtc: lastModifiedUtc,
                IsValidJson: false,
                HasSecretMessage: false,
                SecretSource: null,
                ServiceIdentity: null,
                RenderedBy: null,
                Detail: $"Unable to read Vault Agent rendered file at '{resolvedPath}': {ex.Message}");
        }
    }

    private static string? GetStringProperty(JsonElement obj, string propertyName)
    {
        if (TryGetPropertyIgnoreCase(obj, propertyName, out var prop) && prop.ValueKind == JsonValueKind.String)
        {
            return prop.GetString();
        }

        return null;
    }

    private static bool TryGetPropertyIgnoreCase(JsonElement obj, string propertyName, out JsonElement value)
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
}
