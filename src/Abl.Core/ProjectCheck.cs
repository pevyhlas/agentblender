using System.Text;
using System.Text.Json;
using Abl.Core.Workers;

namespace Abl.Core;

public sealed record ProjectReport(string Tool, string Package, string Revision, string[] Capabilities,
    string? WorkerManifestDigest, bool Pass, string[] Problems);

/// <summary>Compare the executing installation with a project's requirements without connecting to a worker.</summary>
public static class ProjectCheck
{
    public const int MaxBytes = 16 * 1024;
    public const string Example = """{"version":1,"tool":"abl","requires":["recipe.study","scene.assemblies","delivery.handoff"]}""";
    public static string[] Capabilities => ["project.check", "recipe.study", "scene.assemblies", "delivery.handoff", "study.review", "study.shot", "study.track", "study.animation", "delivery.sequence"];

    internal static bool IsRevision(string value) =>
        value.Length == 40 && value.All(c => char.IsAsciiDigit(c) || c is >= 'a' and <= 'f');

    public static string? ManifestDigest(string packageDirectory)
    {
        try { return WorkerManifest.Read(packageDirectory)?.Digest(); }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or InvalidDataException)
        {
            return null;
        }
    }

    public static ProjectReport Run(JsonElement request)
    {
        if (request.ValueKind != JsonValueKind.Object)
            throw Bad();
        return Parse(Encoding.UTF8.GetBytes(request.GetRawText()));
    }

    public static ProjectReport Parse(ReadOnlyMemory<byte> bytes)
    {
        if (bytes.Length > MaxBytes) throw Bad();
        try
        {
            using var json = JsonDocument.Parse(bytes, new JsonDocumentOptions { MaxDepth = 4, AllowDuplicateProperties = false });
            return Compare(json.RootElement, AblVersion.Current, AblVersion.Revision, ManifestDigest(AppContext.BaseDirectory));
        }
        catch (Exception ex) when (ex is JsonException or InvalidOperationException or FormatException or KeyNotFoundException)
        {
            throw Bad();
        }
    }

    internal static ProjectReport Compare(JsonElement request, string package, string revision, string? manifest)
    {
        if (request.ValueKind != JsonValueKind.Object ||
            request.EnumerateObject().Any(p => p.Name is not ("version" or "tool" or "package" or "revision" or "requires")) ||
            request.GetProperty("version").GetInt32() != 1 || request.GetProperty("tool").GetString() != "abl")
            throw Bad();

        static string Name(JsonElement field) =>
            field.GetString() is { Length: > 0 and <= 80 } s &&
            s.All(c => char.IsAsciiLetterOrDigit(c) || c is '.' or '-' or '_') ? s : throw Bad();

        var problems = new List<string>();
        if (request.TryGetProperty("package", out var version) && Name(version) != package)
            problems.Add($"Use package {version.GetString()} (found {package}).");
        if (request.TryGetProperty("revision", out var pin))
        {
            var expected = Name(pin);
            if (!IsRevision(expected)) throw Bad();
            if (expected != revision) problems.Add($"Use a build of {expected} (found {revision}).");
        }
        var available = Capabilities;
        if (request.TryGetProperty("requires", out var requires))
        {
            if (requires.GetArrayLength() > 32) throw Bad();
            var seen = new HashSet<string>(StringComparer.Ordinal);
            foreach (var value in requires.EnumerateArray())
            {
                var name = Name(value);
                if (!seen.Add(name)) throw Bad();
                if (!available.Contains(name)) problems.Add($"Use a build supporting {name}.");
            }
        }
        return new("abl", package, revision, available, manifest, problems.Count == 0, [.. problems]);
    }

    private static AblException Bad() => new("bad_request",
        "Expected project requirements v1 for abl (16 KiB, optional package, lowercase 40-hex revision and up to 32 distinct capabilities).",
        hint: "See abl recipe guide project.");
}
