using System.Diagnostics;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.IO.Compression;
using System.Security.Cryptography;
using Abl.Core;
using Abl.Core.Delivery;
using Abl.Core.Rendering;
using Abl.Core.Workers;
using Microsoft.Extensions.Logging.Abstractions;
using ModelContextProtocol.Client;
using ModelContextProtocol.Protocol;
using Xunit;

namespace Abl.Integration.Tests;

[Collection("blender")]
[Trait("Category", "BlenderIntegration")]
public class DeliveryExportTests(BlenderFixture fixture)
{
    private const string Artifact = "shared-still";
    internal const string Recipe = """
        import bpy
        bpy.ops.object.select_all(action='SELECT')
        bpy.ops.object.delete(use_global=False)
        scene = bpy.context.scene
        camera_data = bpy.data.cameras.new('StillCamera')
        camera_data.type = 'ORTHO'
        camera_data.ortho_scale = 4
        camera = bpy.data.objects.new('StillCamera', camera_data)
        scene.collection.objects.link(camera)
        camera.location = (0,0,10)
        scene.camera = camera
        for label, x, color, alpha in [('Red',-1,(1,0,0,1),1),('Green',1,(0,.25,0,1),.5)]:
            mesh = bpy.data.meshes.new(label)
            mesh.from_pydata([(x-.5,-.5,0),(x+.5,-.5,0),(x+.5,.5,0),(x-.5,.5,0)],[],[(0,1,2,3)])
            obj = bpy.data.objects.new(label,mesh)
            scene.collection.objects.link(obj)
            material = bpy.data.materials.new(label)
            material.use_nodes = True
            nodes = material.node_tree.nodes
            nodes.clear()
            output = nodes.new('ShaderNodeOutputMaterial')
            emission = nodes.new('ShaderNodeEmission')
            emission.inputs['Color'].default_value = color
            transparent = nodes.new('ShaderNodeBsdfTransparent')
            mix = nodes.new('ShaderNodeMixShader')
            mix.inputs[0].default_value = alpha
            material.node_tree.links.new(transparent.outputs[0],mix.inputs[1])
            material.node_tree.links.new(emission.outputs[0],mix.inputs[2])
            material.node_tree.links.new(mix.outputs[0],output.inputs['Surface'])
            mesh.materials.append(material)
        if params.get('fail'):
            scene.camera = None
        if params.get('publicationConflict'):
            import os
            def conflict(scene):
                stage = os.path.dirname(scene.render.filepath)
                completed = os.path.join(os.path.dirname(stage),os.path.basename(stage).removeprefix('.stage-'))
                os.mkdir(completed)
                with open(os.path.join(completed,'conflict-marker'),'w') as marker: marker.write('preserve')
            bpy.app.handlers.render_pre.append(conflict)
        """;

    private async Task FreezeAsync(string artifact = Artifact)
    {
        var session = await fixture.Sessions.OpenAsync("shared-still-fixture", default);
        try
        {
            await fixture.Sessions.ExecAsync(session.Id, Recipe, null, default);
            fixture.Trajectories.Freeze(session.Id, artifact, null, null);
        }
        finally { await fixture.Sessions.CloseAsync(session.Id); }
    }

