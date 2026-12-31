namespace Abl.Core.Trajectories;

public sealed record CameraPose(double[] At, double Scale);
public sealed record CameraShot(Dictionary<string, CameraPose> Poses, string From, string To,
    int Count, int Fps, string Curve = "linear");
public sealed record CameraSample(int Frame, int Fps, CameraPose Pose);

public static partial class RecipeStudy
{
    public const string ShotExample = """
        {"version":1,"study":"watch","recipe":"scene","style":"inventory","review":true,"reuse":true,
        "scene":{"geometry":{"block":{"shape":"box","size":[1.25,0.6,1.4]}},
        "materials":{"teal":{"color":[0.05,0.45,0.38],"metallic":0.25}},
        "objects":{"tower":{"geometry":"block","material":"teal","at":[0,0,0.2]}}},
        "variants":[{"key":"reveal","lighting":"broad"}],
        "shot":{"poses":{"left":{"at":[-3,-4,3],"scale":3.4},"right":{"at":[2,-4,2],"scale":2.5}},
        "from":"left","to":"right","count":5,"fps":30,"curve":"smoothstep"},
        "render":{"engine":"cycles_cpu","samples":4,"res":128}}
        """;

    internal static readonly string CameraSource = Fragments("presets", "composition", "shot_camera");

    private static StudyRequest ExpandShot(StudyRequest request, out CameraSample[]? samples)
    {
        samples = null;
        if (request.Shot is not { } shot) return request;
        if (request.Scene == null || request.Variants is not [{ Studio: null, View: "icon" } template] ||
            !Key().IsMatch(template.Key) || template.Key.Length > 44)
            throw Invalid("shot: use recipe scene and one variant with a key up to 44 characters, edits and lighting only");
        Names(shot.Poses, "poses", "shot");
        foreach (var (key, pose) in shot.Poses)
        {
            Vector(pose.At, $"shot.poses.{key}.at");
            if (pose.At[1] > -.25 || !double.IsFinite(pose.Scale) || pose.Scale is < .1 or > 20)
                throw Invalid($"shot.poses.{key}: y must be <= -0.25, scale 0.1..20");
        }
        if (!shot.Poses.TryGetValue(shot.From, out var from) || !shot.Poses.TryGetValue(shot.To, out var to))
            throw Invalid("shot.from and shot.to must refer to named poses with exact case");
        if (shot.Count is < 2 or > 12 || shot.Fps is < 1 or > 60 || 48000 % shot.Fps != 0 ||
            shot.Curve is not ("linear" or "smoothstep"))
            throw Invalid("shot: use 2..12 frames, linear or smoothstep, and an integral fps 1..60 dividing 48000");
        CameraPose At(int frame)
        {
            if (frame == 0) return from;
            if (frame == shot.Count - 1) return to;
            var t = (double)frame / (shot.Count - 1);
            if (shot.Curve == "smoothstep") t = t * t * (3 - 2 * t);
            double Mix(double a, double b) => a + (b - a) * t;
            return new(from.At.Zip(to.At, Mix).ToArray(), Mix(from.Scale, to.Scale));
        }
        samples = Enumerable.Range(0, shot.Count).Select(i => new CameraSample(i, shot.Fps, At(i))).ToArray();
        return request with
        {
            Variants = samples.Select(s => template with
            {
                Key = FormattableString.Invariant($"{template.Key}_f{s.Frame:D2}")
            }).ToArray()
        };
    }
}
