using System.Text;
using System.Text.Json;
using Abl.Cli;
using Xunit;

namespace Abl.Core.Tests;

public sealed class ProjectCheckTests
{
    [Fact]
    public void SamePackageDoesNotSatisfyAnotherBuildPin()
    {
        var pin = new string('a', 40);
        var request = JsonSerializer.SerializeToElement(new { version = 1, tool = "abl", package = "1.0", revision = pin });
        Assert.True(ProjectCheck.Compare(request, "1.0", pin, null).Pass);
        Assert.False(ProjectCheck.Compare(request, "1.0", new string('b', 40), null).Pass);
        Assert.False(ProjectCheck.Compare(request, "1.0", "unknown", null).Pass);
        Assert.False(ProjectCheck.Compare(request, "1.1", pin, null).Pass);
    }

    [Fact]
    public void ReportsCurrentInstallationAndExactCapabilities()
    {
        var report = ProjectCheck.Parse(Encoding.UTF8.GetBytes(ProjectCheck.Example));
        var info = PackageInfo.ToJson(AppContext.BaseDirectory);
        Assert.True(report.Pass);
        Assert.Equal("abl", report.Tool);
        Assert.Equal(info["version"]!.GetValue<string>(), report.Package);
        Assert.Equal(info["revision"]!.GetValue<string>(), report.Revision);
        Assert.Equal(info["worker"]!["manifestDigest"]?.GetValue<string>(), report.WorkerManifestDigest);
        Assert.Contains("delivery.handoff", report.Capabilities);
        var stale = ProjectCheck.Parse("""{"version":1,"tool":"abl","requires":["Delivery.handoff"],"package":"other"}"""u8.ToArray());
        Assert.False(stale.Pass);
        Assert.Equal(2, stale.Problems.Length);
    }

    [Theory]
    [InlineData("{}")]
    [InlineData("""{"version":1,"tool":"agd"}""")]
    [InlineData("""{"version":1,"tool":"abl","other":false}""")]
    [InlineData("""{"version":1,"tool":"abl","revision":"unknown"}""")]
    [InlineData("""{"version":1,"tool":"abl","requires":["a","a"]}""")]
    [InlineData("""{"version":1,"tool":"abl","requires":[null]}""")]
    [InlineData("""{"version":1,"tool":"abl","tool":"abl"}""")]
    [InlineData("""{"version":1,"tool":"abl","requires":{}}""")]
    public void RefusesInvalidRequirements(string input) =>
        Assert.Equal("bad_request", Assert.Throws<AblException>(() => ProjectCheck.Parse(Encoding.UTF8.GetBytes(input))).Kind);

    [Fact]
    public void EnforcesByteLimit()
    {
        var raw = ProjectCheck.Example.PadRight(ProjectCheck.MaxBytes);
        Assert.True(ProjectCheck.Parse(Encoding.UTF8.GetBytes(raw)).Pass);
        Assert.Throws<AblException>(() => ProjectCheck.Parse(Encoding.UTF8.GetBytes(raw + " ")));
    }
}
