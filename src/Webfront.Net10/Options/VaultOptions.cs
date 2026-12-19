using System.Text.Json.Serialization;

namespace Webfront.Net10.Options;

[JsonConverter(typeof(JsonStringEnumConverter))]
public enum VaultMode
{
    Local,
    DirectMtls
}

public static class VaultModes
{
    public const string Local = nameof(VaultMode.Local);
    public const string DirectMtls = nameof(VaultMode.DirectMtls);
}

public sealed class VaultOptions
{
    public const string SectionName = "Vault";

    public string Mode { get; set; } = VaultModes.DirectMtls;

    public string Address { get; set; } = "https://localhost:8200";

    public string KvMount { get; set; } = "secret";

    public string SecretPath { get; set; } = "webfront-net10";

    public string AuthCertMount { get; set; } = "auth/cert";

    public string AuthCertRole { get; set; } = "webfront-net10";

    public string CaCertPath { get; set; } = "../../certs/root-ca.crt";

    public string ClientPfxPath { get; set; } = "../../certs/webfront-net10.pfx";

    public string ClientPfxPassword { get; set; } = "changeit";

    public string UnauthorizedPfxPath { get; set; } = "../../certs/unauthorized-service.pfx";

    public string UnauthorizedPfxPassword { get; set; } = "changeit";

    public int TimeoutSeconds { get; set; } = 10;

    public bool TryParseMode(out VaultMode parsedMode)
    {
        if (string.IsNullOrWhiteSpace(Mode))
        {
            parsedMode = VaultMode.DirectMtls;
            return true;
        }

        if (Enum.TryParse(Mode.Trim(), ignoreCase: true, out parsedMode) && Enum.IsDefined(parsedMode))
        {
            return true;
        }

        parsedMode = default;
        return false;
    }

    public VaultMode ResolveMode()
    {
        return TryParseMode(out var parsedMode) ? parsedMode : VaultMode.DirectMtls;
    }
}
