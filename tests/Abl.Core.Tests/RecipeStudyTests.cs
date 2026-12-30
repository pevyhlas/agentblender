using Abl.Core.Trajectories;
using Xunit;

namespace Abl.Core.Tests;

public class RecipeStudyTests
{
    [Fact]
    public void KeysAndRevisionBindTheActualRecipeAndSettings()
    {
        var study = RecipeStudy.Parse(RecipeStudy.Example);
        var plan = RecipeStudy.Plan(study);
        Assert.Equal("shield.cool", plan.Index[1].Target);
        Assert.Equal("slate", plan.Index[1].Settings.Material);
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
