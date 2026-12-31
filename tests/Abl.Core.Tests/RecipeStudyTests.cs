using Abl.Core.Trajectories;
using Xunit;

namespace Abl.Core.Tests;

public class RecipeStudyTests
{
    [Fact]
    public void RevisionsBeforeLibrarySupportRemainSelectable()
    {
        Assert.Equal("34672ea2a754797689c262c120438f486feafa11a9d11e99094f10b9ef892e67",
            RecipeStudy.Plan(RecipeStudy.Parse(RecipeStudy.Example)).Revision);
        Assert.Equal("1f19f58dabc356093bf423a1091cdc3dab1c40e61be195fa6b3f8b672c87ef42",
            RecipeStudy.Plan(RecipeStudy.Parse(RecipeStudy.SceneExample)).Revision);
    }

    [Fact]
    public void ImpactFollowsEffectiveMaterialsAndUnusedLibraryChangesInvalidateSelection()
    {
        var study = RecipeStudy.Parse(RecipeStudy.LibraryExample);
        study.Library!.Materials!["idle"] = new([0, 0, 0]);
        var plan = RecipeStudy.Plan(study);
        Assert.Equal([1], plan.Impact!["materials.gold"]);
        Assert.Equal([0], plan.Impact["materials.jade"]);
        Assert.Empty(plan.Impact["materials.idle"]);
        Assert.Equal([0, 1], plan.Impact["geometry.gem"]);
        Assert.Equal(plan.Impact["geometry.gem"], plan.Impact["studios.catalog"]);
        Assert.All(plan.Index, r => Assert.Equal("broad", r.Settings.Lighting));
        var chosen = study with { Select = "marker.amber", Expected = plan.Revision };
        Assert.Equal(plan.Revision, RecipeStudy.Plan(chosen).Revision);
        study.Library.Materials["idle"].Color[0] = 1;
        Assert.Throws<AblException>(() => RecipeStudy.Plan(chosen));
        study.Library.Materials["idle"].Color[0] = 2;
        Assert.Throws<AblException>(() => RecipeStudy.Plan(study));
    }

    [Fact]
    public void DenseStudiesKeepImpactCompactAndRespectCombinedTableLimits()
    {
        var names = Enumerable.Range(0, 32).Select(i => $"p{i}").ToArray();
        var library = new AppearanceLibrary(1, names.ToDictionary(n => n, _ => new Finish([1, 0, 0])),
            names.ToDictionary(n => n, _ => new Geometry("box", [1, 1, 1])));
        var scene = new Composition([], [], names.ToDictionary(n => n, n => new Part(n, n, [0, 0, 0])));
        var study = new StudyRequest(new string('s', 48), "scene", "inventory",
            names.Take(12).Select(n => new StudyVariant(n.PadRight(48, '_'))).ToArray(), new(), Scene: scene, Library: library);
        var impact = RecipeStudy.Plan(study).Impact!;
        Assert.Equal(64, impact.Count);
        Assert.All(impact.Values, rows => Assert.Equal(Enumerable.Range(0, 12), rows));
        Assert.True(System.Text.Json.JsonSerializer.SerializeToUtf8Bytes(impact).Length < 4096);
        scene.Materials["local"] = library.Materials!["p0"];
        Assert.Contains("combined", Assert.Throws<AblException>(() => RecipeStudy.Plan(study)).Message);
        library.Materials.Remove("p0");
        scene.Objects["p0"] = scene.Objects["p0"] with { Material = "local" };
        Assert.Equal(63, RecipeStudy.Plan(study).Impact!.Count);
    }

    [Fact]
    public void LibraryErrorsPointToEditableInputs()
    {
        var study = RecipeStudy.Parse(RecipeStudy.LibraryExample);
        study.Library!.Studios!.Clear();
        Assert.Contains("library.studios", Assert.Throws<AblException>(() => RecipeStudy.Plan(study)).Message);
        Assert.Contains("variants[0]", Assert.Throws<AblException>(() => RecipeStudy.Parse(
            RecipeStudy.LibraryExample.Replace("\"studio\":", "\"view\":\"icon\",\"studio\":"))).Message);
        var wrong = RecipeStudy.Parse(RecipeStudy.LibraryExample.Replace("\"material\":\"gold\"", "\"material\":\"Gold\""));
        Assert.Contains("library.materials", Assert.Throws<AblException>(() => RecipeStudy.Plan(wrong)).Message);
    }

    [Theory]
    [InlineData("\"library\":{\"version\":1", "\"library\":{\"version\":2")]
    [InlineData("\"studio\":\"catalog\"", "\"studio\":\"Catalog\"")]
    [InlineData("\"studio\":\"catalog\"", "\"studio\":\"catalog\",\"lighting\":\"soft\"")]
    [InlineData("\"materials\":{}", "\"materials\":{\"gold\":{\"color\":[0,0,0]}}")]
    [InlineData("\"metallic\":0.65", "\"shader\":\"metal\"")]
    [InlineData("\"jade\":", "\"gold\":")]
    [InlineData("\"catalog\":{", "\"bad\":{\"view\":\"flat\",\"lighting\":\"soft\"},\"catalog\":{")]
    public void LibraryRejectsConflictsAndUnsupportedInput(string from, string to) =>
        Assert.Throws<AblException>(() => RecipeStudy.Plan(RecipeStudy.Parse(RecipeStudy.LibraryExample.Replace(from, to))));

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
