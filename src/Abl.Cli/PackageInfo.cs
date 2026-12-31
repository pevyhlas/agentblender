using System.Text.Json.Nodes;
using Abl.Core;
using Abl.Core.Config;

namespace Abl.Cli;

/// <summary>
/// <c>abl --version --json</c> (008 FR-014): what this package is. The release bundle's
/// <c>provenance.json</c> takes the supported Blender line and the packaged worker digest from
/// the installed package through it, so the record describes what was installed.
/// </summary>
public static class PackageInfo
{
    public static JsonObject ToJson(string packageDirectory)
    {
        return new JsonObject
        {
            ["tool"] = "abl",
            ["version"] = AblVersion.Current,
            ["revision"] = AblVersion.Revision,
            ["capabilities"] = System.Text.Json.JsonSerializer.SerializeToNode(ProjectCheck.Capabilities),
            ["supportedBlender"] = new JsonObject
            {
                ["line"] = SupportedBlender.Line,
                ["reference"] = SupportedBlender.Reference.ToString(),
            },
            ["worker"] = new JsonObject { ["manifestDigest"] = ProjectCheck.ManifestDigest(packageDirectory) },
        };
    }
}
