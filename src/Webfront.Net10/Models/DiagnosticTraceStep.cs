namespace Webfront.Net10.Models;

public sealed record DiagnosticTraceStep(
    string StepName,
    string Status,
    long DurationMs,
    string Detail,
    DateTimeOffset TimestampUtc);
