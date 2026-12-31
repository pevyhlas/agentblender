namespace Abl.Core.Rendering;

/// <summary>Render-only worker timings. Column and row are zero-based, in contact sheet order.</summary>
public sealed record VariantMeasurement(int Index, int Column, int Row, int Width, int Height,
    string Engine, string? BlenderVersion, int? RequestedSamples, int RequestedSeed, double? DurationMs)
{
    // Cycles can vary its sampling seed per frame. The worker only sets the base value.
    public int? ConfiguredBaseSeed => Engine is "cycles_cpu" or "cycles_gpu" ? RequestedSeed : null;
    public bool Reused { get; init; }
}

/// <summary>One variant or failed attempt. Null observations stay outside their respective denominators.</summary>
public sealed record StudyObservation(string Engine, double? DurationMs, bool? Accepted = null,
    bool WorkerFailed = false, bool? Recovered = null, bool? ManualEdit = null,
    string? ExpectedRgbaSha256 = null, string? ActualRgbaSha256 = null, double? RecoveryMs = null);

public sealed record EngineSummary(string Engine, int Attempts, int Timed, double TotalMs,
    int Accepted, int Rejected, int Failures, int RecoveryChecks, int Recovered,
    int RepeatChecks, int ExactRepeats, int UnassistedRepeats, double? UnassistedPercent,
    double? MsPerAccepted, double? EstimatedCost, int TimedRecoveries, double? MeanRecoveryMs,
    int RepeatEditChecks);

/// <summary>Local, opt-in accounting. No persistence, telemetry, replay verdict or implicit prices.</summary>
public static class ProductionStudy
{
    public static IReadOnlyList<EngineSummary> Summarize(IEnumerable<StudyObservation> observations,
        IReadOnlyDictionary<string, double>? hourlyRates = null)
    {
        ArgumentNullException.ThrowIfNull(observations);
        var rows = observations.Take(10_001).ToArray();
        if (rows.Length is < 1 or > 10_000)
            throw new ArgumentOutOfRangeException(nameof(observations));
        foreach (var row in rows)
        {
            if (row is null || row.Engine is not ("cycles_cpu" or "cycles_gpu" or "eevee" or "workbench")
                || row.DurationMs is double ms && (!double.IsFinite(ms) || ms < 0 || ms > 86_400_000)
                || !row.WorkerFailed && row.Recovered.HasValue
                || row.RecoveryMs is double recovery && (row.Recovered != true || !double.IsFinite(recovery)
                    || recovery is < 0 or > 86_400_000)
                || row.WorkerFailed && row.Recovered != true && row.Accepted == true
                || (row.ExpectedRgbaSha256 is null) != (row.ActualRgbaSha256 is null)
                || !ValidDigest(row.ExpectedRgbaSha256) || !ValidDigest(row.ActualRgbaSha256))
                throw new ArgumentException("Invalid production observation.", nameof(observations));
        }

        return rows.GroupBy(row => row.Engine).OrderBy(group => group.Key, StringComparer.Ordinal)
            .Select(group =>
            {
                var accepted = group.Count(row => row.Accepted == true);
                var timed = group.Count(row => row.DurationMs.HasValue);
                var total = group.Sum(row => row.DurationMs ?? 0);
                var repeats = group.Where(row => row.ExpectedRgbaSha256 != null).ToArray();
                var checkedEdits = repeats.Count(row => row.ManualEdit.HasValue);
                var unassisted = repeats.Count(row => Exact(row) && row.ManualEdit == false);
                double? cost = null;
                if (hourlyRates != null && hourlyRates.TryGetValue(group.Key, out var rate))
                {
                    if (!double.IsFinite(rate) || rate is < 0 or > 1_000_000)
                        throw new ArgumentOutOfRangeException(nameof(hourlyRates));
                    if (timed == group.Count()) cost = total / 3_600_000 * rate;
                }

                return new EngineSummary(group.Key, group.Count(), timed, total, accepted,
                    group.Count(row => row.Accepted == false), group.Count(row => row.WorkerFailed),
                    group.Count(row => row.Recovered.HasValue), group.Count(row => row.Recovered == true),
                    repeats.Length, repeats.Count(Exact), unassisted,
                    checkedEdits == 0 ? null : 100d * unassisted / checkedEdits,
                    accepted > 0 && timed == group.Count() && group.All(row => row.Accepted.HasValue)
                        ? total / accepted : null, cost, group.Count(row => row.RecoveryMs.HasValue),
                    group.Average(row => row.RecoveryMs), checkedEdits);
            }).ToArray();
    }

    private static bool ValidDigest(string? hash) => hash is null || hash.Length == 64 && hash.All(char.IsAsciiHexDigit);
    private static bool Exact(StudyObservation row) =>
        string.Equals(row.ExpectedRgbaSha256, row.ActualRgbaSha256, StringComparison.OrdinalIgnoreCase);
}
