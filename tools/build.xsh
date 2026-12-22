##! Build a Pi runtime archive from the locked inputs.

use build_lib
use common

let root = common.root()?
let tmp_root = root / ".work" / "tmp"
let interrupted = fs.temp_sibling(tmp_root / "build-interrupted")?
defer common.reraise(interrupted)

on SIGINT [fs, process, error] {
  tmp_root.mkdir(parents: true)?
  common.record_signal(interrupted, "INT")?
  exit 130
}

on SIGHUP [fs, process, error] {
  tmp_root.mkdir(parents: true)?
  common.record_signal(interrupted, "HUP")?
  exit 129
}

on SIGQUIT [fs, process, error] {
  tmp_root.mkdir(parents: true)?
  common.record_signal(interrupted, "QUIT")?
  exit 131
}

on SIGTERM [fs, process, error] {
  tmp_root.mkdir(parents: true)?
  common.record_signal(interrupted, "TERM")?
  exit 143
}

if args.len() < 5 {
  eprint "usage: tools/build.xsh TARGET PROFILE WORK OUTPUT VERSION"
  exit 2
}

match build_lib.build(root, args[0], args[1], args[2], args[3], args[4]) {
  Ok(code) => { exit code }
  Err(failure) => {
    eprint f"error: {failure.message}"
    exit 1
  }
}
