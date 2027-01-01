using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Text.Json.Serialization;
using System.Text.RegularExpressions;
using Abl.Core.Delivery;
using Abl.Core.Rendering;
using Abl.Core.Sessions;

namespace Abl.Core.Trajectories;

public sealed record StudyVariant(string Key, string? Material = null, string View = "icon",
    string Lighting = "soft", string? Profile = null, PartEdit[]? Edits = null,
    [property: JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] string? Studio = null);
public sealed record StudyRender(string Engine = "cycles_cpu", int Seed = 7, int Samples = 8, int Res = 256);
public sealed record StudyRequest(string Study, string Recipe, string Style, StudyVariant[] Variants,
    StudyRender Render, string? Select = null, string? Expected = null, bool DryRun = false, int Version = 1,
    Composition? Scene = null, bool Reuse = false,
    [property: JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] AppearanceLibrary? Library = null,
    [property: JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingDefault)] bool Review = false,
    [property: JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] CameraShot? Shot = null,
    [property: JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingDefault)] bool DeliverSequence = false);
public sealed record StudyRow(string Target, int Row, int Column, StudyVariant Settings, string[] Deviations,
    [property: JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] CameraSample? Camera = null);
public sealed record StudyProgress(string[] Completed, string Artifact, string? LastCheckpoint, string Output);
public sealed record StudyResult(string Revision, string RecipeVersion, StudyRender Render, StudyRow[] Index,
    string? Selection, string? Artifact = null, string? Checkpoint = null, BatchResult? Batch = null,
    DeliveryExportResult? Delivery = null, DeliveryVerifyResult? Verification = null,
    [property: JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] Dictionary<string, int[]>? Impact = null,
    [property: JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] StudyReview? Review = null)
{
    public string Evidence => Review?.Kind == "verifiedWindow" ?
        "Verified a delivery generation for every frame in the window. Framing and artistic fit require review." :
        Artifact == null ? "missing: dry run" : Index[0].Settings.Material == null ?
        "Checked before rendering: part names, transforms, shader inputs, orthographic scale, camera and light position, light energy and size. Relief profile inapplicable. Framing and artistic fit require review." :
        "Checked before rendering: orthographic scale, camera and light position, light energy and size, finish inputs and relief thickness. Standard sRGB. Silhouette and artistic fit require review.";
}

