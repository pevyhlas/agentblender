using Abl.Core.Trajectories;
using Xunit;

namespace Abl.Core.Tests;

public class RecipeStudyTests
{
    [Theory]
    [InlineData("\"foot\":{", "\"lamp\":{")]
    [InlineData("\"relativeTo\":\"foot\"", "\"relativeTo\":\"lamp\"")]
    [InlineData("\"target\":\"lamp\"", "\"target\":\"LIGHT\"")]
    [InlineData("\"sphere\"", "\"unknown\"")]
    [InlineData("0.65", "1.1")]
    [InlineData("[0,0,0.5]", "[0,0,11]")]
    [InlineData("\"group\":\"stand\"", "\"group\":\"missing\"")]
    [InlineData("\"geometry\":\"lens\"", "\"geometry\":\"missing\"")]
    public void InvalidCompositionsRefusedBeforeAllocation(string from, string to) =>
        Assert.Throws<AblException>(() => RecipeStudy.Plan(RecipeStudy.Parse(RecipeStudy.SceneExample.Replace(from, to))));

    [Fact]
    public void SceneDiagnosticsLocateTheEditAndExcludeReliefProfile()
    {
        var error = Assert.Throws<AblException>(() => RecipeStudy.Plan(RecipeStudy.Parse(
            RecipeStudy.SceneExample.Replace("\"target\":\"lamp\"", "\"target\":\"LIGHT\""))));
        Assert.Contains("variants[1].edits[0].target", error.Message);
        Assert.Contains("scene.objects", error.Message);
        var request = RecipeStudy.Parse(RecipeStudy.SceneExample);
        Assert.All(RecipeStudy.Plan(request).Index, row => Assert.Null(row.Settings.Profile));
        request.Variants[0] = request.Variants[0] with { Profile = "rounded" };
        Assert.Throws<AblException>(() => RecipeStudy.Plan(request));
    }

    [Fact]
    public void WholeSceneBindsSelectionButCachePolicyDoesNot()
    {
        var study = RecipeStudy.Parse(RecipeStudy.SceneExample);
        var revision = RecipeStudy.Plan(study).Revision;
        var chosen = study with { Select = "beacon.amber", Expected = revision, Reuse = true };
        Assert.Equal(revision, RecipeStudy.Plan(chosen).Revision);
        study.Scene!.Groups!["stand"][0] = .25;
        Assert.Throws<AblException>(() => RecipeStudy.Plan(chosen));
    }

    [Fact]
    public void KeysAndRevisionBindTheActualRecipeAndSettings()
    {
        var study = RecipeStudy.Parse(RecipeStudy.Example);
        var plan = RecipeStudy.Plan(study);
        Assert.Equal("shield.cool", plan.Index[1].Target);
        Assert.Equal("slate", plan.Index[1].Settings.Material);
        var row = study.Variants[0] with { Edits = [] };
        Assert.Contains("variants[0].edits", Assert.Throws<AblException>(() =>
            RecipeStudy.Plan(study with { Variants = [row] })).Message);
        Assert.Equal("brass", RecipeStudy.Plan(study with { Variants = [row with { Edits = null }] }).Index[0].Settings.Material);
        Assert.Equal(64, plan.RecipeVersion.Length);
        var selected = study with { Select = "shield.cool", Expected = plan.Revision };
        Assert.Equal(plan.Revision, RecipeStudy.Plan(selected).Revision);
        Assert.Throws<AblException>(() => RecipeStudy.Plan(selected with { Select = "shield.Cool" }));
        Assert.Throws<AblException>(() => RecipeStudy.Plan(selected with { Variants = [.. study.Variants.Reverse()] }));
        Assert.Throws<AblException>(() => RecipeStudy.Plan(selected with { Render = new(Seed: 8) }));
        Assert.Throws<AblException>(() => RecipeStudy.Plan(study with { Variants = [new("a", "brass"), new("a", "slate")] }));
        Assert.Contains("lighting", RecipeStudy.Plan(study with { Variants = [new("a", "slate", Lighting: "broad")] }).Index[0].Deviations);
    }

    [Theory]
    [InlineData("material", "materal")]
    [InlineData("brass", "bRass")]
    [InlineData("256", "9000")]
    [InlineData("\"warm\"", "\"warm\",\"key\":\"twice\"")]
    [InlineData("\"key\":\"warm\"", "\"key\":null")]
    [InlineData("\"warm\"", "\"bad.path\"")]
    public void InvalidBeforeAllocation(string from, string to) =>
        Assert.Throws<AblException>(() => RecipeStudy.Plan(RecipeStudy.Parse(RecipeStudy.Example.Replace(from, to))));
}
