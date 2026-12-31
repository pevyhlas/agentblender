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