    [Fact(Timeout = 180_000)]
    public async Task StillPublishesCompleteSeparatePayloadAndPreservesPriorGeneration()
    {
        Assert.True(fixture.BlenderAvailable, "real Blender required");
        await FreezeAsync();
        var root = Path.Combine(fixture.Root, "deliveries");
        var first = await fixture.Deliveries.ExportAsync(Artifact, root, [], "cycles_cpu", 64, 16, 0, 1, default);
        var generation = Path.GetDirectoryName(first.PayloadDir)!;
        Assert.Equal(["artifact.json", "still.png"], Directory.GetFiles(first.PayloadDir).Select(Path.GetFileName).Order());
        Assert.True(DeliveryPayload.Verify(generation).Pass);
        Assert.False(fixture.Options.AllowUnsupportedBlender, "reference qualification requires the override disabled");
        AssertReferencePolicy(generation, false);
        var firstBytes = File.ReadAllBytes(first.Images[0]);
        var enabledOptions = fixture.Options with { AllowUnsupportedBlender = true };
        await using var enabledPool = new WorkerPool(enabledOptions,
            new WorkerSupervisor(enabledOptions, NullLogger<WorkerSupervisor>.Instance), NullLogger<WorkerPool>.Instance);
        var enabledDelivery = new DeliveryService(enabledOptions, enabledPool, fixture.Store, new GpuLease(), NullLogger<DeliveryService>.Instance);
        var second = await enabledDelivery.ExportAsync(Artifact, root, [], "cycles_cpu", 64, 16, 0, 1, default);
        AssertReferencePolicy(Path.GetDirectoryName(second.PayloadDir)!, true);
        Assert.True(DeliveryPayload.Verify(Path.GetDirectoryName(second.PayloadDir)!).Pass);
        Assert.NotEqual(first.PayloadDir, second.PayloadDir);
        Assert.Equal(firstBytes, File.ReadAllBytes(first.Images[0]));
        var failed = await Assert.ThrowsAsync<AblException>(() => fixture.Deliveries.ExportAsync(Artifact, root,
            [new JsonObject(), new JsonObject()], "cycles_cpu", 64, 16, 0, 1, default));
        Assert.Equal("bad_request", failed.Kind);
        var renderFailed = await Assert.ThrowsAsync<AblException>(() => fixture.Deliveries.ExportAsync(Artifact, root,
            [new JsonObject { ["fail"] = true }], "cycles_cpu", 64, 16, 0, 1, default));
        Assert.Equal("exec_failed", renderFailed.Kind);
        var publishFailed = await Assert.ThrowsAsync<AblException>(() => fixture.Deliveries.ExportAsync(Artifact, root,
            [new JsonObject { ["publicationConflict"] = true }], "cycles_cpu", 64, 16, 0, 1, default));
        Assert.Equal("io_error", publishFailed.Kind);
        Assert.Equal("preserve", File.ReadAllText(Assert.Single(Directory.GetFiles(root, "conflict-marker", SearchOption.AllDirectories))));
        using var canceled = new CancellationTokenSource();
        canceled.Cancel();
        await Assert.ThrowsAnyAsync<OperationCanceledException>(() => fixture.Deliveries.ExportAsync(
            Artifact, root, [], "cycles_cpu", 64, 16, 0, 1, canceled.Token));
        Assert.Equal(firstBytes, File.ReadAllBytes(first.Images[0]));
        Assert.DoesNotContain(Directory.GetDirectories(root), d => Path.GetFileName(d).StartsWith(".stage-"));
        var fresh = new BlenderFixture();
        await fresh.InitializeAsync();
        try
        {
            fresh.Trajectories.Import(Path.Combine(first.ReplaySourceDir, Artifact));
            Assert.True((await fresh.Trajectories.ReplayAsync(Artifact, default)).Pass);
        }
        finally { await fresh.DisposeAsync(); }
        File.AppendAllText(first.Images[0], "tamper");
        Assert.False(DeliveryPayload.Verify(generation).Pass);
    }

    private static void AssertReferencePolicy(string generation, bool allow)
    {
        var receipt = JsonNode.Parse(File.ReadAllText(Path.Combine(generation, "delivery.json")))!;
        var snapshot = JsonNode.Parse(File.ReadAllText(Path.Combine(generation, "recipe-snapshot.json")))!;
        // Handwritten production oracle, not the capture helper or current classifier.
        var expected = JsonNode.Parse("""
            {"supportedLine":"5.2.x","referenceVersion":"5.2.1","support":"reference","allowUnsupported":false}
            """)!;
        expected["allowUnsupported"] = allow;
        Assert.Equal(expected.ToJsonString(), receipt["producer"]!["blenderPolicy"]!.ToJsonString());
        Assert.Equal(expected.ToJsonString(), snapshot["blenderPolicy"]!.ToJsonString());
        Assert.Equal(receipt["producer"]!["blenderVersion"]!.GetValue<string>(), snapshot["blenderVersion"]!.GetValue<string>());
        Assert.DoesNotContain("blenderPolicy", File.ReadAllText(Path.Combine(generation, "payload", "artifact.json")));
    }

