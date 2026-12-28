using System.Buffers.Binary;
using System.Text.Json.Nodes;
using Abl.Core;
using Abl.Core.Delivery;
using Xunit;

namespace Abl.Integration.Tests;

[Collection("blender")]
public class ProductionRenderTests(BlenderFixture fixture)
{
    [Fact(Timeout = 120_000)]
    [Trait("Category", "BlenderIntegration")]
    public async Task TimeoutAfterPartialExrRetainsOnlyCompletedRowsAndReportsProgress()
    {
        const string name = "partial-passes";
        var session = await fixture.Sessions.OpenAsync(name, default);
        try
        {
            await fixture.Sessions.ExecAsync(session.Id, """
                import bpy
                bpy.context.scene.cycles.use_denoising = False
                if params.get("marker"):
                    def stall(scene, *args, marker=params["marker"]):
                        import time
                        with open(scene.render.filepath, "wb") as file:
                            file.write(b"partial")
                        with open(marker, "w") as file:
                            file.write(scene.render.filepath)
                        time.sleep(60)
                    bpy.app.handlers.render_pre.append(stall)
                """, null, default);
            fixture.Trajectories.Freeze(session.Id, name, null, null);
        }
        finally { await fixture.Sessions.CloseAsync(session.Id); }
        var marker = Path.Combine(fixture.Root, "partial-marker");
        var error = await Assert.ThrowsAsync<AblException>(() => fixture.Trajectories.BatchAsync(
            name, [new(), new() { ["marker"] = marker }, new()], 32, 1, "cycles_cpu",
            default, passes: true, samples: 1, timeoutSeconds: 5));
        Assert.Equal("timeout", error.Kind);
        var partial = File.ReadAllText(marker);
        var stage = Path.GetDirectoryName(partial)!;
        var directory = Path.GetDirectoryName(stage)!;
        Assert.False(Directory.Exists(stage));
        Assert.Equal(["v00.exr", "v00.png"], Directory.GetFileSystemEntries(directory).Select(Path.GetFileName).Order());
        Assert.Contains("transient worker", error.Hint);
        Assert.Contains("failed row 2; completed 1/3; output directory: " + directory, error.Hint);
    }

    [Fact(Timeout = 900_000)]
    [Trait("Category", "MetalQualification")]
    public async Task RecycledMetalBatchProducesBothPassFiles()
    {
        const string name = "metal-rows";
        var session = await fixture.Sessions.OpenAsync(name, default);
        try
        {
            await fixture.Sessions.ExecAsync(session.Id, "import bpy\nbpy.context.scene.cycles.use_denoising = False",
                null, default);
            fixture.Trajectories.Freeze(session.Id, name, null, null);
        }
        finally { await fixture.Sessions.CloseAsync(session.Id); }
        var batch = await fixture.Trajectories.BatchAsync(name, [new(), new()], 64, 2, "cycles_gpu",
            default, 128, 72, passes: true, recycleEvery: 1, samples: 2);
        Assert.Equal("metal", batch.Device?.Backend);
        Assert.Equal(2, batch.PassesPaths!.Count);
        Assert.All(batch.Renders, file => AssertPng(file, 128, 72));
        Assert.All(batch.PassesPaths!, path => ExrSampleFixture.Check(path));
    }

    [Fact(Timeout = 180_000)]
    [Trait("Category", "BlenderIntegration")]
    public async Task RectangularPreviewFinalBatchAndVerifiedStill()
    {
        Assert.True(fixture.BlenderAvailable);
        const string name = "rect-still";
        var session = await fixture.Sessions.OpenAsync(name, default);
        try
        {
            await fixture.Sessions.ExecAsync(session.Id, DeliveryExportTests.Recipe + """

                scene.cycles.samples = 1
                scene.cycles.use_denoising = False
                bpy.data.objects['Red'].pass_index = 7
                bpy.data.objects['Red'].data.materials[0].pass_index = 3
                """, null, default);
            fixture.Trajectories.Freeze(session.Id, name, null, null);
            var preview = await fixture.Sessions.PreviewAsync(session.Id, 512, "cycles_cpu", default, 900, 1800);
            AssertPng(preview.Path, 256, 512);
            var final = await fixture.Sessions.RenderFinalAsync(session.Id, null, "cycles_cpu", 64, 1, null,
                "wait", 42, default, 96, 48, passes: true, isolate: true);
            AssertPng(final.Path, 96, 48);
            ExrSampleFixture.Check(final.PassesPath!, sampleIndices: true);
            var sidecar = JsonNode.Parse(File.ReadAllText(final.SidecarPath))!;
            Assert.Equal(final.PassesPath, sidecar["passesPath"]!.GetValue<string>());
            Assert.Equal(96, sidecar["width"]!.GetValue<int>());
            Assert.Equal(48, sidecar["height"]!.GetValue<int>());
            Assert.Equal("isolate", final.LocalReason);
            Assert.Null(final.FallbackReason);
        }
        finally { await fixture.Sessions.CloseAsync(session.Id); }

        var batch = await fixture.Trajectories.BatchAsync(name, [new(), new()], 64, 2, "cycles_cpu",
            default, 48, 96, passes: true, recycleEvery: 1, samples: 1, seed: 11);
        Assert.Equal(["v00.png", "v01.png"], batch.Renders.Select(Path.GetFileName));
        Assert.All(batch.Renders, file => AssertPng(file, 48, 96));
        Assert.Equal(["v00.exr", "v01.exr"], batch.PassesPaths!.Select(Path.GetFileName));
        Assert.All(batch.PassesPaths!, path => ExrSampleFixture.Check(path));
        Assert.True(File.Exists(batch.ContactSheet));

        var delivery = await fixture.Deliveries.ExportAsync(name, Path.Combine(fixture.Root, "rectangles"),
            [], "cycles_cpu", 64, 1, 0, 1, default, 96, 48);
        var directory = Path.GetDirectoryName(delivery.PayloadDir)!;
        AssertPng(Assert.Single(delivery.Images), 96, 48);
        Assert.True(DeliveryPayload.Verify(directory).Pass);
        var listed = Assert.Single(DeliveryPayload.List(directory).Items);
        Assert.Equal((96, 48), (listed.Width, listed.Height));
        var receipt = Path.Combine(directory, DeliveryService.DescriptorName);
        var data = JsonNode.Parse(File.ReadAllText(receipt))!;
        data["items"]![0]!["render"]!["effectiveSettings"]!["height"] = 96;
        File.WriteAllText(receipt, data.ToJsonString());
        Assert.Throws<AblException>(() => DeliveryPayload.Verify(directory));
    }

    private static void AssertPng(string file, int width, int height)
    {
        var png = File.ReadAllBytes(file);
        Assert.Equal(width, BinaryPrimitives.ReadInt32BigEndian(png.AsSpan(16)));
        Assert.Equal(height, BinaryPrimitives.ReadInt32BigEndian(png.AsSpan(20)));
    }

}
