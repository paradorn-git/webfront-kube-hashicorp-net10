using Webfront.Net10.Models;

namespace Webfront.Net10.Services;

public interface IVaultAgentFileInspector
{
    string ResolvePath(string agentRenderedFilePath);

    VaultAgentFileInfo Inspect(string agentRenderedFilePath);
}
