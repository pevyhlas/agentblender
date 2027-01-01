using Abl.Core.Trajectories;
using System.Text.Json.Nodes;
using Xunit;

namespace Abl.Core.Tests;

public sealed class AnimationTests
{
    private readonly StudyRequest _study = RecipeStudy.Parse(RecipeStudy.SceneExample) with
    {
        Variants = [new("move", Lighting: "broad")], Review = true,
        Shot = new(new() { ["start"] = new([0, -4, 3], 3) }, "start", "start", 20, 24,
            Window: new(4, 3), Lights: [new(2, "raking")],
            Tracks: new()
            {
                ["foot"] = [new(0, Visible: false), new(10, [2, 0, 0], [0, 0, 90], [2, 2, 1], "jade")]
            })
    };

    [Fact]
    public void HiddenParentStillPlacesItsChildAndPriorLightApplies()
    {
        var plan = RecipeStudy.Plan(_study);
        var row = plan.Index[1];
        var edit = Assert.Single(row.Settings.Edits!);
        Assert.Equal("raking", row.Settings.Lighting);
        Assert.Equal(45, edit.Rotation![2]);
        var parts = RecipeStudy.AnimatedParts(_study.Scene!, row);
        Assert.Single(parts);
        Assert.Equal(1, parts[0]!["at"]![0]!.GetValue<double>());
        var later = RecipeStudy.Plan(_study with { Shot = _study.Shot! with { Window = new(10, 1) } });
        Assert.Equal(plan.Review!.Track!.Sha256, later.Review!.Track!.Sha256);
        Assert.NotEqual(plan.Revision, later.Revision);
        var foot = RecipeStudy.AnimatedParts(_study.Scene!, later.Index[0])[0]!;
        Assert.Equal(3.2, foot["geometry"]!["size"]![0]!.GetValue<double>());
        Assert.Equal(.02, foot["finish"]!["color"]![0]!.GetValue<double>());
    }

    [Fact]
    public void CheckOffWindowKeysAndRejectStaleSequenceBeforeRendering()
    {
        var shot = _study.Shot!;
        void Reject(CameraShot bad) => Assert.Throws<AblException>(() => RecipeStudy.Plan(_study with { Shot = bad }));
        Reject(shot with { Lights = [new(18, "sun")] });
        Reject(shot with { Lights = [new(0, "soft"), new(0, "soft")] });
        Reject(shot with { Tracks = new() { ["Foot"] = [new(0)] } });
        Reject(shot with { Tracks = new() { ["foot"] = [new(0), new(18, Scale: [10, 1, 1])] } });
        Reject(shot with { Tracks = new() { ["foot"] = [new(0), new(19, At: [0, 0, 10])] } });
        Reject(shot with { Tracks = new() { ["foot"] = [new(0), null!] } });
        var revision = RecipeStudy.Plan(_study).Revision;
        var request = _study with { Expected = revision, DeliverSequence = true };
        Assert.Equal(revision, RecipeStudy.Plan(request).Revision);
        Assert.Throws<AblException>(() => RecipeStudy.Plan(request with { Shot = shot with { Lights = [new(19, "soft")] } }));
        Assert.Throws<AblException>(() => RecipeStudy.Plan(request with { Select = "beacon.move_f04" }));
        Assert.Throws<AblException>(() => RecipeStudy.Plan(request with { Expected = null }));
    }

    [Fact]
    public void AssemblyImpactCountsOnlyDefaultsWithNonzeroWeight()
    {
        var study = RecipeStudy.Parse(RecipeStudy.AssemblyExample) with
        {
            Variants = [new("move")],
            Shot = _study.Shot! with
            {
                Window = new(0, 7),
                Tracks = new() { ["top.lamp"] = [new(0, Rotation: [0, 0, 20]), new(4, At: [0, 0, .6])] }
            }
        };
        var map = RecipeStudy.Plan(study).Impact!;
        Assert.Equal([0, 1, 2, 3], map["assemblies.beacon.objects.lamp.at"]);
        Assert.Equal([1, 2, 3, 4, 5, 6], map["assemblies.beacon.objects.lamp.rotation"]);
    }

    [Fact]
    public void CompactComparisonReservesRoomForWindowDelivery()
    {
        var json = JsonNode.Parse(RecipeStudy.ShotExample)!;
        var shot = json["shot"]!;
        shot["count"] = 18;
        shot["window"] = JsonNode.Parse("""{"start":0,"count":12}""");
        var objects = json["scene"]!["objects"]!;
        var tracks = new JsonObject();
        shot["tracks"] = tracks;
        for (int i = 1; i <= 24; i++)
        {
            objects["item" + i] = objects["tower"]!.DeepClone();
            var keys = new JsonArray();
            for (int j = 0; j < 18; j++)
                keys.Add(new JsonObject { ["frame"] = j, ["rotation"] = new JsonArray(0, 0, j) });
            tracks["item" + i] = keys;
        }
        json["study"] = new string('s', 41);
        Assert.Equal(16176, json.ToJsonString().Length);
        var comparison = RecipeStudy.Plan(RecipeStudy.Parse(json.ToJsonString()));
        json["deliverSequence"] = true;
        json["expected"] = comparison.Revision;
        Assert.Equal(comparison.Revision, RecipeStudy.Plan(RecipeStudy.Parse(json.ToJsonString())).Revision);
        Assert.Throws<AblException>(() => RecipeStudy.Parse(json.ToJsonString().PadRight(RecipeStudy.MaxBytes + 1)));
    }

    [Fact]
    public async Task FailedWindowReportsCompletedRowsWithoutReturningPins()
    {
        var plan = RecipeStudy.Plan(_study);
        var error = await Assert.ThrowsAsync<AblException>(() => RecipeStudy.DeliverWindow(plan, "out",
            _ => Task.FromResult(plan), default, null));
        Assert.Equal("verification_failed", error.Kind);
        Assert.Contains("Completed 0", error.Hint);
    }
}
