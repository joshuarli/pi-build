##! Install digest-verified builder tools under .work/toolchain/TARGET.

use common
use toolchain_lib

let root = common.root()?
let interrupted = fs.temp_sibling(root / ".work" / "tmp" / "toolchain-interrupted")?
defer common.reraise(interrupted)

on SIGINT [fs, process, error] {
  (root / ".work" / "tmp").mkdir(parents: true)?
  common.record_signal(interrupted, "INT")?
  exit 130
}

on SIGHUP [fs, process, error] {
  (root / ".work" / "tmp").mkdir(parents: true)?
  common.record_signal(interrupted, "HUP")?
  exit 129
}

on SIGQUIT [fs, process, error] {
  (root / ".work" / "tmp").mkdir(parents: true)?
  common.record_signal(interrupted, "QUIT")?
  exit 131
}

on SIGTERM [fs, process, error] {
  (root / ".work" / "tmp").mkdir(parents: true)?
  common.record_signal(interrupted, "TERM")?
  exit 143
}

if args.len() < 1 or args.len() > 2 {
  eprint "usage: tools/toolchain.xsh TARGET [musl]"
  exit 2
}

let target = args[0]
let requested = if args.len() == 2 { args[1] } else { "build" }
let mode = if requested == "musl" { "musl" } else { "build" }

match toolchain_lib.install(root, target, mode) {
  Ok(output) => {
    print $output
    exit 0
  }
  Err(failure) => {
    match failure {
      toolchain_lib.ToolchainError.Refused {message, code} => {
        eprint $message
        exit code
      }
      else => {
        eprint f"toolchain: {failure.message}"
        exit 1
      }
    }
  }
}
