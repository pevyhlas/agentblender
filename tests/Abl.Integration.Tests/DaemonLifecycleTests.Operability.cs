using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text.Json.Nodes;
using Abl.Core;
using Abl.Core.Config;
using ModelContextProtocol.Client;
using Xunit;

namespace Abl.Integration.Tests;

/// <summary>
/// 008 T039 through the built CLI and a real daemon with the <see cref="StubWorker"/> (unit
/// lane): AC-27 <c>daemon_status</c> parity over MCP, REST and CLI with no token value;
/// <c>daemon_status</c> reporting <c>blender.allowUnsupported</c> and a spawn refusal's check;
/// AC-29 quiet logs; AC-22/AC-23 <c>install-service --dry-run</c> writing nothing and its
/// <c>ExecStart</c> running <c>abl --version</c> under an empty environment.
/// </summary>
public sealed partial class DaemonLifecycleTests
{
    [Fact]
    public async Task ProjectRequirementsAgreeAcrossCliRestAndMcp()
    {
        var file = Path.Combine(PrivateDir("requirements"), "requirements.json");
        await File.WriteAllTextAsync(file, ProjectCheck.Example);
        var (exit, text, error) = await RunAsync(["project", "check", "--request", file, "--json"]);
        Assert.True(exit == 0, error);
        var cli = JsonNode.Parse(text)!;
        Assert.True(cli["pass"]!.GetValue<bool>());
        Assert.Equal(0, (await RunAsync(["daemon", "start", "--json", "--timeout", "60"])).Item1);
        using var http = new HttpClient { BaseAddress = new Uri($"http://127.0.0.1:{_port}") };
        await using var mcp = await McpClient.CreateAsync(new HttpClientTransport(new() { Endpoint = new Uri(http.BaseAddress, "/mcp") }));
        var request = JsonNode.Parse(ProjectCheck.Example)!;
        using var response = await http.PostAsync("/api/ops/project_check", Json(new JsonObject { ["request"] = request }));
        Assert.True(JsonNode.DeepEquals(cli, JsonNode.Parse(await response.Content.ReadAsStringAsync())));
        var call = await mcp.CallToolAsync("project_check", new Dictionary<string, object?> { ["request"] = request });
        Assert.True(JsonNode.DeepEquals(cli, JsonNode.Parse(call.StructuredContent!.Value.GetRawText())));
        request["package"] = "stale";
        await File.WriteAllTextAsync(file, request.ToJsonString());
        Assert.Equal(1, (await RunAsync(["project", "check", "--request", file, "--json"])).Item1);
        request["revision"] = "unknown";
        Assert.True((await mcp.CallToolAsync("project_check", new Dictionary<string, object?> { ["request"] = request })).IsError);
        await File.WriteAllTextAsync(file, request.ToJsonString());
        var (invalid, output, failure) = await RunAsync(["project", "check", "--request", file, "--json"]);
        Assert.Equal(2, invalid);
        Assert.Empty(output);
        var detail = JsonNode.Parse(failure)!;
        Assert.Equal("bad_request", detail["kind"]!.GetValue<string>());
        Assert.Contains("revision", detail["message"]!.GetValue<string>());
        Assert.Contains("guide", detail["hint"]!.GetValue<string>());
        File.Delete(file);
        var (missing, _, unavailable) = await RunAsync(["project", "check", "--request", file, "--json"]);
        Assert.Equal(2, missing);
        Assert.Equal("input_unavailable", JsonNode.Parse(unavailable)!["kind"]!.GetValue<string>());
    }

