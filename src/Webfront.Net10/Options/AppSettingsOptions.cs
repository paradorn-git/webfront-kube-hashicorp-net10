namespace Webfront.Net10.Options;

public sealed class AppSettingsOptions
{
    public const string SectionName = "AppSettings";

    public string VaultSecretMessage { get; set; } = string.Empty;

    public string VaultSecretSource { get; set; } = string.Empty;

    public string VaultServiceIdentity { get; set; } = string.Empty;

    public string VaultRenderedBy { get; set; } = string.Empty;

    public string VaultKvVersion { get; set; } = string.Empty;
}
