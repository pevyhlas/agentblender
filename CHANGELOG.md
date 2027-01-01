# Changelog

## Unreleased

Experimental.14 adds [animated scenes](docs/agent-guide.md#animated-scenes)
and verified delivery of camera windows. The worker, protocol and individual
generation format are unchanged.

Experimental.8–.10: [camera shots](docs/agent-guide.md#camera-shots)
add named poses, ordered review sequences and linear or eased movement.
Ordinary scene and relief studies retain their revisions. The camera
recipe is embedded separately from the six unchanged worker modules.

Experimental.7 adds opt-in [study review](docs/agent-guide.md#review-a-study)
with variant keys, detached draft copies and verified selection pins.
Existing study digests, worker files and delivery inventories stay unchanged.

Experimental.6 adds `abl project check`, source revision and capability
discovery, and a verified delivery handoff. See `abl recipe guide project`.
Plain version output, worker sources and the generation format stay unchanged.

Compose reusable object assemblies. Inspect property impact after per-instance
edits with `abl recipe guide assembly`. Requests without assemblies or instances
keep their existing revisions. The worker and replay format are unchanged.

## 1.0.0-experimental.3 — 2026-12-31

Share geometry, finishes and studios across scene studies. Inspect variant
impact before rendering. Run `abl recipe guide library` for an offline example.
Existing experimental.2 studies without a library retain their revisions.

## 1.0.0-experimental.2

Compose procedural scenes using named geometry, finishes, groups and relative placements.
Edit individual objects per variant, compare one sheet and freeze the selected scene.
Opt-in local CPU draft reuse reports hits separately. Delivery and replay always run fresh.
Existing worker modules and the protocol are unchanged.
Use manual daemon startup on Linux x64 with Cycles CPU. Service installation remains unqualified.

**Upgrading from experimental.1:** Study revisions now include the expanded settings.
For a saved relief choice, remove `select` and `expected`, render the comparison
again, inspect the sheet and select with its new revision. Existing frozen bundles
and completed deliveries do not need rewriting.

## 1.0.0-experimental.1 — 2026-12-31

`recipe_study` compares named relief variants in a private session, freezes
the chosen settings and verifies an optional still delivery. The existing worker
protocol and bundle format remain unchanged. The MCP host uses SDK 2.5.0 with
three optional Skills. Use `abl recipe guide` for offline guidance.

Session, scene execution/preview, trajectory freeze, final render and batch CLI
responses support `--json`. Batches include ordered variant timings and grid positions.
[Production studies](docs/recipes/production-studies.md) add studio presets,
transparent icon sheets and opt-in cost, recovery and repeatability summaries.

The [source recipes](docs/recipes/README.md) include self-contained operations
for procedural relief and stylized shading. They run in a fresh Blender session.
Previews, finals, batches and still deliveries accept rectangular dimensions.
Local Cycles jobs can write EXR data passes alongside the PNG. Heavy jobs can
use isolated finals, batch worker recycling and explicit render deadlines.

First public release of AgentBlender under the MIT License. The repository starts from a
fresh history; earlier development history is not published. Lifecycle: experimental. The
public surface and storage, bundle and delivery formats may change during preview, with no
migration promise.

Included: warm headless Blender workers with per-agent session isolation, the checkpoint
tree with frozen trajectories and deterministic replay, git-portable trajectory bundles,
an optional remote desktop GPU render tier, single-still consumer delivery, structured scene
inspection, opt-in OpenTelemetry, and the loopback Host/Origin guard. Agents set it up
themselves: the `agentblender` .NET tool package (`abl`), `abl setup`, `abl daemon
start|stop|status|logs`, user services, `abl doctor`, `abl mcp config` and a strict per-user
configuration file. An Apple silicon Mac runs as a standalone local host with Cycles on Metal,
and GPU requests report the device they used or fail with `gpu_unavailable`; the macOS
qualification is still open.

Project: CI runs on fresh GitHub-hosted runners for every pull request and every push to
main, read-only, without secrets and with every action pinned by commit SHA
(`scripts/check-ci-policy.sh` checks this); the real-Blender lane stays advisory; after it stays
green on main, the maintainer decides whether it becomes a required check, and the real-Blender tests that need a GPU run by hand on GPU hardware. The tool package declares the MIT license and the project URL and carries the
notices of the third-party assemblies it bundles. A contributing guide, security policy, code
of conduct and issue and pull-request templates describe how to take part.

### Fixed since the initial public source

- Delivery receipts and hash-bound snapshots now preserve the producing Blender support policy
  and effective unsupported-version option. Offline verify/list check the recorded historical
  policy and the whole generation; old generations without policy remain unknown.
- Vendored Product-Kit moves to 1.2.0 with dependency-aware planning and same-PR completion
  guidance; project policy, acceptance gates and reviewer definitions are preserved.
- Logs are opened and rotated through validated directory/file descriptors. Unsafe existing
  logs (wide permissions, links, special files or allow ACLs) are refused without repair.
  Every tail path uses the same private-file rule and a captured, bounded read window;
  startup keeps its original error when a tail is refused. Partial redirection restores
  original descriptors. Replacement-creation failure preserves rotated bytes in `.1`.
- Path trust now reads owner UIDs without chmod side effects and shares owner, mode, file-kind
  and ACL facts across setup, discovery, runtime, delivery aliases and daemon store checks.
  Config/token files must be regular; macOS allow ACLs refuse private-path guarantees.
- State directories now require a real user-owned 0700 final directory, with trailing-slash
  symlinks refused and unsafe existing directories left unchanged. Runtime fallback uses the
  same state-path resolver. macOS qualification remains open.
- Startup and service installation validate state before writing beneath it. Config inspection
  failures stay structured, and log ACL refusals explain the actual cause and remedy.
- Public onboarding now has a concise README, a complete usage reference and an explicit
  release-readiness checklist. Reference SDK: 10.0.113 (was 10.0.112); install the new patch
  before building a reference release bundle. No package version or storage-format change.
- Product-Kit is upgraded to public 1.1.1, including installer/helper fixes, manifest integrity,
  the retrospective ignore rule and full upstream/Spec Kit MIT notices.
- CI rejects common credential signatures, non-example home paths and tracked runtime/secret
  files, and checks public-entry documentation links. This redacting regression guard is not
  a comprehensive secret/PII audit; independent review remains required.
- A worker spawn prewarms EEVEE with one sample instead of the scene's default 64; the other
  samples warmed nothing and cost about 17 seconds per spawn on a GPU-less host. The prewarm
  restores the render settings it overrides even when its render fails.
- The ownership proof for the configuration, token file and runtime directory no longer fails
  on a read-only file system (such as the sealed macOS system volume): it reads the owner uid
  there instead.
- `abl daemon stop` no longer signals the process group or process tree it runs in. Run from
  inside the daemon (a script one of its workers starts), `stop --force` used to kill its own
  process group, itself and anything sharing that group included; it now refuses with
  `daemon.workers` and signals nothing. The signal primitive also refuses a real signal to the
  caller's own process group.
- CI: `scripts/release-bundle.sh` passes shellcheck; the test steps have their own timeouts,
  abort and name a test that runs over 10 minutes and print their log on every outcome.

### Upgrading

Use the [public prereleases](https://github.com/pevyhlas/agentblender/releases) or build
from source. The receipt-v2 policy extension requires a current verifier: older strict
readers reject new `blenderPolicy` fields. Existing generations are not rewritten; both policy
fields absent remain valid with unknown historical policy. See the [still contract](docs/still-delivery.md#producing-blender-policy).