    /// <summary>
    /// 009 T009 (plan D12): the render reply's <c>device</c> sits outside its <c>settings</c>,
    /// so a <c>cycles_gpu</c> delivery (the default engine) leaves the receipt unchanged: the
    /// receipt's <c>render</c> keys, its effective settings and the recipe snapshot's
    /// <c>render</c> match a golden list. Device evidence is separate from those fields. It needs a GPU backend
    /// (<c>OptixQualification</c>; the hosted lane has no GPU and excludes it).
    /// </summary>
    [Fact(Timeout = 180_000)]
    [Trait("Category", "OptixQualification")]
    public async Task GpuDeliveryReceiptRenderKeysMatchTheGoldenList()
    {
        Assert.True(fixture.BlenderAvailable, "real Blender required");
        const string artifact = "device-golden-still";
        await FreezeAsync(artifact);
        var result = await fixture.Deliveries.ExportAsync(
            artifact, Path.Combine(fixture.Root, "golden-deliveries"), [], "cycles_gpu", 64, 4, 0, 1, default);
        var generation = Path.GetDirectoryName(result.PayloadDir)!;
        Assert.True(DeliveryPayload.Verify(generation).Pass);

        string[] goldenRender = ["alpha", "colorSpace", "effectiveSettings", "engine", "res", "samples", "seed"];
        string[] goldenSettings =
        [
            "border", "colorManagement", "crop", "depth", "display", "dither", "engine", "exposure", "format",
            "gamma", "height", "look", "mode", "percentage", "pixelAspect", "samples", "seed", "transparent",
            "view", "width",
        ];
        static string[] Keys(JsonNode? node) => [.. node!.AsObject().Select(p => p.Key).Order(StringComparer.Ordinal)];

        var receipt = JsonNode.Parse(await File.ReadAllTextAsync(Path.Combine(generation, DeliveryService.DescriptorName)))!;
        var render = Assert.Single(receipt["items"]!.AsArray())!["render"];
        Assert.Equal(goldenRender, Keys(render));
        Assert.Equal("cycles_gpu", render!["engine"]!.GetValue<string>());
        Assert.Equal(goldenSettings, Keys(render["effectiveSettings"]));
        var snapshot = JsonNode.Parse(await File.ReadAllTextAsync(Path.Combine(generation, "recipe-snapshot.json")))!;
        Assert.Equal(goldenSettings, Keys(snapshot["render"]));
        Assert.Equal("optix", result.Device!.Backend);
        Assert.Equal("optix", snapshot["device"]!["backend"]!.GetValue<string>());
    }

    [RealAgdFact(Timeout = 240_000)]
    public async Task PublicStillOutputPassesPinnedCliAndMcpReceiverAndIndependentSamples()
    {
        Assert.True(fixture.BlenderAvailable, "real Blender required");
        var cli = ToolPaths.VerifiedAssembly(false);
        var mcp = ToolPaths.VerifiedAssembly(true);
        var version = await Run("dotnet", cli, "--version");
        Assert.Equal(ToolPaths.Version + "+3d3d71e2a44fa09594164732b74a9b14cf7b4a18", version.Trim());
        await CheckReceiverAsync(cli, mcp, 64, 64);
        await CheckReceiverAsync(cli, mcp, 96, 48);
    }

    [Fact(Timeout = 120_000)]
    public async Task RectangularPublicProducerDecodesIndependentlyWithoutReceiver()
    {
        var exported = await PublicDeliveryFixture.ExportAsync(Recipe, Artifact,
            Path.Combine(fixture.Root, "public-rectangle"), 96, 48);
        AssertSamples(exported["payloadDir"]!.GetValue<string>(), 96, 48);
    }

    internal static byte[] AssertSamples(string payload, int width, int height)
    {
        var rgba = PngSampleFixture.Decode(File.ReadAllBytes(Path.Combine(payload, "still.png")), width, height);
        var row = height / 2 * width;
        var red = rgba.AsSpan((row + width / 4) * 4, 4);
        // Blender 5.2.1 Cycles CPU quantized this saturated sample to 254 on
        // Linux x64 and 255 on macOS arm64. Keep opacity and other channels exact.
        Assert.InRange(red[0], (byte)254, (byte)255);
        Assert.Equal(0, red[1]);
        Assert.Equal(0, red[2]);
        Assert.Equal(255, red[3]);
        var green = rgba.AsSpan((row + 3 * width / 4) * 4, 4).ToArray();
        Assert.Equal(0, green[0]); Assert.InRange(green[1], (byte)136, (byte)138); Assert.Equal(0, green[2]); Assert.InRange(green[3], (byte)127, (byte)129);
        Assert.Equal(0, rgba[3]);
        return rgba;
    }

