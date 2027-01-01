using System.Globalization;

namespace Abl.Core.Trajectories;

public static partial class RecipeStudy
{
    internal static async Task<StudyResult> DeliverWindow(StudyResult plan, string output,
        Func<string, Task<StudyResult>> select, CancellationToken ct, Func<StudyProgress, Task>? progress)
    {
        var review = plan.Review!;
        var track = review.Track!;
        var completed = new List<string>();
        var pins = new Dictionary<string, ReviewPin>();
        string? last = null;
        try
        {
            foreach (var row in plan.Index)
            {
                ct.ThrowIfCancellationRequested();
                var selected = await select(row.Target);
                if (selected.Revision != plan.Revision || selected.Selection != row.Target ||
                    selected.Verification is not { Pass: true, Handoff: { } pin } || selected.Delivery == null ||
                    selected.Review?.Track != track)
                    throw new AblException("verification_failed", "Missing or inconsistent window delivery");
                var generation = Path.GetDirectoryName(selected.Delivery.PayloadDir)!;
                var key = row.Camera!.Frame.ToString(CultureInfo.InvariantCulture);
                pins.Add(key, new(Path.GetFileName(generation) + "/" + pin.File, pin.Sha256));
                completed.Add(Path.GetFileName(generation));
                last = selected.Checkpoint;
                if (progress != null)
                    await progress(new([.. completed], selected.Artifact!, last, output));
            }
            ct.ThrowIfCancellationRequested();
            return plan with { Review = review with { Kind = "verifiedWindow",
                Sequence = new(plan.Index[0].Target.Split('.')[0], track.Length, pins) } };
        }
        catch (Exception ex) when (ex is AblException or OperationCanceledException or IOException or UnauthorizedAccessException)
        {
            var error = ex as AblException;
            throw new AblException(error?.Kind ?? (ex is OperationCanceledException ? "cancelled" : "io_error"),
                error?.Message ?? "Window delivery interrupted",
                $"Completed {completed.Count} in {output}: {string.Join(", ", completed)}. {error?.Hint}",
                error?.LastCheckpoint ?? last);
        }
    }
}
