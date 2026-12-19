using Microsoft.AspNetCore.Mvc;
using Microsoft.AspNetCore.Mvc.RazorPages;
using Microsoft.Extensions.Options;
using Webfront.Net10.Models;
using Webfront.Net10.Options;
using Webfront.Net10.Services;

namespace Webfront.Net10.Pages;

public sealed class IndexModel : PageModel
{
    private readonly IVaultStatusService _statusService;
    private readonly IVaultDirectMtlsClient _directMtlsClient;
    private readonly IOptionsMonitor<VaultOptions> _vaultOptionsMonitor;

    public IndexModel(
        IVaultStatusService statusService,
        IVaultDirectMtlsClient directMtlsClient,
        IOptionsMonitor<VaultOptions> vaultOptionsMonitor)
    {
        _statusService = statusService;
        _directMtlsClient = directMtlsClient;
        _vaultOptionsMonitor = vaultOptionsMonitor;
    }

    public VaultDashboardSnapshot? Snapshot { get; private set; }

    public VaultDiagnosticResult? LiveTestResult { get; private set; }

    public string? LiveTestActionTitle { get; private set; }

    public void OnGet()
    {
        Snapshot = _statusService.GetSnapshot();
    }

    public Task<IActionResult> OnPostTestDirectAuthorizedAsync(CancellationToken cancellationToken)
        => ExecuteDirectTestAsync(
            VaultDirectTestMode.Authorized,
            "Direct mTLS Live Test — Authorized .pfx (CN=webfront-net10.iis.local)",
            cancellationToken);

    public Task<IActionResult> OnPostTestDirectUnauthorizedAsync(CancellationToken cancellationToken)
        => ExecuteDirectTestAsync(
            VaultDirectTestMode.Unauthorized,
            "Direct mTLS Live Test — Unauthorized .pfx (CN=unauthorized-service.iis.local)",
            cancellationToken);

    public Task<IActionResult> OnPostTestDirectNoCertAsync(CancellationToken cancellationToken)
        => ExecuteDirectTestAsync(
            VaultDirectTestMode.NoCert,
            "Direct mTLS Live Test — No Client Certificate",
            cancellationToken);

    public static string GetStatusBadgeClass(VaultAuthStatus status) => status switch
    {
        VaultAuthStatus.Pass => "status-pill status-pill--pass",
        VaultAuthStatus.Fail => "status-pill status-pill--fail",
        VaultAuthStatus.LocalDev => "status-pill status-pill--local",
        _ => "status-pill status-pill--skipped"
    };

    public static string GetStatusLabel(VaultAuthStatus status) => status switch
    {
        VaultAuthStatus.Pass => "PASS",
        VaultAuthStatus.Fail => "FAIL",
        VaultAuthStatus.LocalDev => "LOCAL DEV",
        _ => status.ToString().ToUpperInvariant()
    };

    private async Task<IActionResult> ExecuteDirectTestAsync(
        VaultDirectTestMode testMode,
        string actionTitle,
        CancellationToken cancellationToken)
    {
        Snapshot = _statusService.GetSnapshot();
        var options = _vaultOptionsMonitor.CurrentValue;

        LiveTestActionTitle = actionTitle;
        LiveTestResult = await _directMtlsClient.ExecuteAsync(options, testMode, cancellationToken);

        return Page();
    }
}
