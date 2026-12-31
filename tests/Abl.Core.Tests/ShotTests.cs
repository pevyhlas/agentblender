using Abl.Core.Trajectories;
using Xunit;

namespace Abl.Core.Tests;

public sealed class ShotTests
{
    private readonly StudyRequest _request = RecipeStudy.Parse(RecipeStudy.SceneExample) with
    {
        Variants = [new("arc", Lighting: "broad")],
        Shot = new(new() { ["A"] = new([-2, -4, 6], 4), ["a"] = new([2, -4, 6], 3) }, "A", "a", 2, 30)
    };

    [Fact]
    public void KeysPreservePosesAndRestartTheCurve()
    {
        var shot = _request.Shot! with { Count = 7, To = "A", Via = [new(4, "a")] };
        double[] Sample(string curve) => RecipeStudy.Plan(_request with { Shot = shot with { Curve = curve } })
            .Index.Select(row => row.Camera!.Pose.At[0]).ToArray();
        Assert.Equal([-2, -1, 0, 1, 2, 0, -2], Sample("linear"));
        Assert.Equal([-2, -1.75, -1, .25, 2, 1, -2], Sample("easeIn"));
        Assert.Equal([-2, -.25, 1, 1.75, 2, -1, -2], Sample("easeOut"));
        Assert.Equal([-2, -1.375, 0, 1.375, 2, 0, -2], Sample("smoothstep"));
        void Reject(params CameraKey[] keys) => Assert.Throws<AblException>(() =>
            RecipeStudy.Plan(_request with { Shot = shot with { Via = keys } }));
        Reject(new CameraKey(0, "A"));
        Reject(new CameraKey(6, "a"));
        Reject(new CameraKey(2, "AA"));
        Reject(new(4, "a"), new(3, "A"));
        Reject(new(3, "a"), new(3, "A"));
        Reject([null!]);
    }

    [Fact]
    public void OverlapKeepsAbsoluteSamplesAndLocalSheetCellsButChangesSelection()
    {
        var shot = _request.Shot! with { Count = 96, Via = [new(90, "a")], To = "A", Window = new(84, 12) };
        var whole = RecipeStudy.Plan(_request with { Shot = shot });
        var slice = _request with { Shot = shot with { Window = new(94, 2) } };
        var plan = RecipeStudy.Plan(slice);
        Assert.Equal("beacon.arc_f94", plan.Index[0].Target);
        Assert.Equal(0, plan.Index[0].Column);
        Assert.Equal(94, plan.Index[0].Camera!.Frame);
        Assert.Equal(whole.Index[10].Camera!.Pose.At, plan.Index[0].Camera!.Pose.At);
        Assert.Equal(-2, plan.Index[1].Camera!.Pose.At[0]);
        Assert.NotEqual(whole.Revision, plan.Revision);
        Assert.Throws<AblException>(() => RecipeStudy.Plan(slice with { Select = plan.Index[0].Target, Expected = whole.Revision }));
        Assert.Throws<AblException>(() => RecipeStudy.Plan(slice with { Select = whole.Index[0].Target, Expected = plan.Revision }));
        void Reject(CameraShot bad) => Assert.Throws<AblException>(() => RecipeStudy.Plan(_request with { Shot = bad }));
        Reject(shot with { Count = 97 });
        Reject(shot with { Via = [new(2, "unknown")] });
        Reject(shot with { Via = Enumerable.Range(1, 17).Select(i => new CameraKey(i, "A")).ToArray() });
        Reject(shot with { Window = new(-1, 2) });
        Reject(shot with { Window = new(0, 0) });
        Reject(shot with { Window = new(0, 13) });
        Reject(shot with { Window = new(int.MaxValue, 2) });
        Reject(shot with { Window = new(95, 2) });
        Assert.Single(RecipeStudy.Plan(slice with { Shot = shot with { Window = new(95, 1) } }).Index);
    }

    [Fact]
    public void TrackBindsUnseenKeysAndSceneButIgnoresWindowAndOperationalFlags()
    {
        var shot = _request.Shot! with { Count = 30, Window = new(0, 4), Via = [new(20, "a")] };
        var request = _request with { Review = true, Shot = shot };
        var plan = RecipeStudy.Plan(request);
        string Track(StudyRequest input) => RecipeStudy.Plan(input).Review!.Track!.Sha256;
        string id = plan.Review!.Track!.Sha256;
        Assert.Equal(64, id.Length);
        Assert.Equal(id, Track(request with { Shot = shot with { Window = new(5, 6) }, Reuse = true, DryRun = true }));
        Assert.Equal(id, Track(request with { Select = plan.Index[0].Target, Expected = plan.Revision }));
        Assert.NotEqual(id, Track(request with { Shot = shot with { Via = [new(20, "A")] } }));
        Assert.NotEqual(id, Track(request with { Shot = shot with { Fps = 24 } }));
        Assert.NotEqual(id, Track(request with { Variants = [new("arc", Lighting: "soft")] }));
        Assert.NotEqual(id, Track(request with { Render = request.Render with { Res = 64 } }));
        Assert.NotEqual(id, Track(request with { Study = "different" }));
        var scene = request.Scene!;
        Assert.NotEqual(id, Track(request with { Scene = scene with { Groups = new() { ["stand"] = [0, 0, 1] } } }));
    }