    [Fact]
    public async Task TruncatedStudyStreamPreservesProgressAndReportsTransportFailure()
    {
        var file = Path.Combine(PrivateDir("studies"), "study.json");
        await File.WriteAllTextAsync(file, Core.Trajectories.RecipeStudy.Example);
        using var limit = new CancellationTokenSource(TimeSpan.FromSeconds(30));
        using var listener = new System.Net.Sockets.TcpListener(System.Net.IPAddress.Loopback, _port);
        listener.Start();
        var pending = RunAsync(["recipe", "study", "--request", file, "--json"]);
        using (var client = await listener.AcceptTcpClientAsync(limit.Token))
        {
            await using var stream = client.GetStream();
            using var reader = new StreamReader(stream);
            var size = 0;
            while (await reader.ReadLineAsync(limit.Token) is { Length: > 0 } line)
                if (line.StartsWith("Content-Length:", StringComparison.OrdinalIgnoreCase))
                    size = int.Parse(line.Split(':')[1], System.Globalization.CultureInfo.InvariantCulture);
            Assert.InRange(size, 1, 16384);
            Assert.Equal(size, await reader.ReadBlockAsync(new char[size], limit.Token));
            const string first = "{\"progress\":{\"completed\":[\"shield.warm\"]}}\n";
            var response = "HTTP/1.1 200 OK\r\nContent-Type: application/x-ndjson\r\nTransfer-Encoding: chunked\r\n\r\n" +
                $"{first.Length:x}\r\n{first}\r\n"; // Disconnect without the terminating zero chunk.
            await stream.WriteAsync(System.Text.Encoding.ASCII.GetBytes(response), limit.Token);
        }
        var result = await pending;
        Assert.Equal(1, result.Code);
        Assert.Empty(result.Stdout);
        Assert.Contains("shield.warm", result.Stderr);
        Assert.Contains("study response interrupted", result.Stderr);
    }

    [Fact]
    public async Task PruneRejectsStudyDryRunBeforeConnecting()
    {
        using var listener = new System.Net.Sockets.TcpListener(System.Net.IPAddress.Loopback, _port);
        listener.Start();
        foreach (var flags in new[] { "--force --dry-run", "--dry-run --force", "--dry-run true --force" })
        {
            var result = await RunAsync(["checkpoint", "prune", .. flags.Split(' ')],
                new() { ["ABL_HTTP_TIMEOUT_SECONDS"] = "2" });
            Assert.False(listener.Pending());
            Assert.Equal(2, result.Code);
            Assert.Contains("--dry-run", result.Stderr);
        }
        Assert.Equal(2, (await RunAsync(["checkpoint", "prune", "--force", "--dry-run=true", "--json"],
            new() { ["ABL_HTTP_TIMEOUT_SECONDS"] = "2" })).Code);
        Assert.False(listener.Pending());
    }

