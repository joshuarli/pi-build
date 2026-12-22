# Pi-build

The roadmap, [docs/roadmap.md](docs/roadmap.md), holds all current and future work; its Status is the resume point.

## Verification

- `make clean` removes the local release output (`dist/`). It preserves `.work`.
- `make test` runs the native `xsht` suite in `tests/` through the pinned XSH runtime and Buildlib XSH modules; `make coverage` runs the same tests with `xsht test --cov --cov-json .work/tmp/coverage/coverage.json`.
- `make lint` runs `xsht check` on `tools/` and `tests/`. Pull requests run both Make targets through the CI and lint workflows.
- `tests/archive_test.xsh` exercises archive contents, reproducibility, manifest identity, and path validation for the extracted runtime and `make verify`.
- `tests/release_test.xsh` checks provenance, checksums, target, and profile identity for the release workflow and usr installer.
- `tests/vendor_test.xsh` and `tests/vendor_update_test.xsh` check snapshot integrity, parsing, materialization and refresh rollback behavior for `tools/vendor.xsh` and packaging.
- `tests/package_tools_test.xsh` checks verified fetch (including wrong digest and size) and package tarball normalization. `tests/sizes_test.xsh` checks archive verification, size reports and thresholds.
- `tests/toolchain_test.xsh` checks locked toolchain installation, extraction and refusals. `tests/build_test.xsh` checks build path, profile, target and version gates plus the builder tool digest. `tests/process_test.xsh` checks SIGINT and SIGTERM propagation and child reaping.
- `make verify` exercises an existing archive, the packaged CLI and help, codemode model admission, extensions, and providers. `make repro` rebuilds and compares artifacts.
- `tests/codemode-admission.test.mjs`, run by `make verify`, checks that codemode scripts in the packaged CLI and SDK run only models admitted by the global `codemode.admittedModels` setting, using loopback providers, and that `tools/patch-codemode-admission.mjs` rejects altered executor code without writing.
- The campaign scope covers build and release tooling. It has no identified runtime workload for a performance gate.
- `make sizes PROFILE=<profile>` verifies and reports artifacts; `make size-diff PROFILE=<profile> REFERENCE=<dir>` compares verified target pairs, with `SIZE_THRESHOLD` overriding the default 5% growth threshold. There is no performance benchmark entrypoint.
- [Headless runtime verification](docs/verification/headless-usr.md) records the reduced profile's size comparison and checks.
- `sources/upstreams.json` lists each bundled tree's repository and revision. `sources.lock.json` records toolchain URLs and digests. `bootstrap.lock.json` pins builder tool versions and per-target inputs, and `bootstrap/buildlib-tasks.lock` pins the XSH runtime and Buildlib XSH module archive.
- The build provenance records Node, npm and jaq builder versions without Python or zlib fields. `builder_tools_digest` hashes every `tools/*.xsh` file, the build helper scripts and `bootstrap/buildlib-tasks.lock`.
