using Microsoft.AspNetCore.Mvc.RazorPages;
using Webfront.Net10.Models;
using Webfront.Net10.Services;

namespace Webfront.Net10.Pages;

public sealed class IndexModel : PageModel
{
    private readonly IVaultStatusService _statusService;

    public IndexModel(IVaultStatusService statusService)
    {
        _statusService = statusService;
    }

    public VaultDashboardSnapshot? Snapshot { get; private set; }

    public void OnGet()
    {
        Snapshot = _statusService.GetSnapshot();
    }
}
