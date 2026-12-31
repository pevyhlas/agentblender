using System.Reflection;

namespace Abl.Core;

/// <summary>
/// The AgentBlender version (the informational version without build metadata). Every
/// assembly shares it (<c>Directory.Build.props</c>), so the CLI, the daemon record,
/// <c>/healthz</c> and <c>daemon_status</c> report one value.
/// </summary>
public static class AblVersion
{
    private static readonly string[] Parts =
        (typeof(AblVersion).Assembly.GetCustomAttribute<AssemblyInformationalVersionAttribute>()?.InformationalVersion
            ?? "0.0.0").Split('+', 2);

    public static string Current => Parts[0];
    public static string Revision => Parts.Length == 2 && ProjectCheck.IsRevision(Parts[1]) ? Parts[1] : "unknown";
}
