# Source snapshots

`sources/` holds the upstream source snapshots that `tools/build.xsh` packs into the Pi runtime archives, and the initial full-profile archives in `runtime/`. [README.md](../README.md) covers building and releasing. `usr` installs the releases that pi-build publishes, not the files here.

## Provenance

[upstreams.json](upstreams.json) records each snapshot's upstream repository, ref, version and full commit SHA, and the Git blob SHA of every imported file. Local changes go in `patches/`, never in a snapshot.

| Source | License | Runtime role |
| --- | --- | --- |
| `pi-subagents` | MIT | Native delegation extension and RPC |
| `pi-muse-subscription` | MIT | Muse SDK subscription provider |
| `pi-devin-local` | MIT | Devin SWE-2 provider (see the README's Devin section) |

`sh bootstrap/buildlib-tasks tools/vendor.xsh check` verifies the blob hashes offline. `plan` and `update` inspect and refresh the snapshots only when you run them explicitly, through the `/pi-update` skill, and never install packages.

The Pi CLI and SDK are not imported as source. They are exact-version npm packages pinned under `locks/`. Their repository, tag and SHA are in `upstreams.json` under `tracked_only`. Review each license before redistributing a derived combined application.

## Initial runtime archives

`runtime/{darwin-arm64,linux-arm64,linux-x64}.tar.gz` are the first full-profile runtime archives, checksummed in `runtime/artifacts.json`. No tool or test in this repository reads them, and `make build` does not use them.
