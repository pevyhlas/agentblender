using System.Text.Json;
using System.Text.Json.Nodes;
using System.Text.Json.Serialization;

namespace Abl.Core.Trajectories;

public sealed record Geometry(string Shape, double[] Size);
public sealed record Finish(double[] Color, double Metallic = 0, double Roughness = .5);
public sealed record Part(string Geometry, string Material, double[] At, string? RelativeTo = null,
    string? Group = null, double[]? Rotation = null);
public sealed record PartEdit(string Target, string? Material = null, double[]? At = null, double[]? Rotation = null);
public sealed record Composition(Dictionary<string, Geometry> Geometry, Dictionary<string, Finish> Materials,
    Dictionary<string, Part> Objects, Dictionary<string, double[]>? Groups = null,
    [property: JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] Dictionary<string, SceneInstance>? Instances = null);

public static partial class RecipeStudy
{
    public const string SceneExample = """
        {"version":1,"study":"beacon","recipe":"scene","style":"inventory","scene":{
        "geometry":{"base":{"shape":"cylinder","size":[1.6,1.6,0.3]},"lens":{"shape":"sphere","size":[0.9,0.9,0.9]}},
        "materials":{"gold":{"color":[0.8,0.4,0.08],"metallic":0.65},"jade":{"color":[0.02,0.5,0.3]}},
        "groups":{"stand":[0,0,0]},"objects":{"foot":{"geometry":"base","material":"gold","at":[0,0,0],"group":"stand"},
        "lamp":{"geometry":"lens","material":"jade","at":[0,0,0.5],"relativeTo":"foot"}}},
        "variants":[{"key":"green","view":"study"},{"key":"amber","view":"study","edits":[{"target":"lamp","material":"gold"}]}],
        "render":{"engine":"cycles_cpu","samples":4,"res":128}}
        """;

    internal static readonly string CompositionSource = Fragments("presets", "composition");

    private static void Vector(double[]? value, string at, double min = -10, double max = 10)
    {
        if (value is not { Length: 3 } || value.Any(n => !double.IsFinite(n) || n < min || n > max))
            throw Invalid($"{at}: expected three finite numbers in [{min}, {max}]");
    }

    private static void Names<T>(Dictionary<string, T> table, string name, string owner = "scene")
    {
        if (table.Count is < 1 or > 32 || table.Any(p => !Key().IsMatch(p.Key) || p.Value is null))
            throw Invalid($"{owner}.{name}: expected 1..32 named entries");
    }

    private static void ValidateTables(Composition scene)
    {
        Names(scene.Geometry, "geometry");
        Names(scene.Materials, "materials");
        if (scene.Groups != null)
        {
            Names(scene.Groups, "groups");
            foreach (var (name, offset) in scene.Groups) Vector(offset, name);
        }
        foreach (var (name, geometry) in scene.Geometry)
        {
            if (geometry.Shape is not ("box" or "sphere" or "cylinder" or "cone"))
                throw Invalid($"{name}: expected box, sphere, cylinder or cone");
            Vector(geometry.Size, name, .001);
        }
        foreach (var (name, paint) in scene.Materials)
        {
            Vector(paint.Color, name, 0, 1);
            if (!double.IsFinite(paint.Metallic) || !double.IsFinite(paint.Roughness) ||
                paint.Metallic is < 0 or > 1 || paint.Roughness is < 0 or > 1)
                throw Invalid($"{name}: metallic and roughness must be in [0,1]");
        }
    }

    private static JsonArray Resolve(Composition scene, PartEdit[] changes, string context = "scene")
    {
        var parts = new Dictionary<string, Part>(scene.Objects, StringComparer.Ordinal);
        var seen = new HashSet<string>();
        if (changes.Length > 32) throw Invalid($"{context}.edits: expected at most 32 object edits");
        for (int i = 0; i < changes.Length; i++)
        {
            var path = $"{context}.edits[{i}]";
            var edit = changes[i] ?? throw Invalid($"{path}: expected an edit object");
            if (!parts.TryGetValue(edit.Target, out var part))
                throw Invalid($"{path}.target: use an exact scene.objects key or instance.part");
            if (!seen.Add(edit.Target)) throw Invalid($"{path}.target: combine changes to this object in one edit");
            if (edit.Material == null && edit.At == null && edit.Rotation == null)
                throw Invalid($"{path}: supply material, at or rotation");
            if (edit.Material != null && !scene.Materials.ContainsKey(edit.Material))
                throw Invalid($"{path}.material: use an exact scene.materials or library.materials key");
            if (edit.At != null) Vector(edit.At, $"{path}.at");
            if (edit.Rotation != null) Vector(edit.Rotation, $"{path}.rotation", -360, 360);
            parts[edit.Target] = part with { Material = edit.Material ?? part.Material,
                At = edit.At ?? part.At, Rotation = edit.Rotation ?? part.Rotation };
        }

        var positions = new Dictionary<string, double[]>();
        var visiting = new HashSet<string>();
        double[] Position(string key)
        {
            if (positions.TryGetValue(key, out var cached)) return cached;
            if (!visiting.Add(key) || !parts.TryGetValue(key, out var part))
                throw Invalid($"unknown or cyclic relativeTo: {key}");
            Vector(part.At, key);
            double[] origin = [0, 0, 0];
            if (part.Group != null)
            {
                if (part.RelativeTo != null || scene.Groups == null || !scene.Groups.TryGetValue(part.Group, out origin!))
                    throw Invalid($"{key}: use one known group or relativeTo");
            }
            else if (part.RelativeTo != null) origin = Position(part.RelativeTo);
            else if (key.IndexOf('.') is var dot && dot > 0) origin = scene.Instances![key[..dot]].At;
            var result = origin.Zip(part.At, (a, b) => a + b).ToArray();
            Vector(result, $"{context}: resolved position of {key}");
            visiting.Remove(key);
            return positions[key] = result;
        }
        var resolved = new JsonArray();
        foreach (var (key, part) in parts.OrderBy(p => p.Key, StringComparer.Ordinal))
        {
            if (!scene.Geometry.TryGetValue(part.Geometry, out var geometry) ||
                !scene.Materials.TryGetValue(part.Material, out var finish))
                throw Invalid($"{key}: unknown geometry or material");
            var rotation = part.Rotation ?? [0, 0, 0];
            Vector(rotation, key, -360, 360);
            resolved.Add(JsonSerializer.SerializeToNode(new { key, geometry, finish, at = Position(key), rotation }, Strict));
        }
        return resolved;
    }
}
