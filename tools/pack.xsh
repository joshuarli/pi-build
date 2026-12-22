##! Normalize a gzip package tarball with deterministic metadata and member order.

use pack_lib

if args.len() != 2 {
  eprint "usage: tools/pack.xsh SOURCE OUTPUT"
  exit 2
}

match pack_lib.pack(Path(args[0]), Path(args[1])) {
  Ok(_) => { exit 0 }
  Err(failure) => {
    eprint f"pack: {failure.message}"
    exit 1
  }
}
