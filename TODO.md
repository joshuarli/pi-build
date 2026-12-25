Prefix: PIB
Next: 14

# TODO

PIB-1 through PIB-4 are implemented and verified. The reduced profile is published and pinned by `usr` as its default; `full` remains selectable. See [headless runtime verification](docs/verification/headless-usr.md) for measurements, checks, and remaining limits.

PIB-7, PIB-9, PIB-10, PIB-11 and PIB-12 are closed as superseded. The Intercom transport, its packages and its companion archives are deleted from this repository, and `usr` coordination uses agent mail instead.

Headless does not mean text-only. Preserve docs, examples, licenses, images, extension loading, detached children, and OpenCode Go's Anthropic, Google, and OpenAI protocols. Any further provider restriction needs an explicit supported-model decision.

### PIB-8 · P3 · Measure build and runtime wait times

- **Area:** Build and runtime performance
- **Where:** Makefile build and verify targets; docs/verification/headless-usr.md
- **Problem:** Unproven: build duration, extraction time, startup latency and runtime memory have no representative performance workload or regression comparison. A user-visible slowdown can ship while correctness checks pass.
- **Recommendation:** Define representative build, extraction and packaged startup journeys with correctness checks, capture resource use, and compare repeated baseline and candidate runs on a gated host. Start attribution with process-tree CPU sampling and peak memory measurement.
- **Fix with:** bench-pyramid
- **Effort:** L

### PIB-13 · P3 · Terminal version output omits the maintainer footer

- **Area:** Owned-tool CLI
- **Where:** `overlays/pi-cli/help.mjs`; https://github.com/joshuarli/usr/blob/728d4a2b/dotfiles/base/.agents/standards/design-cli.md#owned-tools
- **Problem:** `pi --version` prints its version without the maintainer footer that the owned-tool contract asks for on a terminal.
- **Recommendation:** On a terminal, end the version output with the maintainer footer once. Keep the redirected output as it is, because scripts read it. Test both on a PTY and redirected.
- **Acceptance:** A PTY test and a redirected test cover the version output, and the next release prints it.
- **Fix with:** none
- **Effort:** S

### PIB-5 · P4 · Archives carry native prebuilds for other platforms

- **Area:** Build
- **Where:** `tools/archive_lib.xsh`, `node_modules/@earendil-works/pi-tui/native/*/prebuilds`
- **Problem:** Each archive includes `pi-tui` native prebuilds for other operating systems and architectures. The previously estimated saving is about 0.3 MB; it has not been remeasured for the reduced profile.
- **Recommendation:** First prove that `pi-tui` selects the prebuild by an exact platform path. Then keep the matching prebuild only in `headless-usr`. Remeasure, rerun repeat-build and runtime checks on every target, and exercise both Linux targets under musl before accepting the removal.
- **Fix with:** Remeasured archive sizes plus passing repeat-build, runtime and musl checks on all three targets with only the matching prebuild retained.
- **Effort:** S

### PIB-6 · P4 · Headless runtime warns about a missing pi-subagents CHANGELOG on startup

- **Area:** Build
- **Where:** `tools/headless.mjs`, `node_modules/pi-subagents` upgrade notice
- **Problem:** Interactive Pi from release-headless-usr-f6fc723 prints `Failed to show the pi-subagents upgrade notice: ENOENT ... node_modules/pi-subagents/CHANGELOG.md` over the TUI on startup (observed on macOS arm64 2026-11-14); the archive omits the file the notice reads, and the error text corrupts the footer that UI automation reads.
- **Recommendation:** Either ship pi-subagents' CHANGELOG.md in headless-usr or patch the notice to skip a missing changelog; add a verify.mjs check that the extracted runtime starts without that error.
- **Fix with:** A headless extraction check that launches the TUI and asserts no upgrade-notice error
- **Effort:** S

