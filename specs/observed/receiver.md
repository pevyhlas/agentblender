# Still receiver observations

| Date | Fact | Source | Used by |
|------|------|--------|---------|
| 2027-01-01 | Public AGD experimental.14 CLI and MCP accepted 64×64 and 96×48 provided-artifact v1 stills, matched independent RGBA digests and refused altered bytes with `ARTIFACT_CONTENT_MISMATCH`. Linux x64, Blender 5.2.1 Cycles CPU. | `PublicStillOutputPassesPinnedCliAndMcpReceiverAndIndependentSamples`, [package pins and steps](../../docs/still-delivery.md#receiver-qualification) | P1.B-25, R-08 |
| 2026-12-28 | The development AGD CLI verified a 96×64 Cycles still from the stylized recipe on macOS arm64. Linux x64 `pixels import` created a layer with a matching source RGBA digest. This is a development smoke test, separate from the pinned 0.3.0 qualification. | AGD 915c271, Blender 5.2.1, `abl delivery export` with `--width 96 --height 64 --engine cycles_cpu --samples 2`, `agd assets verify`, `agd pixels import` | 010 rectangular delivery |
| 2026-10-10 | AGD 0.3.0 CLI and MCP accepted the provided-artifact v1 still payload through `agd assets preflight` and `agd assets verify` | [Historical receiver pins](https://github.com/pevyhlas/agentblender/blob/b408e5b703c13dee7594ee6966588327cc78a682/docs/still-delivery.md#receiver-qualification) | P1 delivery, R-08 |
