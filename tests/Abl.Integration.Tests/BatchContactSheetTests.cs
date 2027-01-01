using System.Text.Json.Nodes;
using Abl.Core;
using Abl.Core.Trajectories;
using Xunit;

namespace Abl.Integration.Tests;

[Collection("blender")]
[Trait("Category", "BlenderIntegration")]
public class BatchContactSheetTests(BlenderFixture fixture)
{
    [Fact]
    public async Task AnimatedWindowDeliversTheReviewedPoses()
    {
        using var limit = new CancellationTokenSource(TimeSpan.FromMinutes(3));
        Task<StudyResult> Run(StudyRequest study, string? output = null) => RecipeStudy.RunAsync(study, output,
            fixture.Sessions, fixture.Trajectories, fixture.Deliveries, limit.Token);
        var input = RecipeStudy.Parse(RecipeStudy.ShotExample);
        var request = input with
        {
            Render = new(Res: 64, Samples: 1),
            Shot = input.Shot! with
            {
                Window = new(2, 2), Lights = [new(1, "raking")],
                Tracks = new() { ["tower"] = [new(0), new(4, Rotation: [0, 0, 140])] }
            }
        };
        var draft = await Run(request);
        var root = Path.Combine(fixture.Root, "animated-window");
        var result = await Run(request with { DeliverSequence = true, Expected = draft.Revision }, root);
        Assert.Equal("verifiedWindow", result.Review!.Kind);
        Assert.Contains("Verified a delivery generation", System.Text.Json.JsonSerializer.Serialize(result));
        Assert.Equal("missing: dry run", (await Run(request with { DryRun = true })).Evidence);
        Assert.Equal(["2", "3"], result.Review.Sequence!.Frames.Keys);
        foreach (var (index, pin) in result.Review.Sequence.Frames)
        {
            var file = Path.Combine(root, pin.File);
            Assert.True(fixture.Deliveries.Verify(Path.GetDirectoryName(Path.GetDirectoryName(file))!).Pass);
            Assert.Equal(PngSampleFixture.Decode(File.ReadAllBytes(draft.Batch!.Renders[index == "2" ? 0 : 1]), 64, 64),
                PngSampleFixture.Decode(File.ReadAllBytes(file), 64, 64));
        }
    }

    [Fact]
    public async Task CancelAfterOneVerifiedGenerationRetainsOnlyItsOutputAndCheckpoint()
    {
        using var limit = new CancellationTokenSource(TimeSpan.FromMinutes(3));
        var input = RecipeStudy.Parse(RecipeStudy.ShotExample);
        var request = input with { Render = new(Res: 64, Samples: 1), Shot = input.Shot! with { Window = new(1, 3) } };
        var root = Path.Combine(fixture.Root, "partial-window");
        var progress = new List<StudyProgress>();
        var error = await Assert.ThrowsAsync<AblException>(() => RecipeStudy.RunAsync(request with
            { DeliverSequence = true, Expected = RecipeStudy.Plan(request).Revision }, root,
            fixture.Sessions, fixture.Trajectories, fixture.Deliveries, limit.Token, row =>
            {
                progress.Add(row);
                limit.Cancel();
                return Task.CompletedTask;
            }));
        var completed = Assert.Single(progress);
        string generation = Assert.Single(completed.Completed);
        Assert.Equal("cancelled", error.Kind);
        Assert.Contains("Completed 1", error.Hint);
        Assert.Contains(generation, error.Hint);
        Assert.NotNull(completed.LastCheckpoint);
        Assert.Equal(completed.LastCheckpoint, error.LastCheckpoint);
        Assert.Equal(Path.Combine(root, generation), Assert.Single(Directory.GetDirectories(root)));
        Assert.Empty(Directory.GetFiles(root));
        Assert.True(fixture.Deliveries.Verify(Path.Combine(root, generation)).Pass);
    }