    [Fact(Timeout = 120_000)]
    public async Task BudgetLeavesRoomForSelectionAcrossAllThreeSurfaces()
    {
        var (startCode, _, error) = await RunAsync(["daemon", "start", "--json", "--timeout", "60"]);
        Assert.True(startCode == 0, error);
        var pieces = Enumerable.Range(0, 31).ToArray();
        var request = System.Text.Json.JsonSerializer.SerializeToNode(new
        {
            version = 1, study = "beacon", recipe = "scene", style = "inventory", render = new { },
            scene = new
            {
                geometry = new { cube = new { shape = "box", size = new[] { .1, .1, .1 } } },
                materials = Enumerable.Range(0, 3).ToDictionary(i => $"paint{i}", i => new { color = new[] { 1, 0, i * .5 } }),
                objects = pieces.ToDictionary(i => $"piece{i}", i => new { geometry = "cube", material = "paint0", at = new[] { i % 8, i / 8, 0 } })
            },
            variants = Enumerable.Range(0, 11).Select(i => new
            {
                key = $"v{i}", edits = pieces.Select(j => new { target = $"piece{j}", material = i == j ? "paint2" : "paint1" })
            }),
            dryRun = true
        })!.AsObject();
        var file = Path.Combine(PrivateDir("studies"), "large.json");
        using var http = new HttpClient { BaseAddress = new Uri($"http://127.0.0.1:{_port}") };
        await using var mcp = await McpClient.CreateAsync(new HttpClientTransport(new() { Endpoint = new Uri(http.BaseAddress, "/mcp") }));
        async Task<string> Check(bool refuse)
        {
            var json = request.ToJsonString();
            Assert.True(json.Length <= 16384);
            await File.WriteAllTextAsync(file, json);
            var (exit, stdout, stderr) = await RunAsync(["recipe", "study", "--request", file, "--json"]);
            using var response = await http.PostAsync("/api/ops/recipe_study", Json(new JsonObject { ["request"] = request.DeepClone() }));
            var rest = await response.Content.ReadAsStringAsync();
            var call = await mcp.CallToolAsync("recipe_study", new Dictionary<string, object?> { ["request"] = request });
            var text = Assert.IsType<ModelContextProtocol.Protocol.TextContentBlock>(Assert.Single(call.Content)).Text;
            if (refuse)
            {
                Assert.NotEqual(0, exit);
                Assert.True(call.IsError);
                foreach (var message in new[] { stdout + stderr, rest, text }) Assert.Contains("room for selection", message);
                return "";
            }
            Assert.True(exit == 0, stderr);
            Assert.True(JsonNode.DeepEquals(JsonNode.Parse(stdout), JsonNode.Parse(rest)), rest);
            Assert.True(JsonNode.DeepEquals(JsonNode.Parse(stdout), JsonNode.Parse(text)), text);
            return JsonNode.Parse(stdout)!["revision"]!.GetValue<string>();
        }
        await Check(true);
        request["variants"]!.AsArray().RemoveAt(10);
        var revision = await Check(false);
        request["select"] = "beacon.v9";
        request["expected"] = revision;
        Assert.Equal(revision, await Check(false));
        request.Remove("select");
        request.Remove("expected");
        request.Remove("dryRun");
        var library = new JsonObject { ["version"] = 1, ["materials"] = request["scene"]!["materials"]!.DeepClone() };
        request["scene"]!["materials"] = new JsonObject();
        request["library"] = library;
        // Vary the precision of zero so the compact wire size hits the reserve exactly.
        var padding = 16176 - request.ToJsonString().Length;
        Assert.True(padding > 1);
        async Task<string> Split(int extra)
        {
            library["materials"]!["paint0"]!["color"]![1] = JsonNode.Parse("0." + new string('0', padding - 1 + extra));
            var local = request.DeepClone().AsObject();
            local.Remove("library");
            await File.WriteAllTextAsync(file, local.ToJsonString());
            await File.WriteAllTextAsync(file + ".lib", library.ToJsonString());
            var (code, output, message) = await RunAsync(["recipe", "study", "--request", file, "--library", file + ".lib", "--dry-run", "--json"]);
            if (extra != 0)
            {
                Assert.Equal(2, code);
                Assert.Contains("room for selection", message);
                return "";
            }
            Assert.True(code == 0, message);
            return JsonNode.Parse(output)!["revision"]!.GetValue<string>();
        }
        await Split(1);
        var exact = await Split(0);
        Assert.Equal(16176, request.ToJsonString().Length);
        request["select"] = "beacon.v9";
        request["expected"] = exact;
        Assert.Equal(exact, await Split(0));
        using var sessions = await http.PostAsync("/api/ops/session_list", Json([]));
        Assert.Empty(JsonNode.Parse(await sessions.Content.ReadAsStringAsync())!["items"]!.AsArray());
    }

