namespace Webfront.Net10.Models;

public sealed record VaultAgentFileInfo(
    bool Exists,
    string ResolvedPath,
    DateTimeOffset? LastModifiedUtc,
    bool IsValidJson,
    bool HasSecretMessage,
    string? SecretSource,
    string? ServiceIdentity,
    string? RenderedBy,
    string Detail);