/// <summary>One project-owned request; no daemon selection state or mutable recipe search path.</summary>
public static partial class RecipeStudy
{
    public const int MaxBytes = 16384;
    // Two 48-byte keys, separator, 64 hex digits and compact select/expected/dryRun fields.
    private const int ChoiceReserve = 208;
    public const string Example = """
        {"version":1,"study":"shield","recipe":"relief","style":"inventory","variants":[{"key":"warm","material":"brass"},{"key":"cool","material":"slate"},{"key":"matte","material":"clay"}],"render":{"engine":"cycles_cpu","seed":7,"samples":8,"res":256}}
        """;
    public static readonly IReadOnlyDictionary<string, string> Guide = new Dictionary<string, string>
    {
        ["abl-shot"] = "Sample a camera move over a scene. Try dryRun:true on recipe_study with " + ShotExample +
            " Animate with shot.tracks={\"tower\":[{\"frame\":0},{\"frame\":4,\"rotation\":[0,0,90]}]} and shot.lights=[{\"frame\":3,\"lighting\":\"raking\"}]. Use at, rotation, scale, visible and material on complete keys. To deliver a window use review:true, explicit window, deliverSequence:true, expected revision and out instead of select. Check review.kind=verifiedWindow and retain all generations." +
            " Use one variant with lighting and no view or studio. Aim is [0,0,0.2]; coordinates -10..10, y <= -0.25, scale 0.1..20. Choose 2..96 frames, linear, smoothstep, easeIn or easeOut, fps 1..60 dividing 48000. Add up to 16 interior keys like shot.via=[{\"frame\":2,\"pose\":\"left\"}]. " +
            "Set shot.window={\"start\":0,\"count\":12} for a longer track; 1..12 samples per window. Inspect index[].camera at absolute frame/fps. With review:true combine draft review.sequence frames only for matching review.track.sha256 and fps, identical overlap pins and no gaps. Keep review folders with the sequences. Select each needed frame with its exact target and that window's expected revision; verify delivery and retain each generation before production.",
        ["abl-review"] = "Review variants across studies. Set review:true inside the recipe_study request. Dry runs plan subjects only. Keep review.subjects and review.captures with the returned revision. Copy the review subdirectory beside each sheet into separate before and after roots. Compare by subject.size.theme.state, never file order. Review copies are drafts. For a selection use select and expected, then out. Require verification.pass; selected capture paths start at the generation root. Retain the generation and verify pixels independently.",
        ["abl-project"] = "Check project requirements and hand off a verified still. Compare the serving host via project_check with request " + ProjectCheck.Example +
            ". Add package and revision from trusted project pins. Check the local CLI separately with abl project check --request FILE --json. Stop on pass:false. Run doctor for worker health. After selection, delivery_verify on the completed generation returns handoff only on pass. Resolve its descriptor and file relative to the generation. Verify the descriptor and decoded samples with the receiver, then use the exact sha256 for a detached link. Retain the whole generation.",
        ["abl-assembly"] = "Place reusable groups of parts in a scene. For recipe_study set request.dryRun to true in this request: " + AssemblyExample +
            " Target instance.part (48 characters total). Edit at in local coordinates. Read impact[\"assemblies.beacon.objects.lamp.at\"] for the rows using the default offset across all copies. Limit 32 parts in definitions and 32 after expansion. Compare again after any edit before selecting.",
        ["abl-library"] = "Reuse project materials, geometry and studio presets across scene studies. For recipe_study set request.dryRun to true in this inline request: " + LibraryExample +
            " Read impact by case-sensitive key, e.g. materials.jade. Values are zero-based positions in index; read index[i].target. An empty list means unused. Omit view and lighting when using studio. Resolve duplicate names in the project; never shadow. After a library edit, compare again, then select with the new revision. Require verification.pass on delivery.",
        ["abl-study"] = "Compare relief finishes with recipe_study. Send request: " + Example +
            " Use dryRun:true to inspect settings. Choose 1..12 variants; material brass/clay/slate/plain, view icon/study/raised, lighting soft/raking/broad, profile rounded/cut/low. Use 32..512 px, 1..64 samples, up to 67108864 pixel samples. Stop when one target has a clear silhouette at the intended size and fits the set.",
        ["abl-select"] = "Keep the original request in the project. Set select to a target such as shield.cool and expected to the returned revision. Run recipe_study again. Review any preset deviations. A stale revision requires a new comparison. Compose named primitives with recipe scene. Set reuse:true for local CPU draft sheets. " + SceneExample,
        ["abl-deliver"] = "Call recipe_study with the selected request and a separate out directory. Retain the completed generation including replay-source. Check verification.pass. Receiver decoding and visual approval remain separate."
    };

    private static readonly JsonSerializerOptions Strict = new()
    {
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase,
        UnmappedMemberHandling = JsonUnmappedMemberHandling.Disallow,
        AllowDuplicateProperties = false,
        RespectNullableAnnotations = true,
        RespectRequiredConstructorParameters = true,
        MaxDepth = 8,
    };

    [GeneratedRegex(@"\A[A-Za-z_][A-Za-z0-9_-]{0,47}\z")]
    private static partial Regex Key();

    private static readonly string Source = Fragments("relief", "presets", "studio", "tile", "study_evidence");
    private static string Fragments(params string[] names) => string.Join("\n\n",
        names.Select(name =>
        {
            using var reader = new StreamReader(typeof(RecipeStudy).Assembly.GetManifestResourceStream($"Recipe.{name}.py")!);
            return reader.ReadToEnd().ReplaceLineEndings("\n");
        }));

    private static string Digest(string value) => Convert.ToHexStringLower(SHA256.HashData(Encoding.UTF8.GetBytes(value)));
    private static AblException Invalid(string message) => new("bad_request", message);

