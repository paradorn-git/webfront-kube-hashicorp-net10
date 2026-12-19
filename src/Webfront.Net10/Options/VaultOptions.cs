using System.Text.Json.Serialization;

namespace Webfront.Net10.Options;

[JsonConverter(typeof(JsonStringEnumConverter))]
public enum VaultMode
{
    Local,
    VaultAgent
}

public static class VaultModes
{
    public const string Local = nameof(VaultMode.Local);
    public const string VaultAgent = nameof(VaultMode.VaultAgent);
}

public sealed class VaultOptions
{
    public const string SectionName = "Vault";

    public string Mode { get; set; } = VaultModes.VaultAgent;

    /// <summary>
    /// Display metadata only. The application makes zero HTTP calls to Vault in Mode 1.
    /// </summary>
    public string Address { get; set; } = "https://localhost:8200";

    public string AgentRenderedFilePath { get; set; } = "../../vault/agent/appsettings.vault.json";

    public bool TryParseMode(out VaultMode parsedMode)
    {
        if (string.IsNullOrWhiteSpace(Mode))
        {
            parsedMode = VaultMode.VaultAgent;
            return true;
        }

        return Enum.TryParse(Mode.Trim(), ignoreCase: true, out parsedMode)
            && Enum.IsDefined(parsedMode);
    }

    public VaultMode ResolveMode()
    {
        return TryParseMode(out var parsedMode) ? parsedMode : VaultMode.VaultAgent;
    }
}