    private async Task CheckReceiverAsync(string cli, string mcp, int width, int height)
    {
        // Public producer REST surface, not a missing private authoring step.
        var exported = await PublicDeliveryFixture.ExportAsync(Recipe, Artifact,
            Path.Combine(fixture.Root, $"public-delivery-{width}x{height}"), width, height);
        var payload = exported["payloadDir"]!.GetValue<string>();
        var descriptor = exported["descriptorPath"]!.GetValue<string>();
        var rgba = AssertSamples(payload, width, height);
        foreach (var operation in new[] { "preflight", "verify" })
        {
            var result = JsonNode.Parse(await Run("dotnet", cli, "assets", operation, descriptor, "-f", "json"))!;
            Assert.True(result["ok"]!.GetValue<bool>());
            Assert.False(result["data"]!["admitted"]!.GetValue<bool>());
            Assert.False(result["data"]!["provenanceVerified"]!.GetValue<bool>());
            if (operation == "verify") Assert.Equal(AgdStillDescriptor.Hash(rgba), result["data"]!["files"]![0]!["rgbaSha256"]!.GetValue<string>());
        }
        var receiver = Path.Combine(fixture.Root, $"receiver-{width}x{height}");
        Directory.CreateDirectory(Path.Combine(receiver, "bundle"));
        foreach (var file in Directory.GetFiles(payload)) File.Copy(file, Path.Combine(receiver, "bundle", Path.GetFileName(file)));
        await using var client = await McpClient.CreateAsync(new StdioClientTransport(new()
        {
            Command = "dotnet",
            Arguments = [mcp, "--working-directory", receiver],
        }));
        foreach (var operation in new[] { "preflight_artifact", "verify_artifact" })
        {
            var result = await client.CallToolAsync(operation, new Dictionary<string, object?> { ["descriptorPath"] = "bundle/artifact.json" });
            Assert.False(result.IsError == true, string.Join(" ", result.Content!.OfType<TextContentBlock>().Select(t => t.Text)));
            var data = JsonNode.Parse(result.StructuredContent!.Value.GetRawText())!;
            Assert.True(data["ok"]!.GetValue<bool>());
            Assert.False(data["data"]!["admitted"]!.GetValue<bool>());
            Assert.False(data["data"]!["provenanceVerified"]!.GetValue<bool>());
            if (operation == "verify_artifact")
                Assert.Equal(AgdStillDescriptor.Hash(rgba), data["data"]!["files"]![0]!["rgbaSha256"]!.GetValue<string>());
        }
        // Only alter the receiver copy. Check both tools reject the same changed bytes.
        var png = Path.Combine(receiver, "bundle", "still.png");
        var bytes = File.ReadAllBytes(png);
        bytes[^1] ^= 1;
        File.WriteAllBytes(png, bytes);
        var rejected = await client.CallToolAsync("verify_artifact",
            new Dictionary<string, object?> { ["descriptorPath"] = "bundle/artifact.json" });
        Assert.True(rejected.IsError);
        var refusal = await RunChecked(false, "dotnet", cli, "assets", "verify",
            Path.Combine(receiver, "bundle", "artifact.json"), "-f", "json");
        var failure = JsonNode.Parse(refusal)!;
        Assert.False(failure["ok"]!.GetValue<bool>());
        Assert.Equal("ARTIFACT_CONTENT_MISMATCH", failure["error"]!["code"]!.GetValue<string>());
        Assert.Equal("ARTIFACT_CONTENT_MISMATCH", rejected.StructuredContent!.Value.GetProperty("error").GetProperty("code").GetString());
        var generation = Path.GetDirectoryName(payload)!;
        var abl = PublicDeliveryFixture.CliAssembly;
        var offline = JsonNode.Parse(await Run("dotnet", abl, "delivery", "verify", generation, "--json"))!;
        Assert.True(offline["pass"]!.GetValue<bool>());
        Assert.False(offline["admitted"]!.GetValue<bool>());
        var terse = await Run("dotnet", abl, "delivery", "list", generation);
        Assert.DoesNotContain("observationSha256", terse);
        Assert.Contains("still.png", terse);
    }