    [Fact]
    public async Task CameraDraftsReuseMatchingPosesAndSelectTheExactFrame()
    {
        Assert.True(fixture.BlenderAvailable, "Camera qualification requires ABL_BLENDER (Blender 5.2.x)");
        using var limit = new CancellationTokenSource(TimeSpan.FromMinutes(3));
        Task<StudyResult> Run(StudyRequest study, string? output = null) => RecipeStudy.RunAsync(study, output,
            fixture.Sessions, fixture.Trajectories, fixture.Deliveries, limit.Token);
        var request = RecipeStudy.Parse(RecipeStudy.ShotExample) with { Render = new(Res: 64, Samples: 1) };
        var first = await Run(request);
        var sequence = first.Review!.Sequence!;
        Assert.Equal(5, sequence.Length);
        Assert.Equal(5, sequence.Frames.Values.Select(p => p.Sha256).Distinct().Count());
        var root = Path.GetDirectoryName(first.Batch!.ContactSheet)!;
        for (int i = 0; i < sequence.Length; i++)
        {
            var pin = sequence.Frames[i.ToString(System.Globalization.CultureInfo.InvariantCulture)];
            var bytes = File.ReadAllBytes(Path.Combine(root, pin.File));
            Assert.Equal(pin.Sha256, Convert.ToHexStringLower(System.Security.Cryptography.SHA256.HashData(bytes)));
            Assert.Equal(PngSampleFixture.Decode(File.ReadAllBytes(first.Batch.Renders[i]), 64, 64),
                PngSampleFixture.Decode(bytes, 64, 64));
        }
        var next = await Run(request with { Shot = request.Shot! with { Curve = "linear" } });
        Assert.Equal([true, false, true, false, true], next.Batch!.Variants.Select(v => v.Reused));
        var chosen = await Run(request with { Select = first.Index[1].Target, Expected = first.Revision },
            Path.Combine(fixture.Root, "selected-pose"));
        Assert.True(chosen.Verification!.Pass);
        Assert.Null(chosen.Review!.Sequence);
        Assert.Equal(PngSampleFixture.Decode(File.ReadAllBytes(first.Batch.Renders[1]), 64, 64),
            PngSampleFixture.Decode(File.ReadAllBytes(chosen.Delivery!.Images[0]), 64, 64));
        Assert.True((await fixture.Trajectories.ReplayAsync(chosen.Artifact!, limit.Token)).Pass);

        var shot = request.Shot! with { Count = 30, Via = [new(16, "left")], Window = new(15, 4) };
        var earlier = await Run(request with { Shot = shot });
        var later = request with { Shot = shot with { Window = new(17, 3) } };
        var overlap = await Run(later);
        Assert.Equal(earlier.Review!.Track!.Sha256, overlap.Review!.Track!.Sha256);
        Assert.Equal(30, overlap.Review.Sequence!.Length);
        Assert.Equal(["17", "18", "19"], overlap.Review.Sequence.Frames.Keys);
        Assert.Equal(earlier.Review.Sequence!.Frames["17"], overlap.Review.Sequence.Frames["17"]);
        Assert.Equal("review/v17.png", overlap.Review.Sequence.Frames["17"].File);
        Assert.Equal([true, true, false], overlap.Batch!.Variants.Select(v => v.Reused));
        var final = await Run(later with { Select = overlap.Index[0].Target, Expected = overlap.Revision },
            Path.Combine(fixture.Root, "later-pose"));
        Assert.True(final.Verification!.Pass);
        Assert.Equal(overlap.Review.Track, final.Review!.Track);
        Assert.Null(final.Review.Sequence);
        Assert.Equal(PngSampleFixture.Decode(File.ReadAllBytes(overlap.Batch.Renders[0]), 64, 64),
            PngSampleFixture.Decode(File.ReadAllBytes(final.Delivery!.Images[0]), 64, 64));
        Assert.True((await fixture.Trajectories.ReplayAsync(final.Artifact!, limit.Token)).Pass);
    }

    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    [InlineData(true, true)]
    public async Task CompositionReusesOnlyUnchangedDraftsAndShipsFreshReplay(bool library, bool assembly = false)
    {
        if (!fixture.BlenderAvailable) return;
        using var limit = new CancellationTokenSource(TimeSpan.FromMinutes(3));
        Task<StudyResult> Run(StudyRequest study, string? output = null) => RecipeStudy.RunAsync(study, output,
            fixture.Sessions, fixture.Trajectories, fixture.Deliveries, limit.Token);
        var request = RecipeStudy.Parse(assembly ? RecipeStudy.AssemblyExample : library ? RecipeStudy.LibraryExample : RecipeStudy.SceneExample)
            with { Reuse = true, Render = new(Res: 64, Samples: 1) };
        var first = (await Run(request)).Batch!;
        Assert.All(first.Variants, v => Assert.False(v.Reused));
        File.WriteAllBytes(first.Renders[0], [1]);
        if (assembly)
        {
            var old = RecipeStudy.Plan(request);
            request.Library!.Assemblies!["beacon"].Objects["lamp"].At[2] = .7;
            Assert.Throws<Core.AblException>(() => RecipeStudy.Plan(request with { Select = "signal.low", Expected = old.Revision }));
        }
        else if (library) request.Library!.Materials!["gold"].Color[0] = .25;
        else request.Variants[1] = request.Variants[1] with { Lighting = "raking" };
        var second = await Run(request);
        Assert.True(second.Batch!.Variants[0].Reused);
        Assert.Null(second.Batch.Variants[0].DurationMs);
        Assert.False(second.Batch.Variants[1].Reused);
        var cold = (await Run(request with { Reuse = false })).Batch!;
        for (int i = 0; i < 2; i++)
            Assert.Equal(PngSampleFixture.Decode(File.ReadAllBytes(cold.Renders[i]), 64, 64),
                PngSampleFixture.Decode(File.ReadAllBytes(second.Batch.Renders[i]), 64, 64));
        var chosen = await Run(request with { Select = request.Study + ".amber", Expected = second.Revision },
            Path.Combine(fixture.Root, "composed-" + request.Study));
        Assert.True(chosen.Verification!.Pass);
        Assert.Equal(PngSampleFixture.Decode(File.ReadAllBytes(cold.Renders[1]), 64, 64),
            PngSampleFixture.Decode(File.ReadAllBytes(chosen.Delivery!.Images[0]), 64, 64));
        var fresh = new BlenderFixture();
        await fresh.InitializeAsync();
        try
        {
            fresh.Trajectories.Import(Path.Combine(chosen.Delivery.ReplaySourceDir, chosen.Artifact!));
            Assert.True((await fresh.Trajectories.ReplayAsync(chosen.Artifact!, limit.Token)).Pass);
        }
        finally { await fresh.DisposeAsync(); }
        var frozen = fixture.Store.GetFrozen(chosen.Artifact!)!.Ops.Single();
        var mismatch = frozen.Script.Replace("ortho_scale = camera[1]", "ortho_scale = camera[1] + 1");
        Assert.NotEqual(frozen.Script, mismatch);
        var session = await fixture.Sessions.OpenAsync("studio-mismatch", limit.Token);
        try
        {
            var error = await Assert.ThrowsAsync<Core.AblException>(() =>
                fixture.Sessions.ExecAsync(session.Id, mismatch, frozen.Params, limit.Token));
            Assert.Contains("camera framing", error.Message);
        }
        finally { await fixture.Sessions.CloseAsync(session.Id); }
    }

