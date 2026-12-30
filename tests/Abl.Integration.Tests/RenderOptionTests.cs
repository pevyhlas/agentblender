using System.Net;
using System.Net.Sockets;
using System.Text;
using System.Text.Json.Nodes;
using Xunit;

namespace Abl.Integration.Tests;

public sealed class RenderOptionTests
{
    [Fact]
    public async Task SceneInputFailuresReturnUsageBeforeSubmission()
    {
        var path = Path.GetTempFileName();
        try
        {
            foreach (var script in new[] { path, path + ".absent" })
            {
                var cli = AblCli.Start("scene", "exec", "test", "--script", script, "--params", "{", "--json");
                cli.Environment["ABL_URL"] = "http://127.0.0.1:1";
                var result = await AblCli.RunAsync(cli, TimeSpan.FromSeconds(30));
                Assert.Equal(2, result.Code);
                Assert.Empty(result.Stdout);
                Assert.Contains("--script", result.Stderr);
            }
        }
        finally { File.Delete(path); }
    }

    [Fact]
    public async Task StructuredRejectionPreservesRecoveryFields()
    {
        using var listener = new TcpListener(IPAddress.Loopback, 0);
        listener.Start();
        var cli = AblCli.Start("render", "final", "--session", "test", "--json");
        cli.Environment["ABL_URL"] = $"http://{listener.LocalEndpoint}";
        using var deadline = new CancellationTokenSource(TimeSpan.FromSeconds(30));
        var resultTask = AblCli.RunAsync(cli, TimeSpan.FromSeconds(30));
        using var connection = await listener.AcceptTcpClientAsync(deadline.Token);
        using var stream = connection.GetStream();
        using var reader = new StreamReader(stream);
        while (await reader.ReadLineAsync(deadline.Token) is { Length: > 0 }) { }
        const string body = """{"kind":"worker_dead","message":"lost","hint":"branch","lastCheckpoint":"abc"}""";
        await stream.WriteAsync(Encoding.ASCII.GetBytes(
            $"HTTP/1.1 400 Bad Request\r\nContent-Length: {body.Length}\r\nConnection: close\r\n\r\n{body}"), deadline.Token);
        var result = await resultTask;
        Assert.Equal(1, result.Code);
        Assert.Empty(result.Stdout);
        Assert.True(JsonNode.DeepEquals(JsonNode.Parse(body), JsonNode.Parse(result.Stderr)));
    }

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
