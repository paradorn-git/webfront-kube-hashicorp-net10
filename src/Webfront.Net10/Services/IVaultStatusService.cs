using Webfront.Net10.Models;

namespace Webfront.Net10.Services;

public interface IVaultStatusService
{
    VaultDashboardSnapshot GetSnapshot();
}
