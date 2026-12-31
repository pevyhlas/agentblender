using System.Diagnostics;
using System.Text.Json;
using System.Text.Json.Nodes;
using Abl.Core.Config;
using Abl.Core.Delivery;
using Abl.Core.Telemetry;
using Abl.Core.Trajectories;
using Xunit;
using Xunit.Abstractions;

namespace Abl.Core.Tests;

[Collection("op-telemetry")]
public sealed class StudyReviewTests(ITestOutputHelper log) : IDisposable
{
    private readonly string _root = Directory.CreateTempSubdirectory("study-review-").FullName;
    private readonly StudyRequest _study = RecipeStudy.Parse(RecipeStudy.Example) with { Review = true };
    public void Dispose() => Directory.Delete(_root, true);

    [Fact]
    public void ReviewDoesNotChangeSelectionIdentity()
    {
        var plain = RecipeStudy.Plan(_study with { Review = false });
        Assert.DoesNotContain("\"review\"", JsonSerializer.Serialize(plain, JsonSerializerOptions.Web));
        var plan = RecipeStudy.Plan(_study);
        Assert.Equal(plain.Revision, plan.Revision);
        Assert.Empty(plan.Review!.Captures);
        Assert.Equal(["warm", "cool", "matte"], plan.Review.Subjects["shield"].States);
        var choice = _study with { Select = "shield.cool", Expected = plain.Revision };
        var chosen = RecipeStudy.Plan(choice).Review!;
        Assert.Equal(["cool"], chosen.Subjects["shield"].States);
        Assert.Empty(chosen.Captures);
        Assert.Throws<AblException>(() => RecipeStudy.Plan(choice with { Variants = [.. _study.Variants.Reverse()] }));
        var verified = new DeliveryVerifyResult(true, 1, [], null) { Handoff = new("descriptor", "digest", "payload/still.png", "pin", 256, 256, "snapshot") };
        var delivery = chosen.Delivered(verified);
        Assert.Equal("snapshot", delivery.RecipeSnapshotSha256);
        Assert.Equal("shield.cool", delivery.Selection);
        Assert.Equal(new ReviewPin("payload/still.png", "pin"), delivery.Captures["shield.p256.inventory.cool"]);
        Assert.Throws<AblException>(() => chosen.Delivered(verified with { Pass = false }));
        Assert.Throws<AblException>(() => chosen.Delivered(verified with { Handoff = null }));
        Assert.Throws<AblException>(() => chosen.Delivered(verified with { Handoff = verified.Handoff with { Height = 1 } }));
    }

    private BatchResult Drafts()
    {
        var paths = Enumerable.Range(0, 3).Select(i => Path.Combine(_root, $"v{i:D2}.png")).ToArray();
        foreach (var path in paths) File.WriteAllBytes(path, PngProfileTests.Png(256, 256));
        return new(paths, Path.Combine(_root, "sheet.png"), "local");
    }

    [Fact]
    public void CopiesAreSeparateAndKeyedByName()
    {
        var batch = Drafts();
        var plan = RecipeStudy.Plan(_study with { Variants = [new("Cool", "clay"), new("cool", "slate"), new("Cold", "brass")] }).Review!;
        var result = plan.Drafts(batch, default);
        Assert.Equal("drafts", result.Kind);
        Assert.Equal(3, result.Captures.Count);
        Assert.Equal("review/v00.png", result.Captures["shield.p256.inventory.Cool"].File);
        var target = "shield.p256.inventory.cool";
        var pin = result.Captures[target];
        Assert.Equal("review/v01.png", pin.File);
        var bytes = File.ReadAllBytes(Path.Combine(_root, pin.File));
        Assert.Equal(pin.Sha256, AgdStillDescriptor.Hash(bytes));
        var raw = PngProfileTests.Png(256, 256);
        Assert.Equal(raw, File.ReadAllBytes(batch.Renders[1]));
        Assert.Equal(AgdStillDescriptor.Hash(raw), result.OriginalSha256![target]);
        Assert.Equal(PngReader.Normalize(raw), bytes);
        Assert.ThrowsAny<IOException>(() => plan.Drafts(batch, default));
        Assert.Equal(bytes, File.ReadAllBytes(Path.Combine(_root, pin.File)));
        Assert.Single(Directory.GetDirectories(_root));
    }

    [Fact]
    public void FailureLeavesNoPartialCopies()
    {
        var batch = Drafts();
        var plan = RecipeStudy.Plan(_study).Review!;
        Assert.Throws<OperationCanceledException>(() => plan.Drafts(batch, new(true)));
        Assert.Throws<AblException>(() => plan.Drafts(batch with { Renders = [] }, default));
        var last = batch.Renders[^1];
        File.WriteAllBytes(last, PngProfileTests.Png());
        Assert.Throws<AblException>(() => plan.Drafts(batch, default));
        using (var file = File.Create(last)) file.SetLength(4194305);
        Assert.Throws<AblException>(() => plan.Drafts(batch, default));
        File.Delete(last);
        File.CreateSymbolicLink(last, batch.Renders[0]);
        Assert.Throws<AblException>(() => plan.Drafts(batch, default));
        Assert.Empty(Directory.GetDirectories(_root));
    }

    [Fact]
    public async Task OperationEvidenceRemainsContentFree()
    {
        await using var harness = new GpuHarness(HostPlatform.Linux);
        var spans = new List<Activity>();
        using var listener = new ActivityListener
        {
            // The first source can be announced before its static field assignment.
            ShouldListenTo = source => source.Name == AblTelemetry.SourceName,
            Sample = (ref ActivityCreationOptions<ActivityContext> _) => ActivitySamplingResult.AllData,
            ActivityStopped = spans.Add
        };
        ActivitySource.AddActivityListener(listener);
        var track = JsonNode.Parse(RecipeStudy.ShotExample)!;
        track["shot"]!["count"] = 36;
        track["shot"]!["window"] = new JsonObject { ["start"] = 24, ["count"] = 12 };
        track["shot"]!["via"] = JsonNode.Parse("""[{"frame":20,"pose":"right"}]""");
        foreach (var (example, enabled) in new[] { (RecipeStudy.Example, false), (RecipeStudy.Example, true),
            (RecipeStudy.ShotExample, true), (track.ToJsonString(), true) })
        {
            var input = JsonNode.Parse(example)!;
            input["review"] = enabled;
            input["dryRun"] = true;
            var (status, body) = await harness.RestAsync("recipe_study", new JsonObject { ["request"] = input });
            Assert.Equal(200, status);
            Assert.Equal(enabled, body.ContainsKey("review"));
            var span = Assert.Single(spans);
            Assert.Equal("recipe_study", span.GetTagItem("abl.op"));
            Assert.Equal("ok", span.GetTagItem("abl.outcome"));
            Assert.Equal("none", span.GetTagItem("abl.tier"));
            Assert.All(span.TagObjects, pair => Assert.Contains(pair.Key, new[] { "abl.op", "abl.outcome", "abl.tier", "abl.payload_bytes" }));
            var bytes = Assert.IsType<long>(span.GetTagItem("abl.payload_bytes"));
            Assert.InRange(bytes, 1, 8192);
            log.WriteLine($"review={enabled} window={input["shot"]?["window"] != null} outcome=ok tier=none bytes={bytes} elapsed={span.Duration.TotalMilliseconds} ms");
            spans.Clear();
        }
    }
}
