using System.Text.Json;
using System.Text.Json.Nodes;
using Abl.Core.Config;
using Abl.Core.Rendering;
using Xunit;

namespace Abl.Core.Tests;

public sealed class ProductionRenderTests
{
    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public void FailedPngPublicationRestoresThePreviousPair(bool existing)
    {
        var root = Directory.CreateTempSubdirectory();
        try
        {
            var exr = Path.Combine(root.FullName, "passes.exr");
            var png = Path.Combine(root.FullName, "beauty.png");
            var staged = Path.Combine(root.FullName, "new.exr");
            if (existing) File.WriteAllText(exr, "old");
            File.WriteAllText(png, "original");
            File.WriteAllText(staged, "new");
            Assert.Throws<FileNotFoundException>(() =>
                RenderPlan.PublishPair(staged, exr, png + ".missing", png));
            Assert.Equal(existing, File.Exists(exr));
            if (existing) Assert.Equal("old", File.ReadAllText(exr));
            Assert.Equal("original", File.ReadAllText(png));
            Assert.Empty(root.GetFiles("*.bak"));
        }
        finally { root.Delete(recursive: true); }
    }

    [Theory]
    [InlineData("""{"width":"96","height":32}""")]
    [InlineData("""{"width":0,"height":32}""")]
    [InlineData("""{"width":90,"height":16385}""")]
    [InlineData("""{"seed":-1}""")]
    [InlineData("""{"samples":0}""")]
    [InlineData("""{"recycleEvery":-1}""")]
    [InlineData("""{"timeoutSeconds":0}""")]
    [InlineData("""{"timeoutSeconds":86401}""")]
    [InlineData("""{"passes":true,"engine":"eevee"}""")]
    [InlineData("""{"passes":1}""")]
    public async Task InvalidBatchControlsAreRejectedBeforeOpeningWorkers(string input)
    {
        await using var h = new GpuHarness(HostPlatform.Linux);
        var body = JsonNode.Parse(input)!.AsObject();
        body["artifact"] = "unused";
        body["paramTable"] = JsonNode.Parse("[{}]");
        var (status, error) = await h.RestAsync("batch_run", body);
        Assert.Equal(400, status);
        Assert.Equal("bad_request", error["kind"]!.GetValue<string>());
        Assert.Empty(h.Frames);
    }

    [Theory]
    [InlineData("render_final")]
    [InlineData("scene_preview")]
    [InlineData("batch_run")]
    [InlineData("delivery_export")]
    public async Task MissingEdgeIsBadRequestBeforeAnyWorkerOnBothSurfaces(string op)
    {
        await using var h = new GpuHarness(HostPlatform.Linux);
        using var rows = JsonDocument.Parse("[{}]");
        var (status, error) = await h.RestAsync(op, new()
        {
            ["session"] = "unused", ["artifact"] = "unused", ["out"] = h.Root,
            ["paramTable"] = JsonNode.Parse("[{}]"), ["width"] = 64,
        });
        Assert.Equal(400, status);
        Assert.Equal("bad_request", error["kind"]!.GetValue<string>());
        var mcp = await GpuHarness.McpErrorAsync(() => op switch
        {
            "render_final" => h.Tools.RenderFinal(session: "unused", height: 64),
            "scene_preview" => h.Tools.ScenePreview("unused", height: 64),
            "batch_run" => h.Tools.BatchRun("unused", rows.RootElement, height: 64),
            _ => h.Tools.DeliveryExport("unused", h.Root, height: 64),
        });
        Assert.Equal("bad_request", mcp.Kind);
        Assert.Empty(h.Frames);
    }

    [Fact]
    public async Task PreviewFitsAndDesktopReceivesPairUnlessIsolated()
    {
        await using var h = new GpuHarness(HostPlatform.Linux, FakeGpu.Optix());
        var session = await h.FreezeAsync("wide");
        await h.Tools.ScenePreview(session.Id, width: 1920, height: 1080);
        var result = await h.Tools.RenderFinal(session.Id, width: 1920, height: 1080);
        Assert.Equal("desktop", result.Tier);
        var local = await h.Tools.RenderFinal(session.Id, engine: "cycles_cpu", isolate: true);
        Assert.Equal("local", local.Tier);
        Assert.Equal("isolate", local.LocalReason);
        Assert.Null(local.FallbackReason);
        var frames = h.Frames.Where(f => f.Op == "render").ToArray();
        Assert.Equal("[512,288]", frames[0].Request!["res"]!.ToJsonString());
        Assert.Equal("[1920,1080]", frames[1].Request!["res"]!.ToJsonString());
        Assert.NotEqual(frames[0].Worker, frames[2].Worker);
        Assert.Equal(1, h.RenderFrames(desktop: true));
    }

