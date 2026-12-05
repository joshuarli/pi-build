# Roadmap

This is the single plan for this repository: all current and future work, and the handoff for resuming it. Campaigns are sections below, and their items interleave in **Sequence**. "Resume the roadmap" means continue from **Status**.

## Status

Pi 1.8.0 is on `main` for `usr`'s direct-API `pi-codex-api` launcher, with
production locks for all three native targets. The Linux x86_64 lock, repeat
build, extracted runtime, provider checks, and real-SDK launcher fixtures pass
locally. The existing release and `usr` pin remain active until all native
targets qualify.

**prepare locks** produced byte-identical locks for every target. They differed
from the local x86_64 lock only in resolving `standardwebhooks` 1.4.2, a
bundled-crypto release published hours earlier, so every target keeps the
validated 1.4.1 lock. Resume by running **release** with
`profile=headless-usr` and `publish=false`. Verify the candidate archives with
the applicable `usr` offline probes, run **release** with `publish=true`, and
independently verify the published assets before updating `usr`'s pin and version
surfaces. Do not activate a partial runtime update.

The build now patches Pi's codemode executor so scripts run only the models that `codemode.admittedModels` in the global agent settings admits; with no setting they run none (see the [README](../README.md#codemode-model-admission)). It is verified with `make repro verify` for `headless-usr` on macOS ARM64 only. The Linux targets qualify through the **release** run above, and the release candidate must include this change. Before `usr` adopts that release, it must list the classifier and image models its lanes need in the agent settings it manages, because every other script model call is refused.

The Intercom transport is retired: its packages, companion archives, tailnet patches and verification harness are deleted, and `usr` coordination runs on agent mail. The remaining work is build reproducibility and measurement, tracked as PIB-5, PIB-6 and PIB-8 in [TODO.md](../TODO.md).
