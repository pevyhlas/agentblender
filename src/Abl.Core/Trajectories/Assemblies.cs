namespace Abl.Core.Trajectories;

public sealed record PartAssembly(Dictionary<string, Part> Objects);
public sealed record SceneInstance(string Assembly, double[] At);

public static partial class RecipeStudy
{
    public const string AssemblyExample = """
        {"version":1,"study":"signal","recipe":"scene","style":"inventory","reuse":true,
        "library":{"version":1,"geometry":{"base":{"shape":"box","size":[1,1,0.2]},"bulb":{"shape":"sphere","size":[0.7,0.7,0.7]}},
        "materials":{"brass":{"color":[0.8,0.4,0.08]},"glass":{"color":[0.02,0.6,0.5]}},
        "assemblies":{"beacon":{"objects":{"foot":{"geometry":"base","material":"brass","at":[0,0,0]},
        "lamp":{"geometry":"bulb","material":"glass","at":[0,0,0.45],"relativeTo":"foot"}}}}},
        "scene":{"geometry":{},"materials":{},"objects":{},"instances":{"top":{"assembly":"beacon","at":[0,0,0.1]}}},
        "variants":[{"key":"low","edits":[{"target":"top.lamp","at":[0,0,0.3]}]},{"key":"amber","edits":[{"target":"top.lamp","material":"brass"}]}],
        "render":{"engine":"cycles_cpu","res":128,"samples":4}}
        """;

    private static Composition Expand(Composition scene, Dictionary<string, PartAssembly>? definitions)
    {
        if (scene.Instances == null || scene.Objects.Count != 0) Names(scene.Objects, "objects");
        if (definitions != null)
        {
            Names(definitions, "assemblies", "library");
            int total = 0;
            foreach (var (name, assembly) in definitions)
            {
                var path = $"library.assemblies.{name}";
                Names(assembly.Objects, "objects", path);
                if ((total += assembly.Objects.Count) > 32) throw Invalid("library.assemblies: at most 32 parts overall");
                foreach (var (key, part) in assembly.Objects)
                    if (part.Group != null || part.RelativeTo != null && !assembly.Objects.ContainsKey(part.RelativeTo))
                        throw Invalid($"{path}.objects.{key}: use local relativeTo only");
                Resolve(scene with { Objects = assembly.Objects, Instances = null }, [], path);
            }
        }
        if (scene.Instances == null) return scene;
        Names(scene.Instances, "instances");
        foreach (var (key, part) in scene.Objects)
            if (part.RelativeTo != null && !scene.Objects.ContainsKey(part.RelativeTo))
                throw Invalid($"scene.objects.{key}: use a scene object for relativeTo");
        var objects = new Dictionary<string, Part>(scene.Objects, StringComparer.Ordinal);
        foreach (var (name, instance) in scene.Instances)
        {
            var path = $"scene.instances.{name}";
            if (scene.Objects.ContainsKey(name) || scene.Groups?.ContainsKey(name) == true)
                throw Invalid($"{path}: conflicts with an object or group");
            Vector(instance.At, path + ".at");
            if (definitions?.GetValueOrDefault(instance.Assembly) is not { } assembly)
                throw Invalid($"{path}: unknown library assembly");
            if (objects.Count + assembly.Objects.Count > 32) throw Invalid($"{path}: expansion exceeds 32 objects");
            foreach (var (key, part) in assembly.Objects)
            {
                var target = name + "." + key;
                if (target.Length > 48) throw Invalid($"{path}: use at most 48 characters including the dot in instance.part");
                objects.Add(target, part with { RelativeTo = part.RelativeTo == null ? null : name + "." + part.RelativeTo });
            }
        }
        return scene with { Objects = objects };
    }
}
