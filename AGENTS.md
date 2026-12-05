# Pi-build

The roadmap, [docs/roadmap.md](docs/roadmap.md), holds all current and future work; its Status is the resume point.

## Verification

- `make clean` removes the local release output and root pytest and Ruff caches. It preserves `.work` and installed dependencies.
- On macOS ARM64 with Python 3.15.2, `make test` passes 72 tests; `make coverage` runs the same tests with branch coverage and writes `.work/tmp/coverage/coverage.json`.
- On the same host, `make lint` runs Ruff and ty on `tools/` and `tests/` in 0.60 s after test setup and 0.08 s warm. Pull requests run both Make targets through the CI and lint workflows.
- `tests/archive_test.py` exercises archive contents, reproducibility, manifest identity, and path validation for the extracted runtime and `make verify`.
- `tests/release_test.py` checks provenance, checksums, target, and profile identity for the release workflow and usr installer.
- `tests/vendor_test.py` checks snapshot integrity and materialization for `tools/build.sh` and packaging.
- The Python suite checks archive and vendor functions and the fetch, pack and size commands. Coverage combines parent and child data. Toolchain setup, native builds and vendor update and plan have separate verification.
- The Python coverage report covers all six tracked `tools/*.py` files, including unimported files. It is informational, not a gate; coverage does not establish assertion strength.
- `make mutants-diff BASE=<commit>` checks the selected Python tools and their fixtures on a case-sensitive filesystem. Pull requests run it on Linux ARM64. The base defaults to `origin/main`.
- `make verify` exercises an existing archive, the packaged CLI and help, codemode model admission, extensions, and providers. `make repro` rebuilds and compares artifacts.
- `tests/codemode-admission.test.mjs`, run by `make verify`, checks that codemode scripts in the packaged CLI and SDK run only models admitted by the global `codemode.admittedModels` setting, using loopback providers, and that `tools/patch-codemode-admission.mjs` rejects altered executor code without writing.
- The campaign scope covers build and release tooling. It has no identified runtime workload for a performance gate.
- `make sizes PROFILE=<profile>` verifies and reports artifacts; `make size-diff PROFILE=<profile> REFERENCE=<dir>` compares verified target pairs, with `SIZE_THRESHOLD` overriding the default 5% growth threshold. There is no performance benchmark entrypoint.
- [Headless runtime verification](docs/verification/headless-usr.md) records the reduced profile's size comparison and checks.
- `sources/upstreams.json` lists each bundled tree's repository and revision. `sources.lock.json` records toolchain URLs and digests.
