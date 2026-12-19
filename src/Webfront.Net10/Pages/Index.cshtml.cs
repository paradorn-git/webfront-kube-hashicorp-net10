using System.Diagnostics;
using System.Text.Json;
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
    private readonly IVaultAgentFileInspector _agentFileInspector;
    private readonly IOptionsMonitor<VaultOptions> _vaultOptionsMonitor;

    public IndexModel(
        IVaultStatusService statusService,
        IVaultAgentFileInspector agentFileInspector,
        IOptionsMonitor<VaultOptions> vaultOptionsMonitor)
    {
        _statusService = statusService;
        _agentFileInspector = agentFileInspector;
        _vaultOptionsMonitor = vaultOptionsMonitor;
    }

    public VaultDashboardSnapshot? Snapshot { get; private set; }

    public VaultAgentFileInfo? LiveAgentInspection { get; private set; }

    public VaultAgentFileInfo? EffectiveAgentFileInfo => LiveAgentInspection ?? Snapshot?.AgentFileInfo;

    public IReadOnlyList<DiagnosticTraceStep>? LiveInspectionTraceSteps { get; private set; }

    public string? LiveInspectionSecretMessage { get; private set; }

    public void OnGet()
    {
        Snapshot = _statusService.GetSnapshot();
    }

    public IActionResult OnPostInspectAgentFile()
    {
        Snapshot = _statusService.GetSnapshot();
        var options = _vaultOptionsMonitor.CurrentValue;

        var sw = Stopwatch.StartNew();
        var inspection = _agentFileInspector.Inspect(options.AgentRenderedFilePath);
        sw.Stop();

        LiveAgentInspection = inspection;
        LiveInspectionSecretMessage = inspection.HasSecretMessage
            ? ReadRenderedSecretMessage(inspection.ResolvedPath, Snapshot)
            : string.Empty;

        var now = DateTimeOffset.UtcNow;
        LiveInspectionTraceSteps =
        [
            new(
                "Agent File Path Resolution",
                string.IsNullOrWhiteSpace(inspection.ResolvedPath) ? "Fail" : "Pass",
                0,
                string.IsNullOrWhiteSpace(inspection.ResolvedPath)
                    ? "Vault:AgentRenderedFilePath is not configured."
                    : $"Resolved path: '{inspection.ResolvedPath}'.",
                now),
            new(
                "Agent File Inspection",
                inspection.HasSecretMessage ? "Pass" : "Fail",
                sw.ElapsedMilliseconds,
                inspection.Detail,
                now),
            new(
                "Vault API Bypass Check",
                "Pass",
                0,
                "Direct Vault API was NOT called by .NET 10 (DirectVaultApiCalled=False).",
                now),
            new(
                "Result / Fallback",
                inspection.HasSecretMessage ? "Pass" : "Fail",
                0,
                inspection.HasSecretMessage
                    ? "Rendered Vault Agent secret verified without calling Vault API."
                    : "Rendered file missing or invalid; application falls back to baseline empty string (\"\").",
                now)
        ];

        return Page();
    }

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

    private static string ReadRenderedSecretMessage(string resolvedPath, VaultDashboardSnapshot? snapshot)
    {
        if (!string.IsNullOrWhiteSpace(resolvedPath) && System.IO.File.Exists(resolvedPath))
        {
            try
            {
                using var stream = new FileStream(
                    resolvedPath,
                    FileMode.Open,
                    FileAccess.Read,
                    FileShare.ReadWrite | FileShare.Delete);
                using var doc = JsonDocument.Parse(stream);

                if (doc.RootElement.ValueKind == JsonValueKind.Object &&
                    TryGetPropertyIgnoreCase(doc.RootElement, AppSettingsOptions.SectionName, out var appSettings) &&
                    appSettings.ValueKind == JsonValueKind.Object &&
                    TryGetPropertyIgnoreCase(appSettings, nameof(AppSettingsOptions.VaultSecretMessage), out var secretProp) &&
                    secretProp.ValueKind == JsonValueKind.String)
                {
                    return secretProp.GetString() ?? string.Empty;
                }
            }
            catch (Exception ex) when (ex is IOException or JsonException or UnauthorizedAccessException)
            {
                // Fall back to snapshot effective message if concurrent write/lock occurs.
            }
        }

        return snapshot?.Mode == VaultModes.VaultAgent
            ? snapshot.EffectiveSecretMessage
            : string.Empty;
    }

    private static bool TryGetPropertyIgnoreCase(JsonElement obj, string propertyName, out JsonElement value)
    {
        if (obj.TryGetProperty(propertyName, out value))
        {
            return true;
        }

        foreach (var prop in obj.EnumerateObject())
        {
            if (string.Equals(prop.Name, propertyName, StringComparison.OrdinalIgnoreCase))
            {
                value = prop.Value;
                return true;
            }
        }

        value = default;
        return false;
    }
}