    [Theory(Timeout = 120_000)]
    [InlineData(false)]
    [InlineData(true)]
    [InlineData(true, true)]
    [InlineData(false, false, true)]
    [InlineData(false, false, true, true)]
    public async Task StudyPlanMatchesOverAllThreeSurfacesWithoutOpeningASession(bool library, bool assembly = false, bool shot = false, bool track = false)
    {
        var (startCode, _, error) = await RunAsync(["daemon", "start", "--json", "--timeout", "60"]);
        Assert.True(startCode == 0, error);
        var request = JsonNode.Parse(shot ? Core.Trajectories.RecipeStudy.ShotExample : assembly ? Core.Trajectories.RecipeStudy.AssemblyExample :
            library ? Core.Trajectories.RecipeStudy.LibraryExample : Core.Trajectories.RecipeStudy.Example)!.AsObject();
        if (assembly) request["review"] = true;
        if (track)
        {
            var move = request["shot"]!;
            move["count"] = 36;
            move["window"] = new JsonObject { ["start"] = 24, ["count"] = 12 };
            move["via"] = JsonNode.Parse("""[{"frame":26,"pose":"left"}]""");
            move["tracks"] = JsonNode.Parse("""{"tower":[{"frame":0},{"frame":35,"rotation":[0,0,90]}]}""");
            move["lights"] = JsonNode.Parse("""[{"frame":12,"lighting":"soft"}]""");
        }
        var file = Path.Combine(PrivateDir("studies"), "study.json");
        var local = request.DeepClone().AsObject();
        string[] extra = [];
        if (library)
        {
            await File.WriteAllTextAsync(file + ".library", local["library"]!.ToJsonString());
            local.Remove("library");
            extra = ["--library", file + ".library"];
            await File.WriteAllTextAsync(file, request.ToJsonString());
            Assert.Equal(2, (await RunAsync(["recipe", "study", "--request", file, .. extra, "--dry-run"])).Item1);
        }
        await File.WriteAllTextAsync(file, local.ToJsonString());
        foreach (var flag in new[] { "--dryrun", "--dry-run --dry-run", "--material brass" })
            Assert.Equal(2, (await RunAsync(["recipe", "study", "--request", file, .. flag.Split(' '), "--json"])).Item1);
        var (exit, stdout, stderr) = await RunAsync(["recipe", "study", "--request", file, .. extra, "--dry-run", "--json"]);
        Assert.True(exit == 0, stderr);
        request["dryRun"] = true;
        using var http = new HttpClient { BaseAddress = new Uri($"http://127.0.0.1:{_port}") };
        using var response = await http.PostAsync("/api/ops/recipe_study", Json(new JsonObject { ["request"] = request }));
        var rest = JsonNode.Parse(await response.Content.ReadAsStringAsync());
        Assert.True(JsonNode.DeepEquals(rest, JsonNode.Parse(stdout)));
        if (assembly) Assert.Equal("plan", rest!["review"]!["kind"]!.GetValue<string>());
        if (track) Assert.Equal(24, rest!["review"]!["track"]!["start"]!.GetValue<int>());
        await using var mcp = await McpClient.CreateAsync(new HttpClientTransport(new() { Endpoint = new Uri(http.BaseAddress, "/mcp") }));
        var call = await mcp.CallToolAsync("recipe_study", new Dictionary<string, object?> { ["request"] = request });
        var text = Assert.IsType<ModelContextProtocol.Protocol.TextContentBlock>(Assert.Single(call.Content)).Text;
        Assert.True(JsonNode.DeepEquals(rest, JsonNode.Parse(text)), text);
        var resources = await mcp.ListResourcesAsync();
        Assert.Equal(8, resources.Count(r => r.Uri.StartsWith("skill://abl-", StringComparison.Ordinal)));
        await using var other = await McpClient.CreateAsync(new HttpClientTransport(new() { Endpoint = new Uri(http.BaseAddress, "/mcp") }));
        foreach (var (key, body) in Core.Trajectories.RecipeStudy.Guide)
        {
            var resource = await other.ReadResourceAsync($"skill://{key}/SKILL.md");
            var entry = Assert.Single(resource.Contents);
            var md = entry is ModelContextProtocol.Protocol.TextResourceContents content ? content.Text :
                System.Text.Encoding.UTF8.GetString(((ModelContextProtocol.Protocol.BlobResourceContents)entry).Blob.Span);
            Assert.Contains(body, md);
        }
        using var sessions = await http.PostAsync("/api/ops/session_list", Json([]));
        Assert.Empty(JsonNode.Parse(await sessions.Content.ReadAsStringAsync())!["items"]!.AsArray());
        var refused = await mcp.CallToolAsync("recipe_study", new Dictionary<string, object?> { ["request"] = request, ["dryRun"] = true });
        Assert.True(refused.IsError);
        Assert.StartsWith("bad_request:", Assert.IsType<ModelContextProtocol.Protocol.TextContentBlock>(Assert.Single(refused.Content)).Text);
    }

