##! Merge per-target build provenance into one release asset set.

use release_lib

const USAGE = """Merge per-target build provenance into one release asset set.

Usage: tools/release.xsh ASSET_DIR PROVENANCE...
Writes ASSET_DIR/provenance.json and ASSET_DIR/SHA256SUMS, which covers every
other file in ASSET_DIR. Every archive and manifest the provenance names must
already be in ASSET_DIR with the recorded digest and size."""

if args.len() < 2 {
  eprint $USAGE
  exit 2
}

let assets = Path(args[0])
var inputs: List[Path] = []
for part in args[1..args.len()] {
  inputs += [Path(part)]
}

match release_lib.assemble_release(assets, inputs) {
  Ok(digest) => {
    print f"ok: release provenance {digest}"
    exit 0
  }
  Err(failure) => {
    eprint f"release: {failure.message}"
    exit 1
  }
}