    [Fact]
    public async Task AnimatedCyclesFramesReportOnlyTheConfiguredBaseSeed()
    {
        if (!fixture.BlenderAvailable) return;
        const string name = "animated-seed-batch";
        var session = await fixture.Sessions.OpenAsync(name, default);
        try
        {
            await fixture.Sessions.ExecAsync(session.Id, """
                import bpy
                scene = bpy.context.scene
                scene.cycles.use_animated_seed = True
                scene.frame_set(params["frame"])
                """, new JsonObject { ["frame"] = 1 }, default);
            fixture.Trajectories.Freeze(session.Id, name, null, null);
        }
        finally { await fixture.Sessions.CloseAsync(session.Id); }

        var batch = await fixture.Trajectories.BatchAsync(name,
            [new() { ["frame"] = 1 }, new() { ["frame"] = 2 }],
            40, 2, "cycles_cpu", default, samples: 1, seed: 19);
        Assert.Equal(2, batch.Variants.Count);
        Assert.All(batch.Variants, variant => Assert.Equal(19, variant.ConfiguredBaseSeed));
    }

    [Fact]
    public async Task StudyInterruptionPreservesTheFirstCompleteRowAndCheckpoint()
    {
        if (!fixture.BlenderAvailable) return;
        using var limit = new CancellationTokenSource(TimeSpan.FromMinutes(2));
        var study = RecipeStudy.Parse(RecipeStudy.Example) with { Render = new(Res: 64, Samples: 1) };
        var error = await Assert.ThrowsAsync<Core.AblException>(() => RecipeStudy.RunAsync(study, null,
            fixture.Sessions, fixture.Trajectories, fixture.Deliveries, limit.Token, row =>
            {
                Assert.Equal("shield.warm", Assert.Single(row.Completed));
                Assert.NotNull(row.LastCheckpoint);
                Assert.True(File.Exists(Path.Combine(row.Output, "v00.png")));
                return limit.CancelAsync();
            }));
        Assert.Contains("completed 1: shield.warm", error.Hint);
        Assert.NotNull(error.LastCheckpoint);
        Assert.DoesNotContain("output none", error.Hint);
    }