    [Fact(Timeout = 120_000)]
    public async Task DaemonStatusIsOneObjectOverMcpRestAndCliAndCarriesNoTokenValue()
    {
        var token = "tok-" + Guid.NewGuid().ToString("N");
        var env = new Dictionary<string, string> { ["ABL_DESKTOP_TOKEN"] = token };
        var (startCode, started, startErr) = await RunAsync(["daemon", "start", "--json", "--timeout", "60"], env);
        Assert.True(startCode == 0, startErr);
        var pid = JsonNode.Parse(started)!["pid"]!.GetValue<int>();

        using var http = new HttpClient { BaseAddress = new Uri($"http://127.0.0.1:{_port}") };
        using var response = await http.PostAsync("/api/ops/daemon_status", Json([]));
        var restText = await response.Content.ReadAsStringAsync();
        Assert.True(response.IsSuccessStatusCode, restText);
        var rest = JsonNode.Parse(restText)!;

        await using var mcp = await McpClient.CreateAsync(new HttpClientTransport(new() { Endpoint = new Uri($"http://127.0.0.1:{_port}/mcp") }));
        var call = await mcp.CallToolAsync("daemon_status", new Dictionary<string, object?>());
        var mcpText = call.StructuredContent!.Value.GetRawText();
        var viaMcp = JsonNode.Parse(mcpText)!;

        var (cliCode, cliText, cliErr) = await RunAsync(["daemon", "status", "--json"], env);
        Assert.True(cliCode == 0, cliErr);
        var cli = JsonNode.Parse(cliText)!.AsObject();
        var local = cli["local"]!.AsObject();
        cli.Remove("local");

        // AC-27: identical shared fields; only the CLI adds `local`.
        Assert.True(JsonNode.DeepEquals(rest, viaMcp), $"REST {restText}\nMCP {mcpText}");
        Assert.True(JsonNode.DeepEquals(rest, cli), $"REST {restText}\nCLI {cli.ToJsonString()}");
        Assert.Equal(pid, rest["pid"]!.GetValue<int>());
        Assert.Equal($"http://127.0.0.1:{_port}", rest["url"]!.GetValue<string>());
        Assert.Contains(rest["logFile"]!.GetValue<string>(), started);
        Assert.Equal("5.2.1", rest["blender"]!["version"]!.GetValue<string>());
        Assert.Equal("reference", rest["blender"]!["support"]!.GetValue<string>());
        Assert.False(rest["blender"]!["allowUnsupported"]!.GetValue<bool>());
        Assert.True(rest["workers"]!["ready"]!.GetValue<int>() >= 1);
        Assert.Equal("<redacted>", rest["config"]!["effective"]!["desktop.token"]!["value"]!.GetValue<string>());
        Assert.Equal(Abl.Core.Lifecycle.DaemonPaths.StateFile(Store), local["stateFile"]!.GetValue<string>());
        Assert.False(local["service"]!["runsThisDaemon"]!.GetValue<bool>());

        // No output carries the token value.
        Assert.DoesNotContain(token, restText);
        Assert.DoesNotContain(token, mcpText);
        Assert.DoesNotContain(token, cliText);
        var (_, statusText, _) = await RunAsync(["daemon", "status"], env);
        Assert.Contains($"running pid {pid}", statusText);
        Assert.DoesNotContain(token, statusText);

        var (stopCode, _, stopErr) = await RunAsync(["daemon", "stop", "--json"]);
        Assert.True(stopCode == 0, stopErr);
        AssertNoOrphans(pid);
    }

    [Fact(Timeout = 120_000)]
    public async Task DaemonStatusShowsAllowUnsupportedAndASpawnRefusalsCheck()
    {
        // FR-003, plan A4: unsupported use is visible. The 5.1.0 stub is admitted by
        // blender.allowUnsupported, then its hello (5.2.1) disagrees with the probe, so every
        // spawn is refused with blender.version, which lastWorkerError names (T036).
        await File.WriteAllTextAsync(Path.Combine(_root, "config.json"), """{"version":1,"blender":{"allowUnsupported":true}}""");
        File.SetUnixFileMode(Path.Combine(_root, "config.json"), UnixFileMode.UserRead | UnixFileMode.UserWrite);
        await using var old = new StubWorker(PrivateDir("old-blender"), version: "5.1.0");
        var logFile = Path.Combine(_root, "foreground.log");
        using var daemon = Process.Start(Prepare(["daemon", "run", "--log-file", logFile], new() { ["ABL_BLENDER"] = old.ScriptPath }))!;
        try
        {
            JsonNode? status = null;
            Assert.True(await WaitUntilAsync(async () =>
            {
                status = await TryStatusAsync();
                return status?["workers"]?["lastWorkerError"] is JsonObject;
            }, TimeSpan.FromSeconds(60)), $"no lastWorkerError; last status {status?.ToJsonString()}");

            Assert.Equal(daemon.Id, status!["pid"]!.GetValue<int>());
            Assert.True(status["blender"]!["allowUnsupported"]!.GetValue<bool>());
            Assert.Equal("unsupported", status["blender"]!["support"]!.GetValue<string>());
            Assert.Equal("5.1.0", status["blender"]!["version"]!.GetValue<string>());
            Assert.Equal("blender.version", status["workers"]!["lastWorkerError"]!["check"]!.GetValue<string>());
            Assert.Equal(0, status["workers"]!["ready"]!.GetValue<int>());
        }
        finally
        {
            UnixIdentity.Signal(daemon.Id, UnixIdentity.SigTerm);
            await daemon.WaitForExitAsync().WaitAsync(TimeSpan.FromSeconds(30));
        }
    }