    public static StudyRequest Parse(string json)
    {
        if (json.Length > MaxBytes || Encoding.UTF8.GetByteCount(json) > MaxBytes)
            throw Invalid("study exceeds 16 KiB");
        try
        {
            var study = JsonSerializer.Deserialize<StudyRequest>(json, Strict) ?? throw Invalid("expected a study object");
            if (study.Shot != null || study.Variants.Any(v => v?.Studio != null))
            {
                using var doc = JsonDocument.Parse(json);
                var i = 0;
                foreach (var row in doc.RootElement.GetProperty("variants").EnumerateArray())
                {
                    if (study.Shot != null && row.ValueKind == JsonValueKind.Object &&
                        (row.TryGetProperty("view", out _) || row.TryGetProperty("studio", out _)))
                        throw Invalid($"variants[{i}]: shot controls the camera; omit view and studio");
                    if (row.ValueKind == JsonValueKind.Object && row.TryGetProperty("studio", out var studio) &&
                        studio.ValueKind == JsonValueKind.String && (row.TryGetProperty("view", out _) || row.TryGetProperty("lighting", out _)))
                        throw Invalid($"variants[{i}]: use studio alone or view and lighting");
                    i++;
                }
            }
            if (study.Select == null && Encoding.UTF8.GetByteCount(json) > MaxBytes - ChoiceReserve)
            {
                var comparison = JsonNode.Parse(json)!.AsObject();
                comparison.Remove("dryRun");
                comparison.Remove("expected");
                comparison.Remove("select");
                comparison.Remove("deliverSequence");
                if (Encoding.UTF8.GetByteCount(comparison.ToJsonString()) > MaxBytes - ChoiceReserve)
                    throw Invalid($"comparison exceeds {MaxBytes - ChoiceReserve} compact bytes; reduce variants to leave room for selection");
            }
            return study;
        }
        catch (JsonException ex)
        {
            if (ex.Path == "$.shot" || ex.Path?.StartsWith("$.shot.", StringComparison.Ordinal) == true)
                throw Invalid($"{ex.Path}: expected shot poses, from, to, count, fps and optional curve, via, window, tracks or lights. Omit view and studio. See abl recipe guide shot.");
            throw Invalid($"{ex.Path}: invalid study input. Scene variants use key, studio or view and lighting, and edits; relief variants use key, material, view, lighting and profile. Library finishes support linear RGB color, metallic and roughness only.");
        }
    }

    public static StudyResult Plan(StudyRequest request) => Plan(request, out _);