    [Theory(Timeout = 180_000)]
    [InlineData(false)]
    [InlineData(true)]
    public async Task DeliveryProfileRestoresEveryOverriddenSetting(bool fail)
    {
        Assert.True(fixture.BlenderAvailable, "real Blender required");
        var worker = await fixture.Pool.TakeAsync(default);
        try
        {
            await worker.RequestAsync("exec", new()
            {
                ["source"] = """
                    import bpy, __main__
                    s = bpy.context.scene
                    s.render.engine = 'BLENDER_WORKBENCH'
                    s.render.resolution_x = 173
                    s.render.resolution_y = 97
                    s.render.resolution_percentage = 61
                    s.render.filepath = 'authored.exr'
                    s.render.image_settings.file_format = 'OPEN_EXR'
                    s.render.image_settings.color_mode = 'RGB'
                    s.render.image_settings.color_depth = '32'
                    s.render.image_settings.color_management = 'OVERRIDE'
                    s.render.film_transparent = False
                    s.render.use_border = True
                    s.render.use_crop_to_border = True
                    s.render.pixel_aspect_x = 2
                    s.render.dither_intensity = .5
                    s.view_settings.exposure = .25
                    s.view_settings.gamma = 1.1
                    s.view_settings.use_curve_mapping = True
                    def observed():
                        return (s.render.engine,s.render.resolution_x,s.render.resolution_y,s.render.resolution_percentage,
                          s.render.filepath,s.render.image_settings.file_format,s.render.image_settings.color_mode,
                          s.render.image_settings.color_depth,s.render.image_settings.color_management,s.render.film_transparent,
                          s.render.use_border,s.render.use_crop_to_border,s.render.pixel_aspect_x,s.render.pixel_aspect_y,
                          s.render.dither_intensity,s.display_settings.display_device,s.view_settings.view_transform,
                          s.view_settings.look,s.view_settings.exposure,s.view_settings.gamma,s.view_settings.use_curve_mapping)
                    __main__.delivery_observed = observed
                    __main__.delivery_expected = observed()
                    if params['fail']: s.camera = None
                    """,
                ["params"] = new JsonObject { ["fail"] = fail },
            }, TimeSpan.FromSeconds(60), default);
            var request = new JsonObject
            {
                ["engine"] = "cycles_cpu",
                ["res"] = 32,
                ["samples"] = 1,
                ["seed"] = 0,
                ["profile"] = true,
                ["out"] = Path.Combine(fixture.Root, "profile-restore-" + Guid.NewGuid().ToString("N") + ".png"),
            };
            if (fail) await Assert.ThrowsAsync<WorkerOpException>(() => worker.RequestAsync("render", request, TimeSpan.FromSeconds(60), default));
            else await worker.RequestAsync("render", request, TimeSpan.FromSeconds(60), default);
            await worker.RequestAsync("exec", new()
            {
                ["source"] = "import __main__\nassert __main__.delivery_observed() == __main__.delivery_expected",
            }, TimeSpan.FromSeconds(60), default);
        }
        finally { await worker.ShutdownAsync(); await worker.DisposeAsync(); }
    }

    internal static Task<string> Run(string executable, params string[] arguments) =>
        RunChecked(true, executable, arguments);

    private static async Task<string> RunChecked(bool success, string executable, params string[] arguments)
    {
        var start = new ProcessStartInfo(executable) { RedirectStandardOutput = true, RedirectStandardError = true };
        foreach (var argument in arguments) start.ArgumentList.Add(argument);
        using var process = Process.Start(start)!;
        var output = process.StandardOutput.ReadToEndAsync(); var error = process.StandardError.ReadToEndAsync();
        using var deadline = new CancellationTokenSource(TimeSpan.FromSeconds(60));
        try { await process.WaitForExitAsync(deadline.Token); }
        catch { process.Kill(true); throw; }
        Assert.True((process.ExitCode == 0) == success, await error + await output);
        return await output;
    }
}

internal static class ToolPaths
{
    internal const string Version = "1.0.0-experimental.14";
    internal static string? Cli => Environment.GetEnvironmentVariable("AGD_CLI");
    internal static string? Mcp => Environment.GetEnvironmentVariable("AGD_MCP");

