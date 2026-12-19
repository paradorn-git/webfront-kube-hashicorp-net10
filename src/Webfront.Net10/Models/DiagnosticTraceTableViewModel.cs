namespace Webfront.Net10.Models;

public sealed record DiagnosticTraceTableViewModel(
    string RegionLabelId,
    string Caption,
    IReadOnlyList<DiagnosticTraceStep> Steps);