    private static StudyResult Plan(StudyRequest request, out Composition? effective)
    {
        if (request.Version != 1 || request.Recipe != (request.Scene == null ? "relief" : "scene") ||
            request.Style != "inventory" || !Key().IsMatch(request.Study))
            throw Invalid("expected version 1, recipe relief or scene with scene data, style inventory and a simple study key");
        var original = request;
        if (request.DeliverSequence && (request.Select != null || !request.Review || request.Expected == null ||
            request.Shot?.Window == null))
            throw Invalid("deliverSequence requires review:true, shot.window and expected without select");
        request = ExpandShot(request, out var samples);
        var scene = Merge(request.Scene, request.Library);
        if (scene != null)
        {
            ValidateTables(scene);
            scene = Expand(scene, request.Library?.Assemblies);
            Resolve(scene, []);
            if (samples != null) Animate(scene, request.Shot!, original.Variants[0], request.Variants, samples);
        }
        effective = scene;
        if (request.Reuse && (request.Scene == null || request.Render.Engine != "cycles_cpu"))
            throw Invalid("reuse requires a CPU composition");
        var r = request.Render;
        if (request.Variants.Length is < 1 or > 12 || r.Engine is not ("cycles_cpu" or "cycles_gpu") ||
            r.Samples is < 1 or > 64 || r.Res is < 32 or > 512 ||
            (long)r.Samples * r.Res * r.Res * request.Variants.Length > 67108864)
            throw Invalid("expected 1..12 variants, cycles_cpu or cycles_gpu, 32..512 px, 1..64 samples, <=67108864 total pixel samples");
        RenderPlan.Create(r.Res, null, null, r.Engine, r.Samples, r.Seed);
        var seen = new HashSet<string>(StringComparer.Ordinal);
        var index = request.Variants.Select((v, i) =>
        {
            if (v is null || !Key().IsMatch(v.Key) || !seen.Add(v.Key)) throw Invalid($"variants[{i}]: expected a unique key");
            if (v.Studio != null)
            {
                if (v.View != "icon" || v.Lighting != "soft" ||
                    request.Library?.Studios?.GetValueOrDefault(v.Studio) is not { } studio)
                    throw Invalid($"variants[{i}].studio: use one library studio without view or lighting");
                v = v with { View = studio.View, Lighting = studio.Lighting };
            }
            if (scene != null)
            {
                if (v.Material != null || v.Profile != null) throw Invalid($"variants[{i}]: scene variants use edits, view and lighting");
                Resolve(scene, v.Edits ?? [], $"variants[{i}]");
            }
            else if (v.Edits != null)
                throw Invalid($"variants[{i}].edits: remove this field; object edits require recipe scene");
            else if (v.Material is not ("brass" or "clay" or "slate" or "plain"))
                throw Invalid($"variants[{i}].material: brass, clay, slate or plain");
            if (v.View is not ("study" or "icon" or "raised")) throw Invalid($"variants[{i}].view: study, icon or raised");
            if (v.Lighting is not ("soft" or "raking" or "broad")) throw Invalid($"variants[{i}].lighting: soft, raking or broad");
            if (request.Scene == null) v = v with { Profile = v.Profile ?? "rounded" };
            if (v.Profile is not (null or "rounded" or "cut" or "low")) throw Invalid($"variants[{i}].profile: rounded, cut or low");
            List<string> deviations = [];
            if (v.View != "icon" || samples != null) deviations.Add("view");
            if (v.Lighting != "soft") deviations.Add("lighting");
            if (v.Profile is not (null or "rounded")) deviations.Add("profile");
            if (v.Material == "plain") deviations.Add("material");
            return new StudyRow($"{request.Study}.{v.Key}", i / 3, i % 3,
                samples == null ? v : v with { View = "shot" }, [.. deviations], samples?[i]);
        }).ToArray();
        var version = Digest(RecipeSource(request));
        var bound = request with { Variants = index.Select(row => row.Settings).ToArray(), Select = null, Expected = null, DryRun = false, Reuse = false, Review = false, DeliverSequence = false };
        if (request.Shot is { Tracks: not null } or { Lights: not null }) bound = bound with { Variants = original.Variants };
        var revision = Digest(version + JsonSerializer.Serialize(bound, Strict));
        if (request.Select != null && !index.Any(row => row.Target == request.Select)) throw Invalid("unknown selection target");
        if (request.Select != null && request.Expected == null || request.Expected != null && request.Expected != revision)
            throw Invalid("missing or stale study revision; inspect the sheet again");
        var review = request.Review ? StudyReview.Plan(request, revision) : null;
        if (review != null && original.Shot is { Window: { } window } shot)
        {
            var full = bound with { Variants = original.Variants, Shot = shot with { Window = null } };
            var digest = Digest("track.v1:" + version + JsonSerializer.Serialize(full, Strict));
            review = review with { Track = new(digest, shot.Count, window.Start, window.Count) };
        }
        return new(revision, version, r, index, request.Select,
            Impact: request.Library == null ? null : Dependencies(request.Library, scene!, index, request.Shot),
            Review: review);
    }

    private static string RecipeSource(StudyRequest request) =>
        request.Shot != null ? CameraSource : request.Scene == null ? Source : CompositionSource;

    private static JsonObject Parameters(StudyRow row) => new()
    {
        ["material"] = row.Settings.Material,
        ["view"] = row.Settings.View,
        ["lighting"] = row.Settings.Lighting,
        ["profile"] = row.Settings.Profile
    };

