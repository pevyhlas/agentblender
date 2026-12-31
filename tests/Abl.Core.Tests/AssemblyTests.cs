using Abl.Core.Trajectories;
using Xunit;

namespace Abl.Core.Tests;

public class AssemblyTests
{
    [Fact]
    public void OriginalLibraryRevisionIsStable() =>
        Assert.Equal("0f2a6e223bb332a6321726462d8b4d82140952086d1c41e823dbfe31c7f0241e",
            RecipeStudy.Plan(RecipeStudy.Parse(RecipeStudy.LibraryExample)).Revision);

    [Fact]
    public void ImpactCombinesCopiesAfterLocalEdits()
    {
        var request = RecipeStudy.Parse(RecipeStudy.AssemblyExample);
        const string prefix = "assemblies.beacon.objects.lamp.";
        var plan = RecipeStudy.Plan(request);
        Assert.Equal([1], plan.Impact![prefix + "at"]);
        Assert.Equal([0], plan.Impact[prefix + "material"]);
        Assert.Equal([0, 1], plan.Impact[prefix + "rotation"]);
        Assert.Equal([0], plan.Impact["materials.glass"]);
        request.Scene!.Instances!["bottom"] = new("beacon", [1, 0, 0]);
        var both = RecipeStudy.Plan(request);
        Assert.Equal([0, 1], both.Impact![prefix + "at"]);
        Assert.Equal([0, 1], both.Impact["materials.glass"]);
        request.Variants[0] = new("low", Edits: [new("top.lamp", At: [0, 0, .45]), new("bottom.lamp", At: [0, 0, .45])]);
        var beforeUnused = RecipeStudy.Plan(request);
        Assert.Equal([1], beforeUnused.Impact![prefix + "at"]);
        request.Library!.Assemblies!["unused"] = request.Library.Assemblies["beacon"];
        var unused = RecipeStudy.Plan(request);
        Assert.Empty(unused.Impact!["assemblies.unused"]);
        Assert.Throws<AblException>(() => RecipeStudy.Plan(request with { Expected = beforeUnused.Revision, Select = "signal.low" }));
        request.Library.Assemblies["unused"] = new(new() { ["x"] = new("missing", "glass", [0, 0, 0]) });
        Assert.Throws<AblException>(() => RecipeStudy.Plan(request));
    }

    [Fact]
    public void ExpansionIsBoundedAcrossCopiesAndQualifiedNames()
    {
        var request = RecipeStudy.Parse(RecipeStudy.AssemblyExample);
        var copies = request.Scene!.Instances!;
        for (int i = 1; i < 16; i++) copies["p" + i] = new("beacon", [0, 0, i / 10.0]);
        RecipeStudy.Plan(request);
        copies[new string('x', 43)] = copies["p1"];
        Assert.Contains("32", Assert.Throws<AblException>(() => RecipeStudy.Plan(request)).Message);
        copies.Remove("p1");
        RecipeStudy.Plan(request);
        copies.Remove("p2");
        copies[new string('y', 44)] = copies["top"];
        Assert.Contains("48", Assert.Throws<AblException>(() => RecipeStudy.Plan(request)).Message);
    }

    [Theory]
    [InlineData("[1,1,0.2]", "[1,1,1e400]")]
    [InlineData("[0.02,0.6,0.5]", "[1e400,0.6,0.5]")]
    [InlineData("\"relativeTo\":\"foot\"", "\"relativeTo\":\"lamp\"")]
    [InlineData("\"relativeTo\":\"foot\"", "\"relativeTo\":\"top.foot\"")]
    [InlineData("\"relativeTo\":\"foot\"", "\"group\":\"outside\"")]
    [InlineData("\"assembly\":\"beacon\"", "\"assembly\":\"Beacon\"")]
    [InlineData("\"top.lamp\"", "\"top.Lamp\"")]
    [InlineData("\"top.lamp\"", "\"lamp\"")]
    [InlineData("[0,0,0.1]", "[0,0,10]")]
    [InlineData("[0,0,0.3]", "[0,0,10]")]
    [InlineData("\"instances\":", "\"groups\":{\"top\":[0,0,0]},\"instances\":")]
    [InlineData("\"objects\":{}", "\"objects\":{\"top\":{\"geometry\":\"base\",\"material\":\"glass\",\"at\":[0,0,0]}}")]
    [InlineData("\"beacon\":{\"objects\":", "\"beacon\":{\"instances\":{},\"objects\":")]
    public void InvalidBeforeAllocation(string from, string to) =>
        Assert.Throws<AblException>(() => RecipeStudy.Plan(RecipeStudy.Parse(RecipeStudy.AssemblyExample.Replace(from, to))));
}
