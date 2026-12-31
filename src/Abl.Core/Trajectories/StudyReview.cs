using Abl.Core.Delivery;
using System.Globalization;
using System.Text.Json.Serialization;

namespace Abl.Core.Trajectories;

public sealed record ReviewSize(int Width, int Height);
public sealed record ReviewSubject(Dictionary<string, ReviewSize> Sizes, string[] Themes, string[] States);
public sealed record ReviewPin(string File, string Sha256);
public sealed record ReviewSequence(string Key, int Length, Dictionary<string, ReviewPin> Frames);
public sealed record ReviewTrack(string Sha256, int Length, int Start, int Count);

/// <summary>Portable, case-sensitive study evidence. Only the receiver can attest decoded samples.</summary>
public sealed record StudyReview(int Version, string Revision, string Kind, string? Selection,
    Dictionary<string, ReviewSubject> Subjects, Dictionary<string, ReviewPin> Captures,
    Dictionary<string, string>? OriginalSha256 = null, string? RecipeSnapshotSha256 = null,
    [property: JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] int? Fps = null,
    [property: JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] ReviewSequence? Sequence = null,
    [property: JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] ReviewTrack? Track = null)
{
    internal static StudyReview Plan(StudyRequest request, string revision)
    {
        int side = request.Render.Res;
        var states = request.Variants.Where(v => request.Select == null || request.Select == $"{request.Study}.{v.Key}")
            .Select(v => v.Key).ToArray();
        var sizes = new Dictionary<string, ReviewSize> { [FormattableString.Invariant($"p{side}")] = new(side, side) };
        return new(1, revision, "plan", request.Select, new() { [request.Study] = new(sizes, [request.Style], states) }, [],
            Fps: request.Shot?.Fps);
    }

    private (string Target, ReviewSize Size) Row(int i)
    {
        var (key, subject) = Subjects.Single();
        var (size, dimensions) = subject.Sizes.Single();
        return ($"{key}.{size}.{subject.Themes.Single()}.{subject.States[i]}", dimensions);
    }

    internal StudyReview Delivered(DeliveryVerifyResult verification)
    {
        var (target, size) = Row(0);
        if (Selection == null || !verification.Pass || verification.Handoff is not { } pin ||
            pin.Width != size.Width || pin.Height != size.Height)
            throw new AblException("verification_failed", "Missing or inconsistent selection evidence.");
        return this with
        {
            Kind = "delivery",
            Captures = new() { [target] = new(pin.File, pin.Sha256) },
            RecipeSnapshotSha256 = pin.RecipeSnapshotSha256
        };
    }

    // Called only for a complete fixed-profile study. No caller-supplied output paths.
    internal StudyReview Drafts(BatchResult batch, CancellationToken ct)
    {
        if (Selection != null || batch.Renders.Count != Subjects.Single().Value.States.Length)
            throw new AblException("review_failed", "Expected one draft per study variant.");
        var root = Path.GetDirectoryName(batch.ContactSheet)!;
        DeliveryPayload.RefuseLinks(root);
        var destination = Path.Combine(root, "review");
        var stage = Path.Combine(root, $".review-{Guid.NewGuid():N}");
        var pins = new Dictionary<string, ReviewPin>();
        var originals = new Dictionary<string, string>();
        ct.ThrowIfCancellationRequested();
        Directory.CreateDirectory(stage);
        try
        {
            for (int i = 0; i < batch.Renders.Count; i++)
            {
                ct.ThrowIfCancellationRequested();
                var (target, size) = Row(i);
                var file = FormattableString.Invariant($"v{i:D2}.png");
                var path = Path.Combine(root, file);
                if (path != batch.Renders[i]) throw new AblException("review_failed", "Unexpected draft location.");
                var raw = DeliveryPayload.ReadBounded(path, 4 * 1024 * 1024);
                var normalized = PngReader.Normalize(raw);
                var header = PngReader.Parse(normalized);
                if (header.Width != size.Width || header.Height != size.Height)
                    throw new AblException("review_failed", "Unexpected draft dimensions.");
                // Batch files and sheet cells are local; handoff names are absolute within the track.
                if (Track != null) file = FormattableString.Invariant($"v{Track.Start + i:D2}.png");
                using var output = new FileStream(Path.Combine(stage, file), FileMode.CreateNew, FileAccess.Write);
                output.Write(normalized);
                pins.Add(target, new($"review/{file}", AgdStillDescriptor.Hash(normalized)));
                originals.Add(target, AgdStillDescriptor.Hash(raw));
            }
            ct.ThrowIfCancellationRequested();
            Directory.Move(stage, destination);
            var sequence = Fps == null ? null : new ReviewSequence(Subjects.Single().Key, Track?.Length ?? pins.Count,
                Enumerable.Range(0, pins.Count).ToDictionary(i => ((Track?.Start ?? 0) + i).ToString(CultureInfo.InvariantCulture),
                    i => pins[Row(i).Target]));
            return this with { Kind = "drafts", Captures = pins, OriginalSha256 = originals, Sequence = sequence };
        }
        finally
        {
            if (Directory.Exists(stage)) Directory.Delete(stage, recursive: true);
        }
    }
}
