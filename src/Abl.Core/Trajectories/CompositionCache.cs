using System.Security.Cryptography;
using System.Text.Json;
using System.Text.Json.Nodes;
using Abl.Core.Rendering;
using Abl.Core.Workers;

namespace Abl.Core.Trajectories;

/// <summary>Owned by one daemon. Published paths are never used as cache inputs on a hit.</summary>
internal sealed class CompositionCache
{
    private readonly Dictionary<string, byte[]> _frames = [];
    private readonly Queue<string> _order = [];

    internal static string? Key(WorkerHandle worker, RenderPlan plan, JsonObject parameters)
    {
        if (string.IsNullOrEmpty(worker.BlenderBuildHash) || string.IsNullOrEmpty(worker.WorkerSourceSha256) ||
            string.IsNullOrEmpty(worker.BlenderVersion)) return null;
        var identity = JsonSerializer.SerializeToUtf8Bytes(new
        {
            worker.BlenderBuildHash, worker.WorkerSourceSha256, worker.BlenderVersion,
            RecipeStudy.CompositionSource, plan.Width, plan.Height, plan.Seed, plan.Samples, parameters
        });
        return Convert.ToHexStringLower(SHA256.HashData(identity));
    }

    internal byte[]? Get(string key)
    {
        lock (_frames) return _frames.GetValueOrDefault(key);
    }

    internal async Task RememberAsync(string key, string path, CancellationToken ct)
    {
        const int limit = 2 * 1024 * 1024;
        await using var file = File.OpenRead(path);
        if (file.Length is < 1 or > limit) return;
        var bytes = new byte[(int)file.Length];
        await file.ReadExactlyAsync(bytes, ct);
        lock (_frames)
        {
            if (!_frames.TryAdd(key, bytes)) return;
            _order.Enqueue(key);
            if (_order.Count > 16) _frames.Remove(_order.Dequeue());
        }
    }
}