    internal static string Installed(string? shim, bool mcp)
    {
        if (!File.Exists(shim) || Path.GetFileName(shim) != (mcp ? "agd-mcp" : "agd"))
            throw new InvalidOperationException("Set both AGD_CLI and AGD_MCP to the installed agd and agd-mcp paths.");
        var store = Path.Combine(Path.GetDirectoryName(Path.GetFullPath(shim))!, ".store");
        var package = mcp ? "pv.agentgraphicdesign.mcp" : "pv.agentgraphicdesign.cli";
        var installed = Path.Combine(store, package, Version, package, Version);
        if (!Directory.Exists(installed)) throw new InvalidOperationException($"Install {package} {Version}.");
        return installed;
    }

    public static string VerifiedAssembly(bool mcp)
    {
        var installed = Installed(mcp ? Mcp : Cli, mcp);
        var package = Path.GetFileName(Path.GetDirectoryName(installed));
        var archivePath = Path.Combine(installed, $"{package}.{Version}.nupkg");
        var expectedHash = mcp ? "2ed19608d0f15736810d9634c810b5fd3346e45b709acf1a53fff8a7adca921d"
            : "9374064786880e59bc1cd68f2ea14a2e6c91d76b2c2134ef7e661de00e0b016f";
        using var archiveBytes = File.OpenRead(archivePath);
        Assert.Equal(expectedHash, Convert.ToHexStringLower(SHA256.HashData(archiveBytes)));
        archiveBytes.Position = 0;
        var payload = Path.Combine(installed, "tools/net10.0/any");
        using var archive = new ZipArchive(archiveBytes);
        var declared = new HashSet<string>(StringComparer.Ordinal);
        foreach (var entry in archive.Entries)
        {
            const string prefix = "tools/net10.0/any/";
            if (!entry.FullName.StartsWith(prefix, StringComparison.Ordinal) || entry.FullName.EndsWith('/')) continue;
            var relative = entry.FullName[prefix.Length..];
            Assert.False(Path.IsPathRooted(relative) || relative.Split('/').Any(p => p is "." or ".."));
            var file = Path.Combine(payload, relative);
            for (var parent = file; parent is not null && parent != Path.GetDirectoryName(installed); parent = Path.GetDirectoryName(parent))
                Assert.False((File.GetAttributes(parent) & FileAttributes.ReparsePoint) != 0, "link in approved package payload");
            using var installedBytes = File.OpenRead(file);
            using var packagedBytes = entry.Open();
            Assert.Equal(SHA256.HashData(packagedBytes), SHA256.HashData(installedBytes));
            declared.Add(relative);
        }
        Assert.NotEmpty(declared);
        Assert.Equal(declared.Order(), Directory.GetFiles(payload, "*", SearchOption.AllDirectories).Select(p => Path.GetRelativePath(payload, p).Replace('\\', '/')).Order());
        return Path.Combine(payload, mcp ? "agd-mcp.dll" : "agd.dll");
    }
}

public class ReceiverPackageTests
{
    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public void RequiresMatchingShimPackageAndVersion(bool mcp)
    {
        var store = Directory.CreateTempSubdirectory();
        try
        {
            var shim = Path.Combine(store.FullName, mcp ? "agd-mcp" : "agd");
            Assert.Throws<InvalidOperationException>(() => ToolPaths.Installed(null, mcp));
            Assert.Throws<InvalidOperationException>(() => ToolPaths.Installed(shim, mcp));
            File.WriteAllText(shim, "");
            var package = mcp ? "pv.agentgraphicdesign.mcp" : "pv.agentgraphicdesign.cli";
            string Layout(string id, string version) => $".store/{id}/{version}/{id}/{version}";
            store.CreateSubdirectory(Layout(package, "0.3.0"));
            store.CreateSubdirectory(Layout("other." + package, ToolPaths.Version));
            Assert.Throws<InvalidOperationException>(() => ToolPaths.Installed(shim, mcp));
            var expected = store.CreateSubdirectory(Layout(package, ToolPaths.Version));
            Assert.Equal(expected.FullName, ToolPaths.Installed(shim, mcp));
            Assert.Throws<InvalidOperationException>(() => ToolPaths.Installed(shim, !mcp));
        }
        finally { store.Delete(true); }
    }
}

public sealed class RealAgdFactAttribute : FactAttribute
{
    public RealAgdFactAttribute()
    {
        if (ToolPaths.Cli == null && ToolPaths.Mcp == null)
            Skip = $"Optional AGD {ToolPaths.Version} receiver qualification: set AGD_CLI and AGD_MCP.";
    }
}
