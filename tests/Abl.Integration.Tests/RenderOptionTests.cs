using Xunit;

namespace Abl.Integration.Tests;

public sealed class RenderOptionTests
{
    [Theory]
    [InlineData("render", "final", "--recycle-every")]
    [InlineData("delivery", "export", "--timeout-seconds")]
    [InlineData("scene", "state", "--width")]
    public async Task MisplacedRenderFlagsFailBeforeSubmission(string command, string verb, string option)
    {
        var cli = AblCli.Start(command, verb, option, "2");
        cli.Environment["ABL_URL"] = "http://127.0.0.1:1";
        var result = await AblCli.RunAsync(cli, TimeSpan.FromSeconds(30));
        Assert.Equal(2, result.Code);
        Assert.Contains(option, result.Stderr);
    }
}