    [Fact]
    public async Task StudySelectionFreezesChosenSettingsAndDeliversWithoutOverlay()
    {
        if (!fixture.BlenderAvailable) return;
        using var limit = new CancellationTokenSource(TimeSpan.FromMinutes(3));
        var study = RecipeStudy.Parse(RecipeStudy.Example) with { Render = new(Res: 96, Samples: 2) };
        var before = fixture.Sessions.List().Select(s => s.Id).ToArray();
        var sheet = await RecipeStudy.RunAsync(study, null, fixture.Sessions, fixture.Trajectories, fixture.Deliveries, limit.Token);
        Assert.Equal(3, sheet.Batch!.Renders.Count);
        Assert.True(File.Exists(sheet.Batch.ContactSheet));
        var selected = study with { Select = "shield.cool", Expected = sheet.Revision };
        var result = await RecipeStudy.RunAsync(selected, Path.Combine(fixture.Root, "chosen"),
            fixture.Sessions, fixture.Trajectories, fixture.Deliveries, limit.Token);
        Assert.True(result.Verification!.Pass);
        Assert.Equal("cpu", result.Delivery!.Device!.Backend);
        var snapshot = Path.Combine(Path.GetDirectoryName(result.Delivery.PayloadDir)!, "recipe-snapshot.json");
        Assert.Equal("cpu", JsonNode.Parse(File.ReadAllText(snapshot))!["device"]!["backend"]!.GetValue<string>());
        Assert.Equal("slate", fixture.Store.GetFrozen(result.Artifact!)!.Ops.Single().Params!["material"]!.GetValue<string>());
        Assert.True((await fixture.Trajectories.ReplayAsync(result.Artifact!, limit.Token)).Pass);
        Assert.Equal(PngSampleFixture.Decode(File.ReadAllBytes(sheet.Batch.Renders[1]), 96, 96),
            PngSampleFixture.Decode(File.ReadAllBytes(result.Delivery!.Images[0]), 96, 96));
        var fresh = new BlenderFixture();
        await fresh.InitializeAsync();
        try
        {
            fresh.Trajectories.Import(Path.Combine(result.Delivery.ReplaySourceDir, result.Artifact!));
            Assert.True((await fresh.Trajectories.ReplayAsync(result.Artifact!, limit.Token)).Pass);
        }
        finally { await fresh.DisposeAsync(); }
        Assert.Equal(before, fixture.Sessions.List().Select(s => s.Id));
    }

    [Fact]
    public async Task NineVariantsYieldNineRendersAndExactlyOneSheet()
    {
        if (!fixture.BlenderAvailable)
        {
            return; // no Blender on this host; the Blender-integration CI lane always sets $ABL_BLENDER
        }

        var ct = CancellationToken.None;
        var session = await fixture.Sessions.OpenAsync("batch-test", ct);
        await fixture.Sessions.ExecAsync(session.Id, """
            import bpy, bmesh
            size = float(params.get("size", 1))
            mesh = bpy.data.meshes.new("Variant")
            bm = bmesh.new(); bmesh.ops.create_cube(bm, size=size); bm.to_mesh(mesh); bm.free()
            bpy.context.scene.collection.objects.link(bpy.data.objects.new("Variant", mesh))
            bpy.context.scene.eevee.taa_render_samples = 1  # one sample: the assertions check outputs, not quality
            """, new JsonObject { ["size"] = 1 }, ct);
        fixture.Trajectories.Freeze(session.Id, "batch-test-artifact", null, null);
        await fixture.Sessions.CloseAsync(session.Id);

        var table = Enumerable.Range(1, 9)
            .Select(i => new JsonObject { ["size"] = 0.5 + (i * 0.2) })
            .ToList();
        var result = await fixture.Trajectories.BatchAsync(
            "batch-test-artifact", table, res: 96, columns: 3, engine: "eevee", ct);

        // SC-003: nine disk renders, ONE returned montage.
        Assert.Equal(9, result.Renders.Count);
        Assert.Equal(9, result.Variants.Count);
        Assert.All(result.Variants, (row, index) =>
        {
            Assert.Equal((index, index % 3, index / 3), (row.Index, row.Column, row.Row));
            Assert.Equal((96, 96, "eevee"), (row.Width, row.Height, row.Engine));
            Assert.NotNull(row.BlenderVersion);
            Assert.True(row.DurationMs >= 0);
        });
        Assert.All(result.Renders, p => Assert.True(new FileInfo(p).Length > 0));
        Assert.True(new FileInfo(result.ContactSheet).Length > 0);
        var outDir = Path.GetDirectoryName(result.ContactSheet)!;
        Assert.Equal(10, Directory.GetFiles(outDir, "*.png").Length); // 9 variants + 1 sheet
    }
}
