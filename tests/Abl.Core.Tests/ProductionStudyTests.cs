using System.Text.Json;
using System.Text.Json.Nodes;
using Abl.Cli;
using Abl.Core.Rendering;
using Abl.Core.Trajectories;
using Abl.Daemon.Tools;
using Xunit;

namespace Abl.Core.Tests;

public sealed class ProductionStudyTests
{
    [Fact]
    public void ContactSheetLabelsStayInsideEachCellAndKeepCompleteFields()
    {
        var row = new JsonObject
        {
            ["view"] = "icon", ["lighting"] = "raking", ["id"] = 42,
            ["shapes"] = new JsonArray(1, 2), ["ß"] = 1
        };
        Assert.Equal("v0 view:icon id:42", TrajectoryService.VariantLabel(0, row, 256));
        Assert.Equal("v1 gain:-2.5", TrajectoryService.VariantLabel(1,
            new JsonObject { ["scale"] = "50%", ["gain"] = -2.5 }, 256));
        Assert.Equal("v10", TrajectoryService.VariantLabel(10, row, 40));
        Assert.Equal("v12", TrajectoryService.VariantLabel(12, row, 38));
        Assert.Equal("12", TrajectoryService.VariantLabel(12, row, 37));
        for (var width = 32; width <= 37; width++)
        {
            var ids = Enumerable.Range(0, 12).Select(i => TrajectoryService.VariantLabel(i, row, width)).ToArray();
            Assert.Equal(12, ids.Distinct().Count());
            Assert.All(ids, id => Assert.Equal(2, id.Length));
        }
        Assert.Empty(TrajectoryService.VariantLabel(0, row, 1));
        for (var width = 1; width <= 256; width++)
        {
            var text = TrajectoryService.VariantLabel(0, row, width);
            Assert.True(text.Length == 0 || 4 + (text.Length - 1) * 12 + 10 <= width);
        }
    }

    [Theory]
    [InlineData("cycles_cpu", 19)]
    [InlineData("cycles_gpu", 19)]
    [InlineData("eevee", null)]
    [InlineData("workbench", null)]
    public void McpSummaryUsesRestUnitsAndCyclesOnlyBaseSeed(string engine, int? configured)
    {
        var result = new BatchResult(["a", "b"], "sheet", "local")
        {
            Variants = [
                new(0, 0, 0, 32, 16, engine, "5.2", 4, 19, 3.5),
                new(1, 1, 0, 32, 16, engine, "5.2", 4, 19, null)
            ]
        };
        var rest = JsonSerializer.SerializeToNode(result, JsonSerializerOptions.Web)!["variants"]!;
        var compact = JsonNode.Parse(AblTools.VariantSummary(result, 2))!;
        Assert.Equal(configured, compact["configuredBaseSeed"]?.GetValue<int>());
        Assert.False(compact.AsObject().ContainsKey("effectiveSeed"));
        Assert.False(rest[0]!.AsObject().ContainsKey("effectiveSeed"));
        Assert.Equal(19, compact["requestedSeed"]!.GetValue<int>());
        Assert.Single(compact["blenderVersions"]!.AsArray());
        foreach (var key in new[] { "engine", "width", "height", "requestedSamples", "requestedSeed", "configuredBaseSeed" })
            Assert.True(JsonNode.DeepEquals(rest[0]![key], compact[key]));
        for (int i = 0; i < 2; i++)
            Assert.True(JsonNode.DeepEquals(rest[i]!["durationMs"], compact["durationMs"]![i]));
    }

    [Theory]
    [InlineData("session_open", true)]
    [InlineData("render_final", true)]
    [InlineData("batch_run", false)]
    public void StructuredOutputHasOneChannelAndPreservesFields(string operation, bool success)
    {
        Assert.True(OperationJson.Supports(operation));
        Assert.False(OperationJson.Supports("replay_run"));
        var value = new JsonObject { ["id"] = "a\nb", ["durationMs"] = 42 };
        using var output = new StringWriter();
        using var error = new StringWriter();
        Assert.Equal(success ? 0 : 1, OperationJson.Write(value, success, output, error));
        Assert.Empty((success ? error : output).ToString());
        Assert.True(JsonNode.DeepEquals(value, JsonNode.Parse((success ? output : error).ToString())));
    }

    [Fact]
    public void GroupsByEngineAndLeavesAbsentEvidenceUnknown()
    {
        var a = new string('a', 64);
        var b = new string('b', 64);
        var reports = ProductionStudy.Summarize([
            new("cycles_gpu", null, WorkerFailed: true),
            new("cycles_cpu", 1000, true, false, null, false, a, a),
            new("cycles_cpu", 2000, false, true, true, false, b, a, 300)
        ], new Dictionary<string, double> { ["cycles_cpu"] = 12 });
        Assert.Equal(new EngineSummary("cycles_cpu", 2, 2, 3000, 1, 1, 1, 1, 1, 2, 1, 1, 50, 3000, .01, 1, 300, 2), reports[0]);
        Assert.Null(reports[1].MeanRecoveryMs);
        Assert.Throws<ArgumentException>(() => ProductionStudy.Summarize([new("cycles_cpu", 1, RecoveryMs: 42)]));
        Assert.Null(reports[1].EstimatedCost);
        Assert.Null(reports[1].MsPerAccepted);
        Assert.Null(reports[1].UnassistedPercent);
        Assert.Equal(0, reports[1].RecoveryChecks);
        Assert.Throws<ArgumentException>(() => ProductionStudy.Summarize([new("cycles_cpu", double.NaN)]));
        Assert.Throws<ArgumentException>(() => ProductionStudy.Summarize([new("cycles_gpu", 1, ExpectedRgbaSha256: a)]));
        Assert.Throws<ArgumentOutOfRangeException>(() => ProductionStudy.Summarize(
            Enumerable.Repeat(new StudyObservation("eevee", 2), 10_001)));
    }
}