    [Fact(Timeout = 120_000)]
    public async Task AtTheDefaultLevelTheLogHasOneStartupSummaryAndNoRequestLines()
    {
        // AC-29: start, one session open/preview/close (REST) plus an MCP client, stop.
        var pid = await StartAsync();
        using (var http = new HttpClient { BaseAddress = new Uri($"http://127.0.0.1:{_port}") })
        {
            using var opened = await http.PostAsync("/api/ops/session_open", Json(new JsonObject { ["project"] = "quiet" }));
            Assert.True(opened.IsSuccessStatusCode, await opened.Content.ReadAsStringAsync());
            var session = JsonNode.Parse(await opened.Content.ReadAsStringAsync())!["id"]!.GetValue<string>();
            using var preview = await http.PostAsync("/api/ops/scene_preview", Json(new JsonObject { ["session"] = session, ["size"] = 64 }));
            Assert.True(preview.IsSuccessStatusCode, await preview.Content.ReadAsStringAsync());
            using var closed = await http.PostAsync("/api/ops/session_close", Json(new JsonObject { ["session"] = session }));
            Assert.True(closed.IsSuccessStatusCode, await closed.Content.ReadAsStringAsync());

            await using var mcp = await McpClient.CreateAsync(new HttpClientTransport(new() { Endpoint = new Uri($"http://127.0.0.1:{_port}/mcp") }));
            Assert.Contains(await mcp.ListToolsAsync(), t => t.Name == "daemon_status");
        }

        var logFile = Abl.Core.Lifecycle.DaemonState.Read(Store)!.LogFile!;
        var (stopCode, _, stopErr) = await RunAsync(["daemon", "stop", "--json"]);
        Assert.True(stopCode == 0, stopErr);

        var lines = await File.ReadAllLinesAsync(logFile);
        var log = string.Join('\n', lines);
        Assert.Single(lines, l => l.Contains($"daemon {AblVersion.Current} started: pid {pid}, http://127.0.0.1:{_port}", StringComparison.Ordinal));
        Assert.DoesNotContain(lines, l => l.Contains("Microsoft.AspNetCore", StringComparison.Ordinal)
            || l.Contains("ModelContextProtocol", StringComparison.Ordinal)
            || l.Contains("Microsoft.Hosting", StringComparison.Ordinal));
        Assert.Contains(lines, l => l.Contains(" closed", StringComparison.Ordinal) && l.Contains("session ", StringComparison.Ordinal));
        Assert.Contains(lines, l => l.Contains($"daemon pid {pid} stopping", StringComparison.Ordinal));
        Assert.All(lines, l => Assert.Matches(@"^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d{3}Z (info|warn|fail|crit|dbug|trce): ", l));
        Assert.True(lines.Length < 40, log);
    }

