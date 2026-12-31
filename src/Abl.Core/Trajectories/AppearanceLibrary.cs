namespace Abl.Core.Trajectories;

public sealed record Studio(string View, string Lighting);
public sealed record AppearanceLibrary(int Version, Dictionary<string, Finish>? Materials = null,
    Dictionary<string, Geometry>? Geometry = null, Dictionary<string, Studio>? Studios = null);

public static partial class RecipeStudy
{
    public const string LibraryExample = """
        {"version":1,"study":"marker","recipe":"scene","style":"inventory","reuse":true,
        "library":{"version":1,"geometry":{"gem":{"shape":"sphere","size":[1,1,1]}},
        "materials":{"gold":{"color":[0.8,0.4,0.08],"metallic":0.65},"jade":{"color":[0.02,0.5,0.3]}},
        "studios":{"catalog":{"view":"study","lighting":"broad"}}},
        "scene":{"geometry":{},"materials":{},"objects":{"lamp":{"geometry":"gem","material":"jade","at":[0,0,0]}}},
        "variants":[{"key":"green","studio":"catalog"},{"key":"amber","studio":"catalog","edits":[{"target":"lamp","material":"gold"}]}],
        "render":{"engine":"cycles_cpu","samples":4,"res":128}}
        """;

    private static Composition? Merge(Composition? scene, AppearanceLibrary? library)
    {
        if (library == null) return scene;
        if (scene == null || library.Version != 1 ||
            library.Materials == null && library.Geometry == null && library.Studios == null)
            throw Invalid("library: use version 1 with scene and materials, geometry or studios");
        if (library.Studios != null)
        {
            Names(library.Studios, "studios", "library");
            foreach (var (name, studio) in library.Studios)
                if (studio.View is not ("study" or "icon" or "raised") || studio.Lighting is not ("soft" or "raking" or "broad"))
                    throw Invalid($"library.studios.{name}: use study/icon/raised and soft/raking/broad");
        }
        static Dictionary<string, T> Join<T>(Dictionary<string, T> local, Dictionary<string, T>? shared, string category)
        {
            if (shared == null) return local;
            Names(shared, category, "library");
            if (local.Count + shared.Count > 32)
                throw Invalid($"scene.{category} and library.{category}: at most 32 entries combined");
            var result = new Dictionary<string, T>(local, StringComparer.Ordinal);
            foreach (var (name, entry) in shared)
                if (!result.TryAdd(name, entry)) throw Invalid($"library.{category}.{name} conflicts with scene.{category}");
            return result;
        }
        return scene with
        {
            Geometry = Join(scene.Geometry, library.Geometry, "geometry"),
            Materials = Join(scene.Materials, library.Materials, "materials")
        };
    }

    private static Dictionary<string, int[]> Dependencies(AppearanceLibrary library, Composition scene, StudyRow[] rows)
    {
        var map = new Dictionary<string, int[]>();
        var indices = Enumerable.Range(0, rows.Length).ToArray();
        foreach (var key in (library.Geometry ?? []).Keys.Order(StringComparer.Ordinal))
            map["geometry." + key] = scene.Objects.Values.Any(p => p.Geometry == key) ? indices : [];
        foreach (var key in (library.Materials ?? []).Keys.Order(StringComparer.Ordinal))
            map["materials." + key] = indices.Where(i => scene.Objects.Any(p =>
                (rows[i].Settings.Edits?.FirstOrDefault(e => e.Target == p.Key)?.Material ?? p.Value.Material) == key)).ToArray();
        foreach (var key in (library.Studios ?? []).Keys.Order(StringComparer.Ordinal))
            map["studios." + key] = indices.Where(i => rows[i].Settings.Studio == key).ToArray();
        return map;
    }
}
