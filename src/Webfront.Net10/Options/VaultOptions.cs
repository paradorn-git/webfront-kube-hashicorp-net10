using System.Text.Json.Serialization;

namespace Webfront.Net10.Options;

[JsonConverter(typeof(JsonStringEnumConverter))]
public enum VaultMode
{
    Local,
    VaultAgent,
    DirectMtls,
    KubernetesAuth
}

[JsonConverter(typeof(JsonStringEnumConverter))]
public enum VaultCertSource
{
    File,
    WindowsStore
}

public static class VaultModes
{
    public const string Local = nameof(VaultMode.Local);
    public const string VaultAgent = nameof(VaultMode.VaultAgent);
    public const string DirectMtls = nameof(VaultMode.DirectMtls);
    public const string KubernetesAuth = nameof(VaultMode.KubernetesAuth);
}

public static class CertSources
{
    public const string File = nameof(VaultCertSource.File);
    public const string WindowsStore = nameof(VaultCertSource.WindowsStore);
}

public sealed class VaultOptions
{
    public const string SectionName = "Vault";

    public string Mode { get; set; } = VaultModes.VaultAgent;

    public string Address { get; set; } = "https://localhost:8200";

    public string KvMount { get; set; } = "secret";

    public string SecretPath { get; set; } = "webfront-net10";

    public string AuthCertMount { get; set; } = "auth/cert";

    public string AuthCertRole { get; set; } = "webfront-net10";

    public string AuthKubernetesMount { get; set; } = "auth/kubernetes";

    public string AuthKubernetesRole { get; set; } = "webfront-net10-k8s";

    public string KubernetesTokenPath { get; set; } = "/var/run/secrets/kubernetes.io/serviceaccount/token";

    public string UnauthorizedKubernetesTokenPath { get; set; } = string.Empty;

    public string AgentRenderedFilePath { get; set; } = "../../vault/agent/appsettings.vault.json";

    public string CaCertPath { get; set; } = "../../certs/root-ca.crt";

    public string CertSource { get; set; } = CertSources.File;

    public string ClientPfxPath { get; set; } = "../../certs/webfront-net10.pfx";

    public string ClientPfxPassword { get; set; } = "changeit";

    public string UnauthorizedPfxPath { get; set; } = "../../certs/unauthorized-service.pfx";

    public string UnauthorizedPfxPassword { get; set; } = "changeit";

    public string CertThumbprint { get; set; } = string.Empty;

    public string CertStoreLocation { get; set; } = "LocalMachine";

    public string CertStoreName { get; set; } = "My";

    public int TimeoutSeconds { get; set; } = 10;

    public bool TryParseMode(out VaultMode parsedMode)
    {
        if (string.IsNullOrWhiteSpace(Mode))
        {
            parsedMode = VaultMode.VaultAgent;
            return true;
        }

        return Enum.TryParse(Mode.Trim(), ignoreCase: true, out parsedMode);
    }

    public VaultMode ResolveMode()
    {
        return TryParseMode(out var parsedMode) ? parsedMode : VaultMode.VaultAgent;
    }

    public VaultCertSource ResolveCertSource()
    {
        if (string.IsNullOrWhiteSpace(CertSource))
        {
            return VaultCertSource.File;
        }

        return Enum.TryParse<VaultCertSource>(CertSource.Trim(), ignoreCase: true, out var parsed)
            ? parsed
            : VaultCertSource.File;
    }
}