    public static async Task<StudyResult> RunAsync(StudyRequest request, string? output, SessionService sessions,
        TrajectoryService trajectories, DeliveryService delivery, CancellationToken ct, Func<StudyProgress, Task>? progress = null)
    {
        var plan = Plan(request, out var scene);
        JsonObject Bind(StudyRow item)
        {
            if (scene == null) return Parameters(item);
            JsonObject data = new()
            {
                ["view"] = item.Camera == null ? item.Settings.View : "study",
                ["lighting"] = item.Settings.Lighting,
                ["parts"] = AnimatedParts(scene, item)
            };
            if (item.Camera != null) data["pose"] = JsonSerializer.SerializeToNode(item.Camera.Pose, Strict);
            return data;
        }
        if (request.DeliverSequence)
        {
            if (string.IsNullOrWhiteSpace(output)) throw Invalid("deliverSequence requires out");
            if (request.DryRun) return plan;
            return await DeliverWindow(plan, output, target => RunAsync(request with
                { DeliverSequence = false, Select = target }, output, sessions, trajectories, delivery, ct), ct, progress);
        }
        if (output != null && (string.IsNullOrWhiteSpace(output) || plan.Selection == null))
            throw Invalid("out requires a selected study and a directory");
        if (request.DryRun) return plan;
        var row = plan.Selection == null ? plan.Index[0] : plan.Index.Single(x => x.Target == plan.Selection);
        var session = await sessions.OpenAsync("recipe-study", ct);
        var name = $"study-{Guid.NewGuid():N}";
        var r = plan.Render;
        var completed = 0;
        string? directory = null;
        string? generation = null;
        try
        {
            try
            {
                var execution = await sessions.ExecAsync(session.Id, RecipeSource(request), Bind(row), ct);
                plan = plan with { Checkpoint = execution.Checkpoint };
                trajectories.Freeze(session.Id, name, null, null);
                plan = plan with { Artifact = name };
            }
            finally { await sessions.CloseAsync(session.Id); }
            if (plan.Selection == null)
            {
                var batch = await trajectories.BatchAsync(name, plan.Index.Select(Bind).ToArray(),
                    r.Res, 3, r.Engine, ct, samples: r.Samples, seed: r.Seed, progress: n =>
                    {
                        completed = n;
                        return progress?.Invoke(new(plan.Index.Take(n).Select(x => x.Target).ToArray(),
                            name, plan.Checkpoint, directory!)) ?? Task.CompletedTask;
                    },
                    outputDirectory: dir => directory = dir, reuseComposition: request.Reuse);
                return plan with { Batch = batch, Review = plan.Review?.Drafts(batch, ct) };
            }
            if (output == null) return plan.Review == null ? plan : plan with { Review = plan.Review with { Kind = "frozen" } };
            // No overlay: the digest in the bundle belongs to the actual selected variant.
            var result = await delivery.ExportAsync(name, output, [], r.Engine, r.Res, r.Samples, r.Seed, 1, ct);
            generation = Path.GetDirectoryName(result.PayloadDir)!;
            var verification = DeliveryPayload.Verify(generation);
            if (!verification.Pass) throw new AblException("verification_failed", "Published generation failed verification; do not adopt.");
            return plan with { Delivery = result, Verification = verification, Review = plan.Review?.Delivered(verification) };
        }
        catch (Exception ex) when (ex is AblException or OperationCanceledException or IOException or UnauthorizedAccessException)
        {
            var error = ex as AblException;
            var keys = string.Join(", ", plan.Index.Take(completed).Select(x => x.Target));
            var hint = error?.Kind == "gpu_unavailable" ? GpuGuard.StudyHint : error?.Hint;
            throw new AblException(error?.Kind ?? (ex is OperationCanceledException ? "cancelled" : "io_error"),
                error?.Message ?? "study interrupted", $"completed {completed}: {keys}; artifact {plan.Artifact ?? "none"}; output {generation ?? directory ?? "none"}. {hint}",
                error?.LastCheckpoint ?? plan.Checkpoint ?? session.Head);
        }
    }
}
