namespace Abl.Core.Trajectories;

public sealed record CameraPose(double[] At, double Scale);
public sealed record CameraShot(Dictionary<string, CameraPose> Poses, string From, string To,
    int Count, int Fps, string Curve = "linear");
public sealed record CameraSample(int Frame, int Fps, CameraPose Pose);

public static partial class RecipeStudy
{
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
        if (shot.Count != 2 || shot.Fps is < 1 or > 60 || 48000 % shot.Fps != 0 || shot.Curve != "linear")
            throw Invalid("shot: use two endpoints, linear, and an integral fps 1..60 dividing 48000");
        samples = [new(0, shot.Fps, from), new(1, shot.Fps, to)];
        return request with
        {
            Variants = samples.Select(s => template with
            {
                Key = FormattableString.Invariant($"{template.Key}_f{s.Frame:D2}")
            }).ToArray()
        };
    }
}