    [Fact]
    public void NamedEndpointsKeepLightAndInvalidateSelection()
    {
        var plan = RecipeStudy.Plan(_request);
        Assert.All(plan.Index, r => Assert.Equal("broad", r.Settings.Lighting));
        Assert.Equal("beacon.arc_f01", plan.Index[1].Target);
        Assert.Equal(-2, plan.Index[0].Camera!.Pose.At[0]);
        Assert.Equal(3, plan.Index[1].Camera!.Pose.Scale);
        var selection = _request with { Select = plan.Index[0].Target, Expected = plan.Revision };
        Assert.Equal(plan.Revision, RecipeStudy.Plan(selection with { Review = true }).Revision);
        Assert.Throws<AblException>(() => RecipeStudy.Plan(selection with { Shot = selection.Shot! with { Fps = 60 } }));
    }

    [Fact]
    public void PlansGiveExactTimesButNoPrematureImagePins()
    {
        var plan = RecipeStudy.Plan(_request with { Review = true });
        Assert.Equal(30, plan.Review!.Fps);
        Assert.Null(plan.Review.Sequence);
        Assert.Empty(plan.Review.Captures);
        Assert.Equal(["arc_f00", "arc_f01"], plan.Review.Subjects["beacon"].States);
        Assert.Equal(1, plan.Index[1].Camera!.Frame);
    }

    [Fact]
    public void SamplerUsesTheDeclaredCurveAndPreservesEndpointValues()
    {
        var demo = RecipeStudy.Parse(RecipeStudy.ShotExample);
        var plan = RecipeStudy.Plan(demo);
        Assert.Equal(5, plan.Index.Length);
        Assert.Equal(-3 + 5 * .15625, plan.Index[1].Camera!.Pose.At[0]);
        Assert.Equal(-.5, plan.Index[2].Camera!.Pose.At[0]);
        Assert.Equal(2.5, plan.Index[4].Camera!.Pose.Scale);
        var linear = RecipeStudy.Plan(demo with { Shot = demo.Shot! with { Curve = "linear" } });
        Assert.Equal(-1.75, linear.Index[1].Camera!.Pose.At[0]);
        Assert.NotEqual(plan.Revision, linear.Revision);
        Assert.Throws<AblException>(() => RecipeStudy.Plan(demo with
        {
            Shot = demo.Shot! with { Count = 12 }, Render = new(Res: 512, Samples: 64)
        }));
        Assert.Throws<AblException>(() => RecipeStudy.Parse(RecipeStudy.ShotExample.Replace("\"reveal\"", "\"reveal\",\"view\":\"icon\"")));
    }

    [Fact]
    public void CameraSheetAndParseGuidanceIdentifyTheShot()
    {
        var bound = new System.Text.Json.Nodes.JsonObject { ["view"] = "study", ["lighting"] = "broad" };
        Assert.Equal("v1 view:shot", TrajectoryService.VariantLabel(1, bound, 256, cameraShot: true));
        Assert.Equal("v1 view:study", TrajectoryService.VariantLabel(1, bound, 256));
        var error = Assert.Throws<AblException>(() =>
            RecipeStudy.Parse(RecipeStudy.ShotExample.Replace("\"fps\":30", "\"fps\":\"30\"")));
        Assert.Contains("$.shot.fps", error.Message);
        Assert.Contains("Omit view and studio", error.Message);
    }

    [Fact]
    public void RefuseAmbiguousOrUnboundedShots()
    {
        void Invalid(CameraShot shot) => Assert.Throws<AblException>(() => RecipeStudy.Plan(_request with { Shot = shot }));
        var shot = _request.Shot!;
        Invalid(shot with { To = "missing" });
        Invalid(shot with { Count = 13 });
        Invalid(shot with { Fps = 29 });
        Invalid(shot with { Curve = "unknown" });
        Invalid(shot with { Poses = new() { ["A"] = new([0, 0, 1], 1), ["a"] = new([1, -1, 0], 1) } });
        Assert.Throws<AblException>(() => RecipeStudy.Plan(_request with { Variants = [new("arc", Studio: "other")] }));
        Assert.Throws<AblException>(() => RecipeStudy.Plan(_request with { Variants = [new("arc"), new("arc2")] }));
    }
}
