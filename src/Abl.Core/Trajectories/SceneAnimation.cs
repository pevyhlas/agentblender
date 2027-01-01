using System.Text.Json.Nodes;

namespace Abl.Core.Trajectories;

public sealed record LightKey(int Frame, string Lighting);
public sealed record PartKey(int Frame, double[]? At = null, double[]? Rotation = null,
    double[]? Scale = null, string? Material = null, bool Visible = true);
public sealed record PartState(double[] Scale, bool Visible);

public static partial class RecipeStudy
{
    private static double Ease(string curve, double t) => curve switch
    {
        "smoothstep" => t * t * (3 - 2 * t),
        "easeIn" => t * t,
        "easeOut" => t * (2 - t),
        _ => t
    };

    // Sample complete local poses before resolving relative placements. A hidden parent
    // remains in the transform graph; only its own geometry is omitted from the recipe.
    private static void Animate(Composition scene, CameraShot shot, StudyVariant template,
        StudyVariant[] rows, CameraSample[] samples)
    {
        if (shot.Tracks == null && shot.Lights == null) return;
        if (template.Lighting is not ("soft" or "broad" or "raking"))
            throw Invalid("variants[0].lighting: soft, broad or raking");
        Resolve(scene, template.Edits ?? []);
        if (shot.Lights?.Length is 0 or > 18) throw Invalid("shot.lights: use 1..18 keys");
        int last = -1;
        foreach (var light in shot.Lights ?? [])
        {
            if (light == null || light.Frame <= last || light.Frame >= shot.Count ||
                light.Lighting is not ("soft" or "broad" or "raking"))
                throw Invalid("shot.lights: increasing frames with soft, broad or raking");
            last = light.Frame;
        }
        var tracks = shot.Tracks ?? [];
        if (shot.Tracks != null && tracks.Count is < 1 or > 32) throw Invalid("shot.tracks: use 1..32 object keys");
        foreach (var (name, keys) in tracks)
        {
            if (!scene.Objects.ContainsKey(name) || keys is not { Length: >= 1 and <= 18 } ||
                keys[0]?.Frame != 0 || template.Edits?.Any(e => e.Target == name) == true)
                throw Invalid("shot.tracks: use an exact unedited part key with 1..18 keys starting at zero");
            last = -1;
            foreach (var key in keys)
            {
                if (key == null || key.Frame <= last || key.Frame >= shot.Count ||
                    key.Material != null && !scene.Materials.ContainsKey(key.Material))
                    throw Invalid($"shot.tracks.{name}: increasing frames and known materials required");
                last = key.Frame;
                if (key.At != null) Vector(key.At, name);
                if (key.Rotation != null) Vector(key.Rotation, name, -360, 360);
                if (key.Scale != null) Vector(key.Scale, name, .001, 10);
            }
        }

        // Validate even frames outside this window. A child can exceed world bounds
        // between two of its own keys when its parent has different key times.
        for (int frame = 0; frame < shot.Count; frame++)
        {
            var edits = new List<PartEdit>(template.Edits ?? []);
            var states = new Dictionary<string, PartState>(StringComparer.Ordinal);
            foreach (var (name, keys) in tracks)
            {
                var part = scene.Objects[name];
                int left = Array.FindLastIndex(keys, k => k.Frame <= frame);
                var a = keys[left];
                var b = keys[Math.Min(left + 1, keys.Length - 1)];
                double t = a == b ? 0 : Ease(shot.Curve, (double)(frame - a.Frame) / (b.Frame - a.Frame));
                double[] Mix(double[]? x, double[]? y, double[] fallback) =>
                    (x ?? fallback).Zip(y ?? fallback, (p, q) => p + (q - p) * t).ToArray();
                var scale = Mix(a.Scale, b.Scale, [1, 1, 1]);
                var size = scene.Geometry[part.Geometry].Size.Zip(scale, (p, q) => p * q).ToArray();
                Vector(size, $"shot.tracks.{name} effective size", .001, 10);
                states[name] = new(scale, a.Visible);
                if (a.Material != null || a.At != null || b.At != null || a.Rotation != null || b.Rotation != null)
                    edits.Add(new(name, a.Material, a.At == null && b.At == null ? null : Mix(a.At, b.At, part.At),
                        a.Rotation == null && b.Rotation == null ? null : Mix(a.Rotation, b.Rotation, part.Rotation ?? [0, 0, 0])));
            }
            int i = frame - samples[0].Frame;
            if (i < 0 || i >= rows.Length)
            {
                Resolve(scene, [.. edits]);
                continue;
            }
            string lighting = shot.Lights?.LastOrDefault(k => k.Frame <= frame)?.Lighting ?? template.Lighting;
            rows[i] = rows[i] with { Lighting = lighting, Edits = [.. edits] };
            samples[i] = samples[i] with { Parts = states };
        }
    }

    internal static JsonArray AnimatedParts(Composition scene, StudyRow row)
    {
        var parts = Resolve(scene, row.Settings.Edits ?? []);
        if (row.Camera?.Parts is not { } states) return parts;
        for (int i = parts.Count - 1; i >= 0; i--)
        {
            var part = parts[i]!;
            if (!states.TryGetValue(part["key"]!.GetValue<string>(), out var state)) continue;
            if (!state.Visible) { parts.RemoveAt(i); continue; }
            var size = part["geometry"]!["size"]!;
            for (int j = 0; j < 3; j++) size[j] = size[j]!.GetValue<double>() * state.Scale[j];
        }
        return parts;
    }
}
