# Roadmap

This is the single plan for this repository: all current and future work, and the handoff for resuming it. Campaigns are sections below, and their items interleave in **Sequence**. "Resume the roadmap" means continue from **Status**.

## Status

Pi 1.8.0 is prepared on `work/pi-codex-api` for `usr`'s direct-API
`pi-codex-api` launcher. The Linux x86_64 lock, repeat build, extracted runtime,
provider checks, and real-SDK launcher fixtures pass locally. The existing
release and `usr` pin remain active until all native targets qualify.

Resume by running **prepare locks** on that branch with authenticated GitHub
Actions access. Review and commit its macOS ARM64 and Linux ARM64 lock artifacts,
and compare the Linux x86_64 artifact with the locally prepared lock. Integrate
the complete inputs into `main`, wait for green CI, then run **release** with
`profile=headless-usr` and `publish=false`. Verify the candidate archives with
the applicable `usr` offline probes, run **release** with `publish=true`, and
independently verify the published assets before updating `usr`'s pin and version
surfaces. Do not activate a partial runtime update.

The Intercom transport is retired: its packages, companion archives, tailnet patches and verification harness are deleted, and `usr` coordination runs on agent mail. The remaining work is build reproducibility and measurement, tracked as PIB-5, PIB-6 and PIB-8 in [TODO.md](../TODO.md).
