# Roadmap

This is the single plan for this repository: all current and future work, and the handoff for resuming it. Campaigns are sections below, and their items interleave in **Sequence**. "Resume the roadmap" means continue from **Status**.

## Status

**Owner decision, 2026-12-16: consumer-driven distribution.** Keep Pi delivery active for usr: upstream/security updates, launcher and SDK/extension compatibility, reproducible builds, and real consumer regressions. No independent Pi runtime or synthetic performance campaign without a demonstrated usr need. Preserve existing model admission, platform and release checks.

Pi 1.10.0 is on `main`, with pi-subagents 0.90.0, for `usr`'s direct-API
`pi-codex-api` launcher and Pi lanes, with production locks for all three
native targets. Release
`release-headless-usr-2a98530672f62dce22fba093691b20906749c395` was built at
that revision on the three native runners; repeat builds matched, the Linux
archives loaded under Alpine musl, and the `usr` SDK and extension probes
passed on macOS ARM64 and on both Linux musl targets. `usr` pins it with
provenance `73c0cf02…` after an independent download matched `SHA256SUMS`,
the archive digests and sizes, and the provenance identity. Rollback is a
revert of the `usr` pin commit; the 1.8.0 release stays published.

The build now patches Pi's codemode executor so scripts run only the models that `codemode.admittedModels` in the global agent settings admits; with no setting they run none (see the [README](../README.md#codemode-model-admission)). It is verified with `make repro verify` for `headless-usr` on macOS ARM64 only. The Linux targets qualify through the **release** run above, and the release candidate must include this change. Before `usr` adopts that release, it must list the classifier and image models its lanes need in the agent settings it manages, because every other script model call is refused.

The Intercom transport is retired: its packages, companion archives, tailnet patches and verification harness are deleted, and `usr` coordination runs on agent mail. The remaining work is build reproducibility and measurement, tracked as PIB-5, PIB-6 and PIB-8 in [work/tickets](../work/tickets).

## Provider scope

Headless does not mean text-only. Preserve docs, examples, licenses, images, extension loading, detached children, and OpenCode Go's Anthropic, Google and OpenAI protocols. Restricting providers further needs an explicit decision on supported models.
