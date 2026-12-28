using System.Text.Json.Nodes;
using Abl.Core.Workers;

namespace Abl.Core.Rendering;

/// <summary>Validated render controls. These never enter the recipe's parameter overlay.</summary>
internal sealed record RenderPlan(int Width, int Height, int? Samples, int Seed, bool Passes, int RecycleEvery,
    TimeSpan? Timeout)
{
    public int LongEdge => Math.Max(Width, Height);
    public JsonNode Resolution => Width == Height ? JsonValue.Create(Width)! : new JsonArray(Width, Height);
    public string? LocalReason => Passes ? "passes" : RecycleEvery > 0 ? "recycle_every" : null;

    // The host survives cancellation and a hard worker kill. Stage both files on the
    // destination volume and only publish after receiving a validated success reply.
    public async Task<JsonObject> RenderAsync(WorkerHandle worker, JsonObject request,
        TimeSpan defaultTimeout, CancellationToken ct)
    {
        if (!Passes)
            return await worker.RequestAsync("render", request, Timeout ?? defaultTimeout, ct).ConfigureAwait(false);

        var png = request["out"]!.GetValue<string>();
        var exr = request["passes_out"]!.GetValue<string>();
        var stage = Path.Combine(Path.GetDirectoryName(png)!, $".abl-passes-{Guid.NewGuid():N}");
        var stagedPng = Path.Combine(stage, "beauty.png");
        var stagedExr = Path.Combine(stage, "passes.exr");
        request["out"] = stagedPng;
        request["passes_out"] = stagedExr;
        try
        {
            Directory.CreateDirectory(stage);
            var published = false;
            try
            {
                var response = await worker.RequestAsync("render", request, Timeout ?? defaultTimeout, ct)
                    .ConfigureAwait(false);
                ct.ThrowIfCancellationRequested();
                if (!File.Exists(stagedPng) || !File.Exists(stagedExr))
                    throw new AblException("io_error", "worker did not produce both requested render files");
                PublishPair(stagedExr, exr, stagedPng, png);
                published = true;
                return response;
            }
            finally
            {
                // RequestAsync kills the worker before propagating a timeout/cancellation.
                try
                {
                    if (Directory.Exists(stage)) Directory.Delete(stage, recursive: true);
                }
                catch (Exception cleanup) when (!published && cleanup is IOException or UnauthorizedAccessException)
                {
                    // Preserve the original timeout, cancellation or worker failure for recovery.
                    System.Diagnostics.Trace.TraceWarning("Render staging cleanup failed: {0}", cleanup.Message);
                }
            }
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
        {
            throw new AblException("io_error", "cannot stage, publish or clean up render passes",
                hint: "check the output directory, file permissions and free space");
        }
    }

    internal static void PublishPair(string stagedExr, string exr, string stagedPng, string png)
    {
        // Keep the backup outside the disposable stage so a failed rollback can be recovered.
        var backup = File.Exists(exr) ? exr + $".{Guid.NewGuid():N}.bak" : null;
        if (backup is null)
            File.Move(stagedExr, exr);
        else
            File.Replace(stagedExr, exr, backup);
        try
        {
            File.Move(stagedPng, png, overwrite: true);
        }
        catch
        {
            try
            {
                if (backup is null) File.Delete(exr);
                else File.Move(backup, exr, overwrite: true);
            }
            catch (Exception rollback) when (rollback is IOException or UnauthorizedAccessException)
            {
                throw new AblException("io_error", "PNG publication and EXR rollback failed",
                    hint: backup is null ? "remove the incomplete EXR before retrying" : $"restore the previous EXR from {backup}");
            }
            throw;
        }
        if (backup is not null) File.Delete(backup);
    }

    public static RenderPlan Create(int square, int? width, int? height, string engine,
        int? samples = null, int seed = 0, bool passes = false, int recycleEvery = 0,
        int limit = 16384, bool preview = false, int? timeoutSeconds = null)
    {
        if (width.HasValue != height.HasValue)
            throw new AblException("bad_request", "supply width and height together");
        var w = width ?? square;
        var h = height ?? square;
        if (w < 1 || h < 1 || w > limit || h > limit)
            throw new AblException("bad_request", $"render dimensions must be 1..{limit} pixels per edge");
        if (samples is < 1 or > 4096 || seed < 0 || recycleEvery < 0)
            throw new AblException("bad_request", "samples must be 1..4096; seed and recycleEvery must be nonnegative");
        if (timeoutSeconds is < 1 or > 86400)
            throw new AblException("bad_request", "timeoutSeconds must be 1..86400 per render");
        if (engine is not ("eevee" or "cycles_cpu" or "cycles_gpu" or "workbench"))
            throw new AblException("bad_request", $"unknown engine '{engine}'; valid: cycles_cpu, cycles_gpu, eevee, workbench");
        if (passes && engine is not ("cycles_cpu" or "cycles_gpu"))
            throw new AblException("bad_request", "passes requires cycles_cpu or cycles_gpu");
        if (preview && Math.Max(w, h) > 512)
        {
            double scale = 512d / Math.Max(w, h);
            w = Math.Max(1, (int)Math.Round(w * scale));
            h = Math.Max(1, (int)Math.Round(h * scale));
        }
        return new(w, h, samples, seed, passes, recycleEvery,
            timeoutSeconds is { } seconds ? TimeSpan.FromSeconds(seconds) : null);
    }
}
