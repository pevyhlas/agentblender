using System.Text.Json.Serialization;

namespace Abl.Core.Trajectories;

public sealed record CameraPose(double[] At, double Scale);
public sealed record CameraKey(int Frame, string Pose);
public sealed record CameraWindow(int Start, int Count);
public sealed record CameraShot(Dictionary<string, CameraPose> Poses, string From, string To,
    int Count, int Fps, string Curve = "linear",
    [property: JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] CameraKey[]? Via = null,
    [property: JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] CameraWindow? Window = null,
    [property: JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] Dictionary<string, PartKey[]>? Tracks = null,
    [property: JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] LightKey[]? Lights = null);
public sealed record CameraSample(int Frame, int Fps, CameraPose Pose,
    [property: JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] Dictionary<string, PartState>? Parts = null);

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
        if (shot.Count is < 2 or > 96 || shot.Fps is < 1 or > 60 || 48000 % shot.Fps != 0 ||
            shot.Curve is not ("linear" or "smoothstep" or "easeIn" or "easeOut"))
            throw Invalid("shot: use 2..96 frames, linear, smoothstep, easeIn or easeOut, and an integral fps 1..60 dividing 48000");
        var window = shot.Window ?? new CameraWindow(0, shot.Count);
        if (window.Count is < 1 or > 12 || window.Start < 0 || window.Start > shot.Count - window.Count)
            throw Invalid("shot.window: supply a zero-based start and count of 1..12 within the shot; required beyond 12 frames");
        if (shot.Via?.Length > 16) throw Invalid("shot.via: at most 16 interior keys");
        var keys = new List<(int Frame, CameraPose Pose)> { (0, from) };
        foreach (var key in shot.Via ?? [])
        {
            if (key == null || key.Frame <= keys[^1].Frame || key.Frame >= shot.Count - 1 ||
                !shot.Poses.TryGetValue(key.Pose, out var pose))
                throw Invalid("shot.via: use increasing interior frame numbers and exact pose names");
            keys.Add((key.Frame, pose));
        }
        keys.Add((shot.Count - 1, to));
        CameraPose At(int frame)
        {
            var next = keys.FindIndex(key => key.Frame >= frame);
            var (stop, b) = keys[next];
            if (frame == stop) return b;
            var (start, a) = keys[next - 1];
            var t = Ease(shot.Curve, (double)(frame - start) / (stop - start));
            double Mix(double a, double b) => a + (b - a) * t;
            return new(a.At.Zip(b.At, Mix).ToArray(), Mix(a.Scale, b.Scale));
        }
        samples = Enumerable.Range(window.Start, window.Count).Select(i => new CameraSample(i, shot.Fps, At(i))).ToArray();
        return request with
        {
            Variants = samples.Select(s => template with
            {
                Key = FormattableString.Invariant($"{template.Key}_f{s.Frame:D2}")
            }).ToArray()
        };
    }
}