    [Theory(Timeout = 120_000)]
    [InlineData(false)]
    [InlineData(true)]
    public async Task WarningSuppressesInformationAndStartupUnlessFrameworkRequestsAreExplicitlyEnabled(bool frameworkOverride)
    {
        var logFile = Path.Combine(_root, "warning.log");
        var start = Prepare(["daemon", "run", "--log-file", logFile], new() { ["ABL_LOG_LEVEL"] = "Warning" });
        // Only this case's explicit framework setting may override the quiet-log defaults.
        foreach (var name in start.Environment.Keys.Where(k => k.StartsWith("Logging__", StringComparison.OrdinalIgnoreCase)).ToList())
        {
            start.Environment.Remove(name);
        }

        if (frameworkOverride)
        {
            start.Environment["Logging__LogLevel__Microsoft.AspNetCore"] = "Information";
        }

        using var daemon = Process.Start(start)!;
        var stdout = daemon.StandardOutput.ReadToEndAsync();
        var stderr = daemon.StandardError.ReadToEndAsync();
        try
        {
            Assert.Equal(daemon.Id, (await HealthAsync())["pid"]!.GetValue<int>());
            using var http = new HttpClient
            {
                BaseAddress = new Uri($"http://127.0.0.1:{_port}"),
                Timeout = TimeSpan.FromSeconds(10),
            };
            using var status = await http.PostAsync("/api/ops/daemon_status", Json([]));
            var statusText = await status.Content.ReadAsStringAsync();
            Assert.True(status.IsSuccessStatusCode, statusText);
            Assert.Equal("warning", JsonNode.Parse(statusText)!["config"]!["effective"]!["daemon.logLevel"]!["value"]!.GetValue<string>());

            using var opened = await http.PostAsync("/api/ops/session_open", Json(new JsonObject { ["project"] = "warning" }));
            var openedText = await opened.Content.ReadAsStringAsync();
            Assert.True(opened.IsSuccessStatusCode, openedText);
            var session = JsonNode.Parse(openedText)!["id"]!.GetValue<string>();
            using var closed = await http.PostAsync("/api/ops/session_close", Json(new JsonObject { ["session"] = session }));
            Assert.True(closed.IsSuccessStatusCode, await closed.Content.ReadAsStringAsync());

            // A positive Warning control proves an empty/misdirected log cannot pass the test.
            using var rejected = new HttpRequestMessage(HttpMethod.Get, "/healthz");
            rejected.Headers.Add("Origin", "null");
            using var refusal = await http.SendAsync(rejected);
            Assert.Equal(System.Net.HttpStatusCode.Forbidden, refusal.StatusCode);
        }
        finally
        {
            if (!daemon.HasExited) UnixIdentity.Signal(daemon.Id, UnixIdentity.SigTerm);
            try
            {
                await daemon.WaitForExitAsync().WaitAsync(TimeSpan.FromSeconds(30));
            }
            catch (TimeoutException)
            {
                daemon.Kill(entireProcessTree: true);
                await daemon.WaitForExitAsync().WaitAsync(TimeSpan.FromSeconds(10));
                throw;
            }

            // Process exit includes logger disposal; drain the original pipes before inspecting bytes.
            await Task.WhenAll(stdout, stderr).WaitAsync(TimeSpan.FromSeconds(10));
        }

        Assert.True(daemon.ExitCode == 0, await stderr);
        Assert.DoesNotContain(Processes(), p => p.Args.Contains(RuntimeDir + "/", StringComparison.Ordinal));
        var lines = await File.ReadAllLinesAsync(logFile);
        Assert.Contains(lines, line => line.Contains(" warn: Abl.Daemon.HostGuard", StringComparison.Ordinal)
            && line.Contains("host guard rejected a request with 403", StringComparison.Ordinal));
        Assert.DoesNotContain(lines, line => line.Contains(" info: Abl.", StringComparison.Ordinal));
        Assert.DoesNotContain(lines, line => line.Contains($"daemon {AblVersion.Current} started:", StringComparison.Ordinal));

        if (frameworkOverride)
        {
            Assert.Contains(lines, line => line.Contains(" info: Microsoft.AspNetCore.Hosting.Diagnostics", StringComparison.Ordinal)
                && line.Contains($"Request starting HTTP/1.1 POST http://127.0.0.1:{_port}/api/ops/daemon_status", StringComparison.Ordinal));
            Assert.Contains(lines, line => line.Contains(" info: Microsoft.AspNetCore.Hosting.Diagnostics", StringComparison.Ordinal)
                && line.Contains($"Request finished HTTP/1.1 POST http://127.0.0.1:{_port}/api/ops/daemon_status", StringComparison.Ordinal));
        }
        else
        {
            Assert.DoesNotContain(lines, line => line.Contains(" info: ", StringComparison.Ordinal));
            Assert.DoesNotContain(lines, line => line.Contains("Request starting", StringComparison.Ordinal)
                || line.Contains("Request finished", StringComparison.Ordinal));
        }
    }

