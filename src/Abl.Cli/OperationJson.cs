using System.Text.Json.Nodes;

namespace Abl.Cli;

// Keep path-based render responses and full checkpoint IDs. Never load an image for JSON.
internal static class OperationJson
{
    internal static bool Supports(string op) => op is "session_open" or "session_list" or
        "session_close" or "scene_exec" or "scene_preview" or "trajectory_freeze" or
        "render_final" or "batch_run" or "recipe_study";

    internal static int Write(JsonObject payload, bool success, TextWriter output, TextWriter error)
    {
        (success ? output : error).WriteLine(payload.ToJsonString());
        return success ? 0 : 1;
    }
}