    [Fact]
    public async Task RotationPreservesRowsAndKeepsRenderControlsSeparate()
    {
        await using var h = new GpuHarness(HostPlatform.Linux, FakeGpu.Optix());
        h.LocalScript.Gpu = FakeGpu.Metal();
        await h.FreezeAsync("rows");
        var (status, result) = await h.RestAsync("batch_run", new()
        {
            ["artifact"] = "rows", ["paramTable"] = JsonNode.Parse("""[{"seed":7},{"seed":8},{"seed":9}]"""),
            ["width"] = 120, ["height"] = 60, ["samples"] = 2, ["seed"] = 99,
            ["engine"] = "cycles_gpu", ["recycleEvery"] = 2,
        });
        Assert.Equal(200, status);
        Assert.Equal("recycle_every", result["localReason"]!.GetValue<string>());
        Assert.Null(result["fallbackReason"]);
        Assert.Equal(0, h.RenderFrames(desktop: true));
        var frames = h.Frames.Where(f => f.Op == "render").ToArray();
        Assert.Equal(3, frames.Length);
        Assert.Equal(frames[0].Worker, frames[1].Worker);
        Assert.NotEqual(frames[1].Worker, frames[2].Worker);
        Assert.All(frames, f =>
        {
            Assert.Equal(99, f.Request!["seed"]!.GetValue<int>());
            Assert.Equal(2, f.Request["samples"]!.GetValue<int>());
            Assert.Equal("[120,60]", f.Request["res"]!.ToJsonString());
        });
        var execs = h.Frames.Where(f => f.Op == "exec").Skip(1).ToArray();
        Assert.Equal([7, 8, 9], execs.Select(f => f.Request!["params"]!["seed"]!.GetValue<int>()));
        Assert.All(execs, f => Assert.Null(f.Request!["params"]!["samples"]));
        Assert.Equal(1, h.FrameCount("contact_sheet"));
    }

    [Fact]
    public async Task BatchTimeoutStopsRowsAndCanRetryOnFreshWorker()
    {
        await using var h = new GpuHarness(HostPlatform.Linux);
        await h.FreezeAsync("deadline");
        var release = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        h.LocalScript.OnRender = _ => release.Task;
        try
        {
            using var table = JsonDocument.Parse("[{},{}]");
            var result = await GpuHarness.McpErrorAsync(() => h.Tools.BatchRun(
                "deadline", table.RootElement, timeoutSeconds: 1));
            Assert.Equal("timeout", result.Kind);
            Assert.Equal(1, h.RenderFrames());
            Assert.Equal(0, h.FrameCount("contact_sheet"));
        }
        finally
        {
            h.LocalScript.OnRender = null;
            release.TrySetResult();
        }
        var retry = await h.Trajectories.BatchAsync("deadline", [new()], 64, 1, "cycles_cpu", default);
        Assert.Single(retry.Renders);
        Assert.Equal(2, h.Frames.Where(f => f.Op == "render").Select(f => f.Worker).Distinct().Count());
    }

    [Fact]
    public async Task ChangedGpuStopsBeforeRenderingNextRow()
    {
        await using var h = new GpuHarness(HostPlatform.Linux);
        h.LocalScript.Gpu = FakeGpu.Optix();
        await h.FreezeAsync("changed");
        h.LocalScript.OnRender = _ =>
        {
            h.LocalScript.Gpu["devices"]![0]!["name"] = "Other GPU";
            return Task.CompletedTask;
        };
        var error = await Assert.ThrowsAsync<AblException>(() => h.Trajectories.BatchAsync(
            "changed", [new(), new()], 64, 1, "cycles_gpu", default, recycleEvery: 1));
        Assert.Equal("gpu_unavailable", error.Kind);
        Assert.Contains("failed row 2; completed 1/2; output directory: ", error.Hint);
        Assert.Contains(Path.Combine(h.Options.RendersDir, "batch"), error.Hint);
        Assert.Equal(1, h.RenderFrames());
        Assert.Equal(0, h.FrameCount("contact_sheet"));
    }
}