    [Fact(Timeout = 60_000)]
    public async Task InstallServiceDryRunWritesNothingAndItsExecStartRunsUnderAnEmptyEnvironment()
    {
        // AC-22: the unit (or plist) carries DOTNET_ROOT and no ABL_* key or secret; a dry run
        // changes no file. AC-23: its ExecStart runs `abl --version` under `env -i`.
        var home = Path.Combine(_root, "home");
        var (code, stdout, stderr) = await RunAsync(["daemon", "install-service", "--dry-run", "--json"],
            new() { ["ABL_DESKTOP_TOKEN"] = "s3cret-token" });
        Assert.True(code == 0, stderr);
        var plan = JsonNode.Parse(stdout)!;
        Assert.True(plan["dryRun"]!.GetValue<bool>());
        Assert.Empty(Directory.EnumerateFileSystemEntries(home, "*", SearchOption.AllDirectories));
        Assert.False(File.Exists(plan["path"]!.GetValue<string>()));

        var expectedRoot = Path.TrimEndingDirectorySeparator(Path.GetFullPath(Path.Combine(RuntimeEnvironment.GetRuntimeDirectory(), "..", "..", "..")));
        var root = plan["dotnetRoot"]!.GetValue<string>();
        Assert.Equal(expectedRoot, root);
        var contents = plan["contents"]!.GetValue<string>();
        Assert.Contains(root, contents);
        Assert.DoesNotContain(contents.Split('\n'), l => !l.TrimStart().StartsWith('#') && l.Contains("ABL_", StringComparison.Ordinal));
        Assert.DoesNotContain("s3cret", contents);
        Assert.DoesNotContain("s3cret", stdout + stderr);
        Assert.Contains("ABL_DESKTOP_TOKEN", stderr); // the warning names what stays behind, never its value

        // The unit's own words (eng-test L-1, eng-security MEDIUM-1): ExecStart begins with
        // `env -i` and carries every variable the daemon gets, so running exactly those words
        // is the AC-23 shape ("env -i HOME=… plus only the unit's environment").
        var execStart = plan["execStart"]!.AsArray().Select(a => a!.GetValue<string>()).ToList();
        Assert.Equal(["/usr/bin/env", "-i", $"HOME={home}"], execStart[..3]);
        Assert.Contains($"DOTNET_ROOT={root}", execStart);
        Assert.Equal(["daemon", "run", "--log-file"], execStart[^4..^1]);
        if (OperatingSystem.IsMacOS())
        {
            Assert.Contains(string.Join('\n', execStart.Select(w => $"    <string>{System.Security.SecurityElement.Escape(w)}</string>")), contents);
        }
        else
        {
            var line = contents.Split('\n').Single(l => l.StartsWith("ExecStart=", StringComparison.Ordinal));
            Assert.StartsWith("ExecStart=/usr/bin/env -i ", line);
            Assert.All(execStart, word => Assert.Contains(word, line));
        }
        var env = new ProcessStartInfo(execStart[0]) { RedirectStandardOutput = true, RedirectStandardError = true };
        foreach (var arg in execStart[1..^4].Append("--version"))
        {
            env.ArgumentList.Add(arg);
        }

        using var version = Process.Start(env)!;
        var output = await version.StandardOutput.ReadToEndAsync();
        var errors = await version.StandardError.ReadToEndAsync();
        await version.WaitForExitAsync().WaitAsync(TimeSpan.FromSeconds(30));
        Assert.True(version.ExitCode == 0, errors);
        Assert.Equal($"abl {AblVersion.Current}\n", output);
    }

    private async Task<JsonNode?> TryStatusAsync()
    {
        try
        {
            using var http = new HttpClient { Timeout = TimeSpan.FromSeconds(2) };
            using var response = await http.PostAsync($"http://127.0.0.1:{_port}/api/ops/daemon_status", Json([]));
            return response.IsSuccessStatusCode ? JsonNode.Parse(await response.Content.ReadAsStringAsync()) : null;
        }
        catch (Exception ex) when (ex is HttpRequestException or TaskCanceledException)
        {
            return null;
        }
    }
}
