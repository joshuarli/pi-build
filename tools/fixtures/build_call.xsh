##! Invoke build_lib.build from a native test.

use build_lib

if args.len() != 6 {
  eprint "usage: build_call.xsh ROOT TARGET PROFILE WORK OUTPUT VERSION"
  exit 2
}

match build_lib.build(Path(args[0]), args[1], args[2], args[3], args[4], args[5]) {
  Ok(code) => { exit code }
  Err(failure) => {
    eprint f"error: {failure.message}"
    exit 1
  }
}
