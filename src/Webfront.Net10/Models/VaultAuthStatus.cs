using System.Text.Json.Serialization;

namespace Webfront.Net10.Models;

[JsonConverter(typeof(JsonStringEnumConverter))]
public enum VaultAuthStatus
{
    LocalDev,
    Pass,
    Fail
}
